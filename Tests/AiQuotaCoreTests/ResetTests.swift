import XCTest
@testable import AiQuotaCore

/// Stands in for the network: records what would have been sent and answers from a script.
/// Nothing in these tests can reach a provider — `ResetGate` is never armed here.
final class RecordingTransport: ResetTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var script: [Result<(status: Int, body: Data), Error>]
    private var recorded: [URLRequest] = []
    var delay: UInt64 = 0

    init(_ script: [Result<(status: Int, body: Data), Error>]) { self.script = script }

    static func answering(_ code: String, status: Int = 200) -> RecordingTransport {
        RecordingTransport([.success((status, Data(#"{"code":"\#(code)","windows_reset":2}"#.utf8)))])
    }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let next: Result<(status: Int, body: Data), Error> = lock.withLock {
            recorded.append(request)
            return script.isEmpty ? .failure(URLError(.badServerResponse)) : script.removeFirst()
        }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        return try next.get()
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
    var value: Int { lock.withLock { count } }
}

final class ResetTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_798_200_000)
    private let auth = CodexProvider.Auth(accessToken: "test-token", accountID: "test-account")

    private func json(_ string: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(string.utf8)) as! [String: Any]
    }

    private func body(_ request: URLRequest) -> [String: String] {
        (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: String] ?? [:]
    }

    private func redeemer(_ transport: ResetTransport, credits: [ResetCredit] = [ResetCredit(id: "RateLimitResetCredit_a")],
                          lists: Counter = Counter(), ids: Counter = Counter(),
                          auth: CodexProvider.Auth? = CodexProvider.Auth(accessToken: "test-token")) -> CodexResetRedeemer {
        CodexResetRedeemer(transport: transport, auth: { auth },
                           listCredits: { _ in _ = lists.next(); return credits },
                           newRequestID: { "request-\(ids.next())" })
    }

    // MARK: Reading

    func testResetCountsComeFromTheUsageAnswer() {
        func counts(_ text: String) -> [Int?]? {
            CodexProvider.parseResetCounts(json(text)).map { [$0.held, $0.usableNow] }
        }
        XCTAssertEqual(counts(#"{"rate_limit_reset_credits":{"available_count":2,"applicable_available_count":2}}"#), [2, 2])
        // Seen live: one reset held, none that Codex would accept at the moment.
        XCTAssertEqual(counts(#"{"rate_limit_reset_credits":{"available_count":1,"applicable_available_count":0}}"#), [1, 0])
        XCTAssertEqual(counts(#"{"rate_limit_reset_credits":{"available_count":0}}"#), [0, nil])
        XCTAssertNil(counts(#"{"rate_limit":{}}"#))
        XCTAssertNil(counts(#"{"rate_limit_reset_credits":{"available_count":null}}"#))
        XCTAssertNil(counts(#"{"rate_limit_reset_credits":{"available_count":-1}}"#))
    }

    func testClaudeResetsAreHandedToClaudeCodeWithNothingElseOnTheCommandLine() {
        let script = ClaudeResets.terminalScript(workingDirectory: "/Users/x/Library/Application Support/AiQuota/it's here")
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh\n"))
        XCTAssertTrue(script.contains("cd '/Users/x/Library/Application Support/AiQuota/it'\\''s here' || exit 1"),
                      "the folder is quoted, so nothing in its name is run")
        let starts = script.split(separator: "\n").filter { $0.contains("exec ") }.map { $0.trimmingCharacters(in: .whitespaces) }
        XCTAssertEqual(starts, [#"exec claude "/limit-reset""#, #"exec "$HOME/.local/bin/claude" "/limit-reset""#],
                       "only the reset screen is opened; confirming stays with Claude Code")
        XCTAssertFalse(script.contains("--dangerously"), "no flag that skips Claude Code's own questions")
    }

    func testOnlyUsableResetsAreListedSoonestFirst() {
        let later = now.addingTimeInterval(86_400), sooner = now.addingTimeInterval(3_600)
        let list = json("""
        {"available_count": 2, "credits": [
          {"id": "RateLimitResetCredit_later", "status": "available", "reset_type": "codex_rate_limits",
           "expires_at": "\(ISO8601DateFormatter().string(from: later))", "is_supported_by_plan": true},
          {"id": "RateLimitResetCredit_sooner", "status": "available", "expires_at": \(sooner.timeIntervalSince1970)},
          {"id": "RateLimitResetCredit_used", "status": "redeemed", "expires_at": \(later.timeIntervalSince1970)},
          {"id": "RateLimitResetCredit_expired", "status": "available", "expires_at": \(now.timeIntervalSince1970 - 60)},
          {"id": "RateLimitResetCredit_otherplan", "status": "available", "is_supported_by_plan": false},
          {"id": "RateLimitResetCredit_nostatus", "expires_at": \(later.timeIntervalSince1970)},
          {"id": "bad id; drop table", "status": "available"},
          {"status": "available"}
        ]}
        """)
        let credits = CodexProvider.parseResetCredits(list, now: now)
        XCTAssertEqual(credits.map(\.id), ["RateLimitResetCredit_sooner", "RateLimitResetCredit_later"])
        XCTAssertEqual(credits.first?.expiresAt, sooner)
    }

    func testExpiryWithFractionalSecondsIsUnderstood() {
        let list = json(#"{"credits":[{"id":"RateLimitResetCredit_x","status":"available","expires_at":"2026-12-26T05:15:55.502195Z"}]}"#)
        let expiry = CodexProvider.parseResetCredits(list, now: now).first?.expiresAt
        XCTAssertEqual(expiry.map { Int($0.timeIntervalSince1970) }, 1_798_262_155)
    }

    // MARK: The request

    func testConsumeRequestIsOnePostWithTheTwoIDs() throws {
        let request = try XCTUnwrap(CodexProvider.consumeRequest(creditID: "RateLimitResetCredit_a",
                                                                 requestID: "0E9C1B2A-1111-4222-8333-444455556666", auth: auth))
        XCTAssertEqual(request.url?.absoluteString, "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(body(request), ["credit_id": "RateLimitResetCredit_a",
                                       "redeem_request_id": "0E9C1B2A-1111-4222-8333-444455556666"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-token")
        XCTAssertEqual(request.value(forHTTPHeaderField: "ChatGPT-Account-Id"), "test-account")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        // The app says who it is; it doesn't borrow another client's name.
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), HTTP.userAgent)
        XCTAssertNil(request.value(forHTTPHeaderField: "originator"))
    }

    func testMalformedIDsAreNeverSent() {
        XCTAssertNil(CodexProvider.consumeRequest(creditID: "", requestID: "r1", auth: auth))
        XCTAssertNil(CodexProvider.consumeRequest(creditID: "a b", requestID: "r1", auth: auth))
        XCTAssertNil(CodexProvider.consumeRequest(creditID: "ok", requestID: "r/1", auth: auth))
        XCTAssertNil(CodexProvider.consumeRequest(creditID: String(repeating: "a", count: 81), requestID: "r1", auth: auth))
    }

    // MARK: The answer

    func testOutcomeOfEveryKnownAnswer() {
        func outcome(_ code: String, status: Int = 200) -> ResetOutcome {
            CodexProvider.consumeOutcome(status: status, body: Data(#"{"code":"\#(code)"}"#.utf8))
        }
        XCTAssertEqual(outcome("reset"), .done)
        XCTAssertEqual(outcome("already_redeemed"), .alreadyUsed)
        XCTAssertEqual(outcome("nothing_to_reset"), .nothingToReset)
        XCTAssertEqual(outcome("no_credit"), .noCredit)
        XCTAssertEqual(outcome("reset", status: 401), .loginRejected)
        XCTAssertEqual(outcome("reset", status: 403), .loginRejected)
        XCTAssertEqual(outcome("reset", status: 404), .refused("HTTP 404"))
        XCTAssertEqual(outcome("reset", status: 429), .refused("HTTP 429"))
    }

    func testUnclearAnswersAreNeverSuccess() {
        XCTAssertEqual(CodexProvider.consumeOutcome(status: 200, body: Data(#"{"code":"Something New!"}"#.utf8)),
                       .unconfirmed("result code omethingew"))
        XCTAssertEqual(CodexProvider.consumeOutcome(status: 200, body: Data("{}".utf8)), .unconfirmed("HTTP 200, no result code"))
        XCTAssertEqual(CodexProvider.consumeOutcome(status: 200, body: Data("<html>".utf8)), .unconfirmed("HTTP 200, no result code"))
        XCTAssertEqual(CodexProvider.consumeOutcome(status: 409, body: Data()), .unconfirmed("HTTP 409"))
        XCTAssertEqual(CodexProvider.consumeOutcome(status: 502, body: Data(#"{"code":"reset"}"#.utf8)), .unconfirmed("HTTP 502"))
    }

    // MARK: Using a reset

    func testUsingAResetSendsExactlyOneRequestForTheSoonestCredit() async {
        let transport = RecordingTransport.answering("reset")
        let credits = [ResetCredit(id: "RateLimitResetCredit_sooner", expiresAt: now), ResetCredit(id: "RateLimitResetCredit_later")]
        let outcome = await redeemer(transport, credits: credits).redeem()
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(body(transport.requests[0]), ["credit_id": "RateLimitResetCredit_sooner", "redeem_request_id": "request-1"])
    }

    func testNothingIsSentWithoutACreditAListOrALogin() async {
        let empty = RecordingTransport.answering("reset")
        let none = await redeemer(empty, credits: []).redeem()
        XCTAssertEqual(none, .noCredit)
        XCTAssertTrue(empty.requests.isEmpty)

        let unread = RecordingTransport.answering("reset")
        let failing = CodexResetRedeemer(transport: unread, auth: { CodexProvider.Auth(accessToken: "t") },
                                         listCredits: { _ in throw FetchError(issue: .rateLimited) })
        let notRead = await failing.redeem()
        XCTAssertEqual(notRead, .notSent("the list of resets could not be read"))
        XCTAssertTrue(unread.requests.isEmpty)

        let loggedOut = RecordingTransport.answering("reset")
        let noLogin = await redeemer(loggedOut, auth: nil).redeem()
        XCTAssertEqual(noLogin, .loginRejected)
        XCTAssertTrue(loggedOut.requests.isEmpty)
    }

    func testALostAnswerIsAskedAgainWithTheSamePairInsteadOfSpendingASecondReset() async {
        let transport = RecordingTransport([
            .failure(URLError(.timedOut)),
            .success((200, Data(#"{"code":"already_redeemed"}"#.utf8))),
            .success((200, Data(#"{"code":"reset"}"#.utf8))),
        ])
        let ids = Counter()
        let redeemer = redeemer(transport, ids: ids)

        let first = await redeemer.redeem()
        XCTAssertEqual(first, .unconfirmed("no answer"))
        let second = await redeemer.redeem()
        XCTAssertEqual(second, .alreadyUsed, "already_redeemed proves the first request landed; nothing new was spent")
        XCTAssertEqual(body(transport.requests[1]), body(transport.requests[0]), "same reset, same key")
        XCTAssertEqual(ids.value, 1, "the retry must not mint a new key")

        let third = await redeemer.redeem()
        XCTAssertEqual(third, .done)
        XCTAssertEqual(body(transport.requests[2])["redeem_request_id"], "request-2", "a settled click gets a new key")
        XCTAssertEqual(transport.requests.count, 3)
    }

    /// The list a redeemer sees, changeable between clicks.
    private final class Listing: @unchecked Sendable {
        private let lock = NSLock()
        private var credits: [ResetCredit]
        init(_ credits: [ResetCredit]) { self.credits = credits }
        var current: [ResetCredit] {
            get { lock.withLock { credits } }
            set { lock.withLock { credits = newValue } }
        }
    }

    func testAfterAnUnclearAnswerAResetThatIsGoneIsNotChasedWithAnotherOne() async {
        let transport = RecordingTransport([.failure(URLError(.networkConnectionLost)),
                                            .success((200, Data(#"{"code":"reset"}"#.utf8)))])
        let listing = Listing([ResetCredit(id: "RateLimitResetCredit_a"), ResetCredit(id: "RateLimitResetCredit_b")])
        let redeemer = CodexResetRedeemer(transport: transport, auth: { CodexProvider.Auth(accessToken: "t") },
                                          listCredits: { _ in listing.current }, newRequestID: { "request-x" })

        let first = await redeemer.redeem()
        XCTAssertEqual(first, .unconfirmed("no answer"))

        // The first request did land: its reset has left the list, another one is still there.
        listing.current = [ResetCredit(id: "RateLimitResetCredit_b")]
        let second = await redeemer.redeem()
        XCTAssertEqual(second, .earlierResetGone)
        XCTAssertEqual(transport.requests.count, 1, "the other reset must not be spent to make up for it")

        // Only a new, separately confirmed click may use the next one.
        let third = await redeemer.redeem()
        XCTAssertEqual(third, .done)
        XCTAssertEqual(body(transport.requests[1])["credit_id"], "RateLimitResetCredit_b")
    }

    func testAnAnswerThatStaysUnclearKeepsRepeatingTheSameRequest() async {
        let transport = RecordingTransport([.failure(URLError(.timedOut)), .success((502, Data())),
                                            .success((200, Data(#"{"code":"mystery"}"#.utf8)))])
        let ids = Counter()
        let redeemer = redeemer(transport, ids: ids)
        for _ in 0..<3 {
            let outcome = await redeemer.redeem()
            guard case .unconfirmed = outcome else { return XCTFail("expected an unclear outcome, got \(outcome)") }
        }
        XCTAssertEqual(Set(transport.requests.map { body($0)["redeem_request_id"] ?? "" }), ["request-1"])
        XCTAssertEqual(ids.value, 1)
    }

    func testASecondClickWhileOneIsUnderWaySendsNothing() async {
        let transport = RecordingTransport.answering("reset")
        transport.delay = 300_000_000
        let redeemer = redeemer(transport)
        async let first = redeemer.redeem()
        try? await Task.sleep(nanoseconds: 100_000_000)
        let second = await redeemer.redeem()
        let firstOutcome = await first
        XCTAssertEqual(firstOutcome, .done)
        XCTAssertEqual(second, .notSent("a reset is already being used"))
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testTheRealTransportIsSwitchedOffOutsideTheApp() async throws {
        XCTAssertFalse(ResetGate.isArmed, "tests must never arm the gate")
        let request = try XCTUnwrap(CodexProvider.consumeRequest(creditID: "RateLimitResetCredit_a", requestID: "r1", auth: auth))
        do {
            _ = try await LiveResetTransport().send(request)
            XCTFail("the real transport must refuse to send in a test run")
        } catch {
            XCTAssertEqual(error as? ResetTransportError, .notArmed)
        }
        let outcome = await redeemer(LiveResetTransport()).redeem()
        XCTAssertEqual(outcome, .notSent("sending is switched off in this run"))
    }

    func testSnapshotsWithoutAResetCountStillDecode() throws {
        let old = #"{"quotas":[],"fetchedAt":0,"isLive":true}"#
        let snapshot = try JSONDecoder().decode(ProviderSnapshot.self, from: Data(old.utf8))
        XCTAssertNil(snapshot.resetCount)
    }
}
