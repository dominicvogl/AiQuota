import Foundation

enum JSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// A number, also when it came as text. "nan" and "inf" parse as numbers too, but nothing
    /// here can work with them, so they count as missing.
    static func double(_ value: Any?) -> Double? {
        let number: Double?
        switch value {
        case let n as NSNumber: number = n.doubleValue
        case let s as String: number = Double(s)
        default: number = nil
        }
        return number.flatMap { $0.isFinite ? $0 : nil }
    }

    /// Key paths with value types only — for checking a schema without printing any values.
    static func shape(_ value: Any, prefix: String = "") -> [String] {
        switch value {
        case let dict as [String: Any]:
            return dict.sorted { $0.key < $1.key }.flatMap { key, value in
                shape(value, prefix: prefix.isEmpty ? key : "\(prefix).\(key)")
            }
        case let array as [Any]:
            guard let first = array.first else { return ["\(prefix)[]"] }
            return shape(first, prefix: "\(prefix)[]")
        case is NSNull: return ["\(prefix): null"]
        case is String: return ["\(prefix): string"]
        case is NSNumber: return ["\(prefix): number"]
        default: return ["\(prefix): ?"]
        }
    }
}

extension Int {
    /// Rounds without ever trapping: not-a-number becomes 0, anything out of range the nearest
    /// bound. `Int(_:)` crashes on both, and these numbers come from outside the app.
    init(saturating value: Double) {
        if value.isNaN {
            self = 0
        } else if value >= Double(Int.max) {
            self = .max
        } else if value <= Double(Int.min) {
            self = .min
        } else {
            self = Int(value.rounded())
        }
    }
}

enum Timestamp {
    /// Seconds since 1970 as a date. nil for anything that can't be a real time (before 1970,
    /// after 2100): a broken answer must not turn into a countdown of billions of years.
    static func epoch(_ seconds: Double?) -> Date? {
        guard let seconds, (0...4_102_444_800).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    /// ISO-8601 with or without fractional seconds ("2026-12-24T12:00:00.123456+00:00").
    static func parse(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        if let date = formatter.date(from: string) { return date }
        let stripped = string.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        return formatter.date(from: stripped)
    }
}

enum Shell {
    /// Runs a tool and returns its stdout, or nil if it failed or took too long.
    static func run(_ path: String, _ arguments: [String], timeout: TimeInterval = 10) -> Data? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let stdout = Pipe()
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        let killer = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        killer.cancel()
        return process.terminationStatus == 0 ? data : nil
    }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 20
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        return URLSession(configuration: config)
    }()

    static let userAgent = "AiQuota/1.0 (macOS menu bar)"

    /// GETs JSON, mapping failures onto what the menu can explain to the user.
    static func getJSON(_ url: URL, headers: [String: String]) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw FetchError(issue: .network(error.localizedDescription))
        }
        guard let http = response as? HTTPURLResponse else {
            throw FetchError(issue: .unexpected("no HTTP response"))
        }
        if DebugFlags.printSchema, !(200..<300).contains(http.statusCode) {
            let interesting = http.allHeaderFields.filter { key, _ in
                let name = "\(key)".lowercased()
                return name.contains("retry") || name.contains("ratelimit") || name.contains("rate-limit")
            }
            FileHandle.standardError.write(Data("[\(url.host ?? "?")] HTTP \(http.statusCode) \(interesting)\n".utf8))
        }
        switch http.statusCode {
        case 200..<300: return data
        case 401, 403: throw FetchError(issue: .tokenExpired)
        case 429: throw FetchError(issue: .rateLimited)
        default: throw FetchError(issue: .unexpected("HTTP \(http.statusCode)"))
        }
    }
}

public enum DebugFlags {
    /// AIQUOTA_DEBUG_SCHEMA=1 prints the key structure (never values) of API responses to stderr.
    static let printSchema = ProcessInfo.processInfo.environment["AIQUOTA_DEBUG_SCHEMA"] == "1"

    static func logShape(_ label: String, _ data: Data) {
        guard printSchema, let object = try? JSONSerialization.jsonObject(with: data) else { return }
        let lines = JSON.shape(object).joined(separator: "\n  ")
        FileHandle.standardError.write(Data("[\(label)] schema:\n  \(lines)\n".utf8))
    }
}
