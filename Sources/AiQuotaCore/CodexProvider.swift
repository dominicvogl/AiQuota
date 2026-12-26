import Foundation

/// Reads Codex usage with the login the Codex CLI already has (~/.codex/auth.json),
/// falling back to the rate limits Codex writes into its own session logs.
///
/// Strictly read-only: tokens are never refreshed or written back.
public enum CodexProvider {
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!

    static var codexHome: URL {
        if let dir = ProcessInfo.processInfo.environment["CODEX_HOME"], !dir.isEmpty {
            return URL(fileURLWithPath: dir)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
    }

    // MARK: Live

    /// The login the Codex CLI keeps in `auth.json`. Only ever read.
    public struct Auth: Sendable {
        var accessToken: String
        var accountID: String?

        public init(accessToken: String, accountID: String? = nil) {
            self.accessToken = accessToken
            self.accountID = accountID
        }
    }

    public static func loadAuth() -> Auth? {
        guard let data = try? Data(contentsOf: codexHome.appendingPathComponent("auth.json")),
              let tokens = JSON.object(data)?["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String, !accessToken.isEmpty else { return nil }
        let accountID = (tokens["account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return Auth(accessToken: accessToken, accountID: accountID)
    }

    static func headers(_ auth: Auth) -> [String: String] {
        var headers = ["Authorization": "Bearer \(auth.accessToken)"]
        if let accountID = auth.accountID { headers["ChatGPT-Account-Id"] = accountID }
        return headers
    }

    public static func fetchLive(now: Date = Date()) async throws -> ProviderSnapshot {
        guard let auth = loadAuth() else {
            throw FetchError(issue: .notLoggedIn)
        }
        let response = try await HTTP.getJSON(usageURL, headers: headers(auth))
        DebugFlags.logShape("codex", response)
        guard let usage = JSON.object(response) else {
            throw FetchError(issue: .unexpected("usage response is not JSON"))
        }
        let quotas = parseUsage(usage, now: now)
        guard !quotas.isEmpty else {
            throw FetchError(issue: .unexpected("usage response has no limits"))
        }
        let resets = parseResetCounts(usage)
        return ProviderSnapshot(quotas: quotas, plan: planName(usage["plan_type"]), fetchedAt: now, isLive: true,
                                resetCount: resets?.held, usableResetCount: resets?.usableNow)
    }

    // MARK: Parsing

    /// `wham/usage`: `rate_limit.primary_window` / `secondary_window`.
    public static func parseUsage(_ root: [String: Any], now: Date) -> [Quota] {
        guard let rateLimit = root["rate_limit"] as? [String: Any] else { return [] }
        return ["primary_window", "secondary_window"].compactMap { key in
            guard let window = rateLimit[key] as? [String: Any],
                  let used = JSON.double(window["used_percent"]) else { return nil }
            let seconds = JSON.double(window["limit_window_seconds"])
            var resetsAt = JSON.double(window["reset_at"]).map { Date(timeIntervalSince1970: $0) }
            if resetsAt == nil, let after = JSON.double(window["reset_after_seconds"]) {
                resetsAt = now.addingTimeInterval(after)
            }
            return Quota(kind: kind(forWindow: seconds), usedPercent: used,
                         resetsAt: resetsAt, windowSeconds: seconds)
        }
    }

    /// A session-log line: `payload.rate_limits.primary` / `secondary` with `window_minutes`.
    public static func parseLogLine(_ line: Data) -> ProviderSnapshot? {
        guard let root = JSON.object(line),
              let payload = root["payload"] as? [String: Any],
              let limits = payload["rate_limits"] as? [String: Any] else { return nil }
        // Other limit ids (e.g. "premium") track separate allowances.
        if let id = limits["limit_id"] as? String, id != "codex" { return nil }
        let quotas: [Quota] = ["primary", "secondary"].compactMap { key in
            guard let window = limits[key] as? [String: Any],
                  let used = JSON.double(window["used_percent"]) else { return nil }
            let seconds = JSON.double(window["window_minutes"]).map { $0 * 60 }
            let resetsAt = JSON.double(window["resets_at"]).map { Date(timeIntervalSince1970: $0) }
            return Quota(kind: kind(forWindow: seconds), usedPercent: used,
                         resetsAt: resetsAt, windowSeconds: seconds)
        }
        guard !quotas.isEmpty,
              let timestamp = (root["timestamp"] as? String).flatMap(Timestamp.parse) else { return nil }
        return ProviderSnapshot(quotas: quotas, plan: planName(limits["plan_type"]),
                                fetchedAt: timestamp, isLive: false)
    }

    /// Codex names its windows by position, not meaning: on some plans "primary" is the
    /// 5-hour window, on others it's the weekly one. Go by length instead.
    static func kind(forWindow seconds: TimeInterval?) -> QuotaKind {
        guard let seconds else { return .weekly }
        return seconds < 86400 ? .session : .weekly
    }

    /// The three Pro tiers are sold as Pro 100, 200 and 500, but reported under internal names.
    static func planName(_ raw: Any?) -> String? {
        guard let raw = raw as? String, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "prolite": return "Pro 100"
        case "pro": return "Pro 200"
        case "promax": return "Pro 500"
        default: return raw.split(separator: "_").map { $0.capitalized }.joined(separator: " ")
        }
    }

    // MARK: What the Codex CLI left on disk

    /// The newest rate-limit record in Codex's recent session logs.
    public static func loadCached() -> ProviderSnapshot? {
        recentSessionLogs(limit: 6)
            .compactMap(lastRateLimits)
            .max { $0.fetchedAt < $1.fetchedAt }
    }

    /// Most recently written logs, looking only at the newest few day folders
    /// (sessions/YYYY/MM/DD/rollout-*.jsonl).
    private static func recentSessionLogs(limit: Int) -> [URL] {
        let fm = FileManager.default
        func newestFirst(_ dir: URL) -> [URL] {
            ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }
                .sorted { $0.lastPathComponent > $1.lastPathComponent }
        }
        var files: [(url: URL, modified: Date)] = []
        var dayFolders = 0
        search: for year in newestFirst(codexHome.appendingPathComponent("sessions")) {
            for month in newestFirst(year) {
                for day in newestFirst(month) {
                    for file in newestFirst(day) where file.pathExtension == "jsonl" {
                        let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?
                            .contentModificationDate ?? .distantPast
                        files.append((file, modified))
                    }
                    dayFolders += 1
                    if dayFolders >= 4 { break search }
                }
            }
        }
        return files.sorted { $0.modified > $1.modified }.prefix(limit).map(\.url)
    }

    private static func lastRateLimits(in file: URL) -> ProviderSnapshot? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let tailBytes: UInt64 = 512 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > tailBytes ? size - tailBytes : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        let marker = Data("\"rate_limits\"".utf8)
        for line in data.split(separator: UInt8(ascii: "\n")).reversed() {
            guard line.range(of: marker) != nil else { continue }
            if let snapshot = parseLogLine(Data(line)) { return snapshot }
        }
        return nil
    }
}
