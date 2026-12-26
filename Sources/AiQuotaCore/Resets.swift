import Foundation
import os

// Limit resets ("rate limit reset credits"): one-off credits that refill a provider's limits
// right away. Using one can't be undone, and it can't be tried out — so everything here is
// built to be testable without the network, and only one narrow path can actually send.
//
// Codex only. Anthropic tells nobody but Claude Code itself about Claude's resets (any other
// client gets `eligible: false, ineligible_reason: "surface"`), and this app doesn't pretend
// to be another program. Claude's resets are used in Claude Code with `/limit-reset`.

/// One reset the account holds and this app could use.
public struct ResetCredit: Equatable, Sendable {
    public var id: String
    public var expiresAt: Date?

    public init(id: String, expiresAt: Date? = nil) {
        self.id = id
        self.expiresAt = expiresAt
    }
}

/// What came of "use this reset".
public enum ResetOutcome: Equatable, Sendable {
    /// The limits were refilled by this request.
    case done
    /// An earlier attempt had already gone through. Nothing new was spent now.
    case alreadyUsed
    /// The reset of an earlier, unclear attempt is no longer listed: it was used or has expired.
    /// Nothing was sent now.
    case earlierResetGone
    /// The provider says there is nothing to refill. The credit was kept.
    case nothingToReset
    /// No reset left to use. Nothing was spent.
    case noCredit
    /// The provider didn't accept the login. Nothing was spent.
    case loginRejected
    /// The provider turned the request down. Nothing was spent.
    case refused(String)
    /// The request never left this app. Nothing was spent.
    case notSent(String)
    /// No clear answer: the reset may or may not have been used.
    case unconfirmed(String)
}

// MARK: The one way out

/// Sends the request that spends a reset. The only implementation that reaches the network is
/// `LiveResetTransport`; tests and `--selftest` use a recording stand-in.
public protocol ResetTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

/// Off unless the menu bar app proper switches it on at launch. `--selftest`, `--dump`,
/// `--render`, timed test runs and unit tests never do, so they can't spend anything.
public enum ResetGate {
    private static let armed = OSAllocatedUnfairLock(initialState: false)

    public static func arm() { armed.withLock { $0 = true } }
    public static var isArmed: Bool { armed.withLock { $0 } }
}

public enum ResetTransportError: Error, Equatable {
    /// `ResetGate` is off in this process.
    case notArmed
    /// Not the one request this transport exists for.
    case unexpectedRequest
}

public struct LiveResetTransport: ResetTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        guard ResetGate.isArmed else { throw ResetTransportError.notArmed }
        guard request.httpMethod == "POST", request.url == CodexProvider.consumeResetURL else {
            throw ResetTransportError.unexpectedRequest
        }
        // Exactly one attempt: a retry could spend a second reset.
        let (data, response) = try await HTTP.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (http.statusCode, data)
    }
}

// MARK: Codex protocol

extension CodexProvider {
    static let resetCreditsURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
    static let consumeResetURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume")!

    /// Reset counts from the usage answer the app fetches anyway (`rate_limit_reset_credits`):
    /// `available_count` is what the account holds, `applicable_available_count` what Codex
    /// would accept right now. nil if the answer doesn't say how many it holds.
    public static func parseResetCounts(_ usage: [String: Any]) -> (held: Int, usableNow: Int?)? {
        guard let block = usage["rate_limit_reset_credits"] as? [String: Any] else { return nil }
        func count(_ key: String) -> Int? {
            JSON.double(block[key]).flatMap { $0 >= 0 ? Int(exactly: $0.rounded(.down)) : nil }
        }
        guard let held = count("available_count") else { return nil }
        return (held, count("applicable_available_count"))
    }

