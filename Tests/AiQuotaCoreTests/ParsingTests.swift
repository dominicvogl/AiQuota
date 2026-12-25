import XCTest
@testable import AiQuotaCore

final class ParsingTests: XCTestCase {
    private func json(_ string: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(string.utf8)) as! [String: Any]
    }

    // MARK: Claude

    func testClaudeLimitsList() {
        let quotas = ClaudeProvider.parseUsage(json("""
        {
          "five_hour": {"utilization": 15, "resets_at": "2026-12-25T17:00:00+00:00"},
          "seven_day": {"utilization": 4, "resets_at": "2026-12-31T12:00:00+00:00"},
          "seven_day_opus": null,
          "limits": [
            {"kind": "session", "group": "session", "percent": 15, "resets_at": "2026-12-25T17:00:00.123456+00:00", "scope": null},
            {"kind": "weekly_all", "group": "weekly", "percent": 4, "resets_at": "2026-12-31T12:00:00+00:00", "scope": null},
            {"kind": "weekly_scoped", "group": "weekly", "percent": 7, "resets_at": "2026-12-31T12:00:00+00:00",
             "scope": {"model": {"id": null, "display_name": "Fable"}, "surface": null}, "scope_key": "fable"},
            {"kind": "something_new", "percent": 99}
          ]
        }
        """))
        XCTAssertEqual(quotas.map(\.kind), [.session, .weekly, .model])
        XCTAssertEqual(quotas.map(\.usedPercent), [15, 4, 7])
        XCTAssertEqual(quotas[2].modelName, "Fable")
        XCTAssertEqual(quotas[0].windowSeconds, 5 * 3600)
        XCTAssertNotNil(quotas[0].resetsAt, "fractional seconds must parse")
        XCTAssertEqual(quotas[1].resetsAt, Timestamp.parse("2026-12-31T12:00:00Z"))
    }

    func testClaudeScopedLimitFallsBackToScopeKey() {
        let quotas = ClaudeProvider.parseUsage(json("""
        {"limits": [{"kind": "weekly_scoped", "percent": 12, "resets_at": null, "scope": null, "scope_key": "fable"}]}
        """))
        XCTAssertEqual(quotas.first?.modelName, "Fable")
    }

    func testClaudeLegacyFields() {
        let quotas = ClaudeProvider.parseUsage(json("""
        {
          "five_hour": {"utilization": 31.5, "resets_at": "2026-12-25T17:00:00+00:00"},
          "seven_day": {"utilization": 60, "resets_at": null},
          "seven_day_opus": {"utilization": 80, "resets_at": null},
          "seven_day_sonnet": null
        }
        """))
        XCTAssertEqual(quotas.map(\.kind), [.session, .weekly, .model])
        XCTAssertEqual(quotas[0].usedPercent, 31.5)
        XCTAssertEqual(quotas[2].modelName, "Opus")
    }

    func testClaudeCredentials() {
        let credentials = ClaudeProvider.parseCredentials(Data("""
        {"claudeAiOauth": {"accessToken": "test-token", "refreshToken": "x", "expiresAt": 1798200000000,
                           "scopes": ["user:inference"], "subscriptionType": "max"}}
        """.utf8))
        XCTAssertEqual(credentials?.accessToken, "test-token")
        XCTAssertEqual(credentials?.expiresAt, Date(timeIntervalSince1970: 1_798_200_000))
        XCTAssertEqual(credentials?.plan, "Max")
        XCTAssertNil(ClaudeProvider.parseCredentials(Data("{}".utf8)))
    }

    func testClaudePlanNames() {
        XCTAssertEqual(ClaudeProvider.planName("max", tier: "default_claude_max_5x"), "Max 5x")
        XCTAssertEqual(ClaudeProvider.planName("claude_max", tier: "default_claude_max_20x"), "Max 20x")
        XCTAssertEqual(ClaudeProvider.planName("max", tier: "something_else"), "Max")
        XCTAssertEqual(ClaudeProvider.planName("max"), "Max")
        XCTAssertEqual(ClaudeProvider.planName("pro", tier: "default_claude_ai"), "Pro")
        let credentials = ClaudeProvider.parseCredentials(Data("""
        {"claudeAiOauth": {"accessToken": "test-token", "subscriptionType": "max",
                           "rateLimitTier": "default_claude_max_5x"}}
        """.utf8))
        XCTAssertEqual(credentials?.plan, "Max 5x")
    }

    // MARK: Codex

    func testCodexUsageWeeklyOnly() {
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let quotas = CodexProvider.parseUsage(json("""
        {"plan_type": "prolite",
         "rate_limit": {"allowed": true, "limit_reached": false,
           "primary_window": {"used_percent": 5, "limit_window_seconds": 604800, "reset_after_seconds": 600000, "reset_at": 1798803427},
           "secondary_window": null}}
        """), now: now)
        XCTAssertEqual(quotas.count, 1)
        XCTAssertEqual(quotas[0].kind, .weekly, "a 7-day primary window is the weekly limit, not the session")
        XCTAssertEqual(quotas[0].usedPercent, 5)
        XCTAssertEqual(quotas[0].resetsAt, Date(timeIntervalSince1970: 1_798_803_427))
    }

    func testCodexUsageBothWindows() {
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let quotas = CodexProvider.parseUsage(json("""
        {"rate_limit": {
           "primary_window": {"used_percent": 39, "limit_window_seconds": 18000, "reset_after_seconds": 3600},
           "secondary_window": {"used_percent": 17, "limit_window_seconds": 604800, "reset_at": 1798358411}}}
        """), now: now)
        XCTAssertEqual(quotas.map(\.kind), [.session, .weekly])
        XCTAssertEqual(quotas[0].resetsAt, now.addingTimeInterval(3600), "falls back to reset_after_seconds")
    }

    func testCodexLogLine() {
        let line = Data("""
        {"timestamp":"2026-12-25T13:07:12.947Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"codex","limit_name":null,"primary":{"used_percent":5.0,"window_minutes":10080,"resets_at":1798803427},"secondary":null,"credits":{"has_credits":false,"unlimited":false,"balance":"0"},"plan_type":"prolite"}}}
        """.utf8)
        let snapshot = CodexProvider.parseLogLine(line)
        XCTAssertEqual(snapshot?.quotas.map(\.kind), [.weekly])
        XCTAssertEqual(snapshot?.quotas.first?.usedPercent, 5)
        XCTAssertEqual(snapshot?.quotas.first?.windowSeconds, 604800)
        XCTAssertEqual(snapshot?.isLive, false)
        XCTAssertEqual(snapshot?.plan, "Pro 100")
        XCTAssertEqual(snapshot?.fetchedAt, Timestamp.parse("2026-12-25T13:07:12Z"))
    }

    func testCodexPlanNames() {
        XCTAssertEqual(CodexProvider.planName("prolite"), "Pro 100")
        XCTAssertEqual(CodexProvider.planName("pro"), "Pro 200")
        XCTAssertEqual(CodexProvider.planName("promax"), "Pro 500")
        XCTAssertEqual(CodexProvider.planName("plus"), "Plus")
        XCTAssertEqual(CodexProvider.planName("edu_plus"), "Edu Plus")
        XCTAssertNil(CodexProvider.planName(""))
    }

    func testCodexLogLineIgnoresOtherLimitIDs() {
        let line = Data("""
        {"timestamp":"2026-12-25T13:07:12.947Z","payload":{"rate_limits":{"limit_id":"premium","primary":{"used_percent":50.0,"window_minutes":300,"resets_at":1798803427},"secondary":null}}}
        """.utf8)
        XCTAssertNil(CodexProvider.parseLogLine(line))
    }

    // MARK: Model

    func testQuotaRollsOverAfterReset() {
        let reset = Date(timeIntervalSince1970: 1000)
        let quota = Quota(kind: .session, usedPercent: 80, resetsAt: reset, windowSeconds: 18000)
        XCTAssertEqual(quota.rolledOver(at: reset.addingTimeInterval(-1)).usedPercent, 80)
        let after = quota.rolledOver(at: reset.addingTimeInterval(1))
        XCTAssertEqual(after.usedPercent, 0)
        XCTAssertNil(after.resetsAt)
    }

    func testFreshSnapshotShowsResetLimitAsZero() {
        let now = Date(timeIntervalSince1970: 100_000)
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .session, usedPercent: 80, resetsAt: now.addingTimeInterval(-30)),
            Quota(kind: .weekly, usedPercent: 40, resetsAt: now.addingTimeInterval(86400)),
        ], fetchedAt: now.addingTimeInterval(-90), isLive: true)
        let shown = snapshot.current(at: now)
        XCTAssertEqual(shown.quotas.map(\.usedPercent), [0, 40])
        XCTAssertEqual(shown.quotas.map(\.isKnown), [true, true])
    }

    func testOldSnapshotMarksResetLimitUnknownInsteadOfZero() {
        let now = Date(timeIntervalSince1970: 100_000)
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .session, usedPercent: 80, resetsAt: now.addingTimeInterval(-3600)),
            Quota(kind: .weekly, usedPercent: 40, resetsAt: now.addingTimeInterval(86400)),
        ], fetchedAt: now.addingTimeInterval(-3 * 3600), isLive: true)
        let shown = snapshot.current(at: now)
        XCTAssertEqual(shown.quotas.map(\.isKnown), [false, true], "position is kept, level is unknown")
        XCTAssertEqual(shown.quotas[1].usedPercent, 40)
        XCTAssertNotNil(ProviderStatus(snapshot: snapshot).current(at: now))
    }

    func testSnapshotWithNothingKnownIsNotShown() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .session, usedPercent: 10, resetsAt: now.addingTimeInterval(-5 * 86400)),
            Quota(kind: .weekly, usedPercent: 20, resetsAt: now.addingTimeInterval(-86400)),
        ], fetchedAt: now.addingTimeInterval(-6 * 86400), isLive: false)
        XCTAssertNil(ProviderStatus(snapshot: snapshot, issue: .tokenExpired).current(at: now))
        let groups = StatusIcon.groups(for: [(.claude, ProviderStatus(snapshot: snapshot, issue: .tokenExpired))],
                                       now: now, showRemaining: false, showPercent: false)
        XCTAssertEqual(groups, [IconGroup(provider: .claude, bars: [], dimmed: true)], "a dash, not three empty bars")
    }

    func testIconKeepsBarPositionsForUnknownLimits() {
        let now = Date(timeIntervalSince1970: 100_000)
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .session, usedPercent: 80, resetsAt: now.addingTimeInterval(-3600)),
            Quota(kind: .weekly, usedPercent: 40, resetsAt: now.addingTimeInterval(86400)),
            Quota(kind: .model, modelName: "Fable", usedPercent: 95, resetsAt: now.addingTimeInterval(86400)),
        ], fetchedAt: now.addingTimeInterval(-3 * 3600), isLive: true)
        let groups = StatusIcon.groups(for: [(.claude, ProviderStatus(snapshot: snapshot)),
                                             (.codex, ProviderStatus(issue: .notLoggedIn))],
                                       now: now, showRemaining: false, showPercent: true)
        XCTAssertEqual(groups.count, 1, "a provider without a login is left out")
        XCTAssertEqual(groups[0].bars.map(\.unknown), [true, false, false])
        XCTAssertEqual(groups[0].bars.map(\.text), ["?", "40", "95"])
        XCTAssertEqual(groups[0].bars[2].severity, .critical)
        XCTAssertTrue(groups[0].dimmed)
        XCTAssertTrue(StatusIcon.needsColor(groups))
    }

    func testSnapshotSurvivesEncoding() throws {
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .model, modelName: "Fable", usedPercent: 7,
                  resetsAt: Date(timeIntervalSince1970: 1_798_803_427), windowSeconds: 604800),
        ], plan: "Max", fetchedAt: Date(timeIntervalSince1970: 1_798_200_000), isLive: true)
        let decoded = try JSONDecoder().decode(ProviderSnapshot.self, from: JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded, snapshot)
    }

    func testIconLabelsNameEachBar() {
        let now = Date(timeIntervalSince1970: 100_000)
        let claude = ProviderSnapshot(quotas: [
            Quota(kind: .model, modelName: "Fable", usedPercent: 8),
            Quota(kind: .session, usedPercent: 22),
            Quota(kind: .weekly, usedPercent: 5),
        ], fetchedAt: now, isLive: true)
        let codex = ProviderSnapshot(quotas: [Quota(kind: .weekly, usedPercent: 7)], fetchedAt: now, isLive: true)
        let statuses: [(Provider, ProviderStatus)] = [(.claude, ProviderStatus(snapshot: claude)),
                                                      (.codex, ProviderStatus(snapshot: codex))]
        let groups = StatusIcon.groups(for: statuses, now: now, showRemaining: false, showPercent: false)
        // Session first, whatever order the provider sends.
        XCTAssertEqual(groups.map { $0.bars.map(\.label) }, [["5h", "Wo.", "Fab"], ["Wo."]].map { $0.map(Optional.some) }
                       .map { $0.map { $0 == "Wo." ? L10n.t("Wo.", "Wk.") : $0 } })
        XCTAssertEqual(groups.map { $0.bars.map(\.shortLabel) }, [["S", "W", "F"], ["W"]])
        for label in ["5h", "Wo.", "Wk.", "Fab", "Son", "Opu"] {
            XCTAssertLessThanOrEqual(StatusIcon.uprightLabelLength(label), StatusIcon.height,
                                     "\(label) must fit the icon's height when turned upright")
        }

        let plain = StatusIcon.groups(for: statuses, now: now, showRemaining: false, showPercent: false,
                                      showLabels: false)
        XCTAssertEqual(plain.flatMap { $0.bars.map(\.label) }, [nil, nil, nil, nil])
        let beside = StatusIcon.image(groups: groups, foreground: nil, labels: .beside).size.width
        let below = StatusIcon.image(groups: groups, foreground: nil, labels: .below).size.width
        let bare = StatusIcon.image(groups: plain, foreground: nil).size.width
        XCTAssertGreaterThan(beside, below, "one letter under each bar is the narrow fallback")
        XCTAssertGreaterThan(below, bare)
        XCTAssertLessThan(beside, 125, "must stay narrow enough for the strip beside a MacBook notch")
    }

    func testModelLabelAvoidsClashWithSessionAndWeek() {
        XCTAssertEqual(L10n.shortLabel(for: Quota(kind: .model, modelName: "Fable", usedPercent: 0)), "F")
        XCTAssertEqual(L10n.shortLabel(for: Quota(kind: .model, modelName: "Opus", usedPercent: 0)), "O")
        XCTAssertEqual(L10n.shortLabel(for: Quota(kind: .model, modelName: "Sonnet", usedPercent: 0)), "So")
        XCTAssertEqual(L10n.barLabel(for: Quota(kind: .model, modelName: "Fable", usedPercent: 0)), "Fab")
        XCTAssertEqual(L10n.barLabel(for: Quota(kind: .model, modelName: "Sonnet", usedPercent: 0)), "Son")
        XCTAssertEqual(L10n.barLabel(for: Quota(kind: .session, usedPercent: 0)), "5h")
    }

    func testBackoffAfterRateLimitGrowsAndIsCapped() {
        var wait: TimeInterval?
        var waits: [TimeInterval] = []
        for _ in 0..<6 {
            wait = RefreshPolicy.backoff(after: wait)
            waits.append(wait!)
        }
        XCTAssertEqual(waits, [240, 480, 960, 1800, 1800, 1800])
        XCTAssertLessThan(RefreshPolicy.minimumGap, RefreshPolicy.interval,
                          "the regular refresh must never be held back by the minimum gap")
    }

    func testManualRefreshAlwaysAsksAndAutomaticWaits() {
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let later = now.addingTimeInterval(60)
        XCTAssertTrue(RefreshPolicy.isDue(manual: false, nextAttempt: nil, now: now))
        XCTAssertFalse(RefreshPolicy.isDue(manual: false, nextAttempt: later, now: now))
        XCTAssertTrue(RefreshPolicy.isDue(manual: false, nextAttempt: now, now: now))
        XCTAssertTrue(RefreshPolicy.isDue(manual: true, nextAttempt: later, now: now),
                      "⌘R must never be swallowed")
    }

    func testRateLimitMessageNamesTheRetryTime() {
        let retry = Date(timeIntervalSince1970: 1_798_200_000)
        let withTime = L10n.describe(.rateLimited, provider: .claude, retryAt: retry)
        XCTAssertTrue(withTime.contains(retry.formatted(date: .omitted, time: .shortened)))
        XCTAssertNotEqual(withTime, L10n.describe(.rateLimited, provider: .claude))
    }

    func testElapsedFraction() {
        let now = Date(timeIntervalSince1970: 10_000)
        let quota = Quota(kind: .session, usedPercent: 10, resetsAt: now.addingTimeInterval(4500), windowSeconds: 18000)
        XCTAssertEqual(quota.elapsedFraction(at: now) ?? -1, 0.75, accuracy: 0.0001)
        XCTAssertNil(Quota(kind: .session, usedPercent: 10).elapsedFraction(at: now))
    }

    func testSeverityThresholds() {
        XCTAssertEqual(Severity(usedPercent: 74.9), .normal)
        XCTAssertEqual(Severity(usedPercent: 75), .warning)
        XCTAssertEqual(Severity(usedPercent: 90), .critical)
    }

    func testSnapshotSortsSessionWeekModel() {
        let snapshot = ProviderSnapshot(quotas: [
            Quota(kind: .model, modelName: "Fable", usedPercent: 7),
            Quota(kind: .weekly, usedPercent: 4),
            Quota(kind: .session, usedPercent: 15),
        ], fetchedAt: Date(), isLive: true)
        XCTAssertEqual(snapshot.quotas.map(\.kind), [.session, .weekly, .model])
    }

    func testUsedPercentIsClamped() {
        XCTAssertEqual(Quota(kind: .weekly, usedPercent: 140).usedPercent, 100)
        XCTAssertEqual(Quota(kind: .weekly, usedPercent: -3).usedPercent, 0)
    }

    // MARK: Numbers that make no sense

    // A provider's answer and the files the CLIs leave behind are outside this app's control.
    // Whatever number they hold, the app must not crash on it.

    func testNumbersThatAreNoNumbersAreNotRead() {
        for text in ["nan", "NaN", "inf", "-inf", "infinity"] {
            XCTAssertNil(JSON.double(text), text)
        }
        XCTAssertEqual(JSON.double("12.5"), 12.5)
        XCTAssertEqual(JSON.double(NSNumber(value: 7)), 7)

        let claude = ClaudeProvider.parseUsage(json("""
        {"limits": [{"kind": "session", "percent": "nan", "resets_at": null},
                    {"kind": "weekly_all", "percent": 40, "resets_at": null}]}
        """))
        XCTAssertEqual(claude.map(\.kind), [.weekly])
        XCTAssertEqual(Quota(kind: .weekly, usedPercent: .nan).usedPercent, 0)
    }

    func testAbsurdNumbersAreShownWithoutCrashing() {
        let now = Date(timeIntervalSince1970: 1_798_200_000)
        let quotas = CodexProvider.parseUsage(json("""
        {"rate_limit": {"primary_window": {"used_percent": 1e300, "limit_window_seconds": 18000, "reset_at": 1e300},
                        "secondary_window": {"used_percent": 20, "limit_window_seconds": 604800,
                                             "reset_after_seconds": 1e300}}}
        """), now: now)
        XCTAssertEqual(quotas.map(\.usedPercent), [100, 20])
        XCTAssertNil(quotas[0].resetsAt, "a reset time that can't be a real time is dropped")
        for quota in quotas {
            _ = L10n.reset(quota, now: now)
            _ = L10n.percent(quota.usedPercent)
        }
        let groups = StatusIcon.groups(for: [(.codex, ProviderStatus(snapshot: ProviderSnapshot(
            quotas: quotas, fetchedAt: now, isLive: true)))], now: now, showRemaining: false, showPercent: true)
        XCTAssertEqual(groups.first?.bars.count, 2)

        for interval in [TimeInterval.infinity, -.infinity, .nan, 1e300, -1e300] {
            XCTAssertFalse(L10n.duration(interval).isEmpty)
            XCTAssertFalse(L10n.age(now.addingTimeInterval(-interval), now: now).isEmpty)
        }
        XCTAssertFalse(L10n.percent(.nan).isEmpty)
        XCTAssertFalse(L10n.percent(1e300).isEmpty)

        XCTAssertNil(CodexProvider.parseResetCounts(json(#"{"rate_limit_reset_credits": {"available_count": 1e300}}"#)))
        XCTAssertNil(ClaudeProvider.parseCredentials(Data(
            #"{"claudeAiOauth": {"accessToken": "test-token", "expiresAt": 1e300}}"#.utf8))?.expiresAt)
    }
}