    /// The resets that can be used right now, soonest to expire first.
    /// From the dedicated list: `credits[]` with `id`, `status`, `expires_at`.
    public static func parseResetCredits(_ list: [String: Any], now: Date) -> [ResetCredit] {
        let credits = (list["credits"] as? [[String: Any]] ?? []).compactMap { credit -> ResetCredit? in
            guard let id = credit["id"] as? String, isSafeID(id, maxLength: 80),
                  credit["status"] as? String == "available",
                  (credit["is_supported_by_plan"] as? Bool) != false else { return nil }
            let expiresAt = (credit["expires_at"] as? String).flatMap(Timestamp.parse)
                ?? Timestamp.epoch((credit["expires_at"] as? NSNumber)?.doubleValue)
            if let expiresAt, expiresAt <= now { return nil }
            return ResetCredit(id: id, expiresAt: expiresAt)
        }
        return credits.sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    /// Reads the list of resets (GET, spends nothing).
    public static func fetchResetCredits(auth: Auth, now: Date = Date()) async throws -> [ResetCredit] {
        let data = try await HTTP.getJSON(resetCreditsURL, headers: headers(auth))
        guard let list = JSON.object(data) else {
            throw FetchError(issue: .unexpected("reset list is not JSON"))
        }
        return parseResetCredits(list, now: now)
    }

    /// The request that spends `creditID`. `requestID` is the idempotency key: sent again with
    /// the same pair, the server answers `already_redeemed` instead of spending another reset.
    /// nil if either id looks wrong — then nothing is sent at all.
    static func consumeRequest(creditID: String, requestID: String, auth: Auth) -> URLRequest? {
        guard isSafeID(creditID, maxLength: 80), isSafeID(requestID, maxLength: 64),
              let body = try? JSONSerialization.data(
                  withJSONObject: ["credit_id": creditID, "redeem_request_id": requestID], options: [.sortedKeys])
        else { return nil }
        var request = URLRequest(url: consumeResetURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers(auth) { request.setValue(value, forHTTPHeaderField: name) }
        return request
    }

    /// Reads the server's answer. The outcome is in the body's `code`, sent with HTTP 200.
    /// Anything this doesn't recognise is never counted as success.
    public static func consumeOutcome(status: Int, body: Data) -> ResetOutcome {
        switch status {
        case 200..<300:
            guard let code = JSON.object(body)?["code"] as? String else {
                return .unconfirmed("HTTP \(status), no result code")
            }
            switch code {
            case "reset": return .done
            // The idempotency key was seen before: an earlier attempt landed.
            case "already_redeemed": return .alreadyUsed
            case "nothing_to_reset": return .nothingToReset
            case "no_credit": return .noCredit
            default: return .unconfirmed("result code \(printable(code))")
            }
        case 401, 403: return .loginRejected
        // Timed out or in conflict with a redemption already under way: can't tell.
        case 408, 409: return .unconfirmed("HTTP \(status)")
        case 400..<500: return .refused("HTTP \(status)")
        default: return .unconfirmed("HTTP \(status)")
        }
    }

    /// The `code` of an answer, for the log.
    static func resultCode(_ body: Data) -> String? {
        (JSON.object(body)?["code"] as? String).map(printable)
    }

    static func isSafeID(_ value: String, maxLength: Int) -> Bool {
        !value.isEmpty && value.count <= maxLength
            && value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("A"..."Z").contains($0)
                || ("0"..."9").contains($0) || $0 == "_" || $0 == "-" }
    }

    /// Server text is shown and logged only as plain lowercase words.
    private static func printable(_ code: String) -> String {
        String(code.unicodeScalars.filter { ("a"..."z").contains($0) || $0 == "_" }.prefix(40).map(Character.init))
    }
}

// MARK: The request without an answer

/// A request to use a reset that has no clear answer yet: which reset, under which key.
public struct UnsettledReset: Equatable, Sendable, Codable {
    public var creditID: String
    public var requestID: String

    public init(creditID: String, requestID: String) {
        self.creditID = creditID
        self.requestID = requestID
    }

    /// Both ids look like ids. Anything else would never be sent anyway.
    var isWellFormed: Bool {
        CodexProvider.isSafeID(creditID, maxLength: 80) && CodexProvider.isSafeID(requestID, maxLength: 64)
    }
}

/// Keeps the one unsettled request, so it outlasts a restart of the app.
public protocol UnsettledResetStore: Sendable {
    func load() -> UnsettledReset?
    /// nil forgets it. Throws if that could not be written down.
    func save(_ attempt: UnsettledReset?) throws
}

/// A small file only the user can read. It holds the two ids of the request, never a token.
public struct UnsettledResetFile: UnsettledResetStore {
    public static let standardURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/AiQuota/pending-reset.json")

    let url: URL

    public init(url: URL = UnsettledResetFile.standardURL) { self.url = url }

    public func load() -> UnsettledReset? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(UnsettledReset.self, from: data)
    }

    public func save(_ attempt: UnsettledReset?) throws {
        let files = FileManager.default
        guard let attempt else {
            if files.fileExists(atPath: url.path) { try files.removeItem(at: url) }
            return
        }
        try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(attempt).write(to: url, options: .atomic)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: Using a reset

/// Uses one Codex reset: re-reads the list, takes the reset that expires first and sends
/// exactly one request. Never retries by itself.
public actor CodexResetRedeemer {
    private let auth: @Sendable () -> CodexProvider.Auth?
    private let listCredits: @Sendable (CodexProvider.Auth) async throws -> [ResetCredit]
    private let transport: any ResetTransport
    private let newRequestID: @Sendable () -> String
    private let log: @Sendable (String) -> Void

    private let memory: (any UnsettledResetStore)?

    private var inFlight = false
    /// A request that got no clear answer. The next attempt repeats exactly this pair, so the
    /// server can say "already done" instead of spending a second reset. Also kept in `memory`,
    /// if there is one, so a restart of the app doesn't lose it.
    private var unsettled: UnsettledReset?

    public init(transport: any ResetTransport,
                auth: @escaping @Sendable () -> CodexProvider.Auth? = { CodexProvider.loadAuth() },
                listCredits: @escaping @Sendable (CodexProvider.Auth) async throws -> [ResetCredit]
                    = { try await CodexProvider.fetchResetCredits(auth: $0) },
                newRequestID: @escaping @Sendable () -> String = { UUID().uuidString },
                log: @escaping @Sendable (String) -> Void = { _ in },
                memory: (any UnsettledResetStore)? = nil) {
        self.transport = transport
        self.auth = auth
        self.listCredits = listCredits
        self.newRequestID = newRequestID
        self.log = log
        self.memory = memory

        // Without `memory` (tests, `--selftest`) nothing is read from or written to disk.
        let remembered = memory?.load()
        if let remembered, !remembered.isWellFormed {
            // It could never be sent and would block every later attempt: better forgotten.
            log("codex reset: the remembered request has ids this app doesn't trust, dropped")
            try? memory?.save(nil)
            unsettled = nil
        } else {
            unsettled = remembered
        }
    }

    public func redeem() async -> ResetOutcome {
        guard !inFlight else { return .notSent("a reset is already being used") }
        inFlight = true
        defer { inFlight = false }

        guard let auth = auth() else { return finish(.loginRejected, note: "no Codex login") }

        // Always from a fresh list, never from what the menu showed.
        let credits: [ResetCredit]
        do {
            credits = try await listCredits(auth)
        } catch {
            return finish(.notSent("the list of resets could not be read"), note: "list read failed")
        }

        let attempt: UnsettledReset, isRepeat: Bool
        if let pending = unsettled {
            // An earlier request got no clear answer. If its reset is gone, it landed (or expired):
            // don't touch another one. If it is still there, repeat exactly that request.
            guard credits.contains(where: { $0.id == pending.creditID }) else {
                forget()
                return finish(.earlierResetGone, note: "pinned reset no longer listed")
            }
            (attempt, isRepeat) = (pending, true)
        } else {
            guard let first = credits.first else { return finish(.noCredit, note: "list has no usable reset") }
            (attempt, isRepeat) = (UnsettledReset(creditID: first.id, requestID: newRequestID()), false)
        }

        guard let request = CodexProvider.consumeRequest(creditID: attempt.creditID, requestID: attempt.requestID,
                                                         auth: auth) else {
            return finish(.notSent("the reset has an id this app doesn't trust"), note: "malformed id")
        }

        // Written down before the request leaves: if the app quits or crashes while the answer
        // is still out, the next attempt knows which pair to repeat. If it can't be written
        // down, nothing is sent.
        if !isRepeat {
            do {
                try memory?.save(attempt)
            } catch {
                return finish(.notSent("the request could not be written down first"), note: "pending request not saved")
            }
            unsettled = attempt
        }

        let outcome: ResetOutcome
        let note: String
        do {
            let answer = try await transport.send(request)
            outcome = CodexProvider.consumeOutcome(status: answer.status, body: answer.body)
            note = "HTTP \(answer.status), code \(CodexProvider.resultCode(answer.body) ?? "-")"
        } catch let error as ResetTransportError {
            // Stopped before the network: certainly nothing was spent. A pair that was already
            // waiting for its answer keeps waiting; one made just now is not needed.
            if !isRepeat { forget() }
            return finish(.notSent(error == .notArmed ? "sending is switched off in this run" : "unexpected request"),
                          note: "blocked: \(error)")
        } catch {
            outcome = .unconfirmed("no answer")
            note = "no answer (\((error as? URLError)?.code.rawValue ?? 0))"
        }

        // Only a clear answer settles the request. Until then the pair stays.
        if case .unconfirmed = outcome {} else { forget() }
        return finish(outcome, note: note)
    }

    private func forget() {
        unsettled = nil
        do {
            try memory?.save(nil)
        } catch {
            // Harmless: the next attempt finds the pair, sees its reset is settled and drops it.
            log("codex reset: the settled request could not be removed from disk")
        }
    }

    private func finish(_ outcome: ResetOutcome, note: String) -> ResetOutcome {
        log("codex reset: \(note) -> \(outcome)")
        return outcome
    }
}
