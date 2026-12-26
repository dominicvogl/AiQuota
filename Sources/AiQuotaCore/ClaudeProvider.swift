import Foundation

/// Reads Claude usage with the login Claude Code already has.
///
/// Strictly read-only: the token is never refreshed or written back, so this can't
/// log Claude Code out. If the token has expired, Claude Code renews it the next time it runs.
public enum ClaudeProvider {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let keychainService = "Claude Code-credentials"
    static let sessionWindow: TimeInterval = 5 * 3600
    static let weekWindow: TimeInterval = 7 * 86400

    struct Credentials {
        var accessToken: String
        var expiresAt: Date?
        var plan: String?
    }

    // MARK: Live

    public static func fetchLive(now: Date = Date()) async throws -> ProviderSnapshot {
        guard let credentials = loadCredentials() else {
            throw FetchError(issue: .notLoggedIn)
        }
        if let expiresAt = credentials.expiresAt, expiresAt <= now {
            throw FetchError(issue: .tokenExpired)
        }
        let data = try await HTTP.getJSON(usageURL, headers: [
            "Authorization": "Bearer \(credentials.accessToken)",
            "anthropic-beta": "oauth-2025-04-20",
        ])
        DebugFlags.logShape("claude", data)
        guard let root = JSON.object(data) else {
            throw FetchError(issue: .unexpected("usage response is not JSON"))
        }
        let quotas = parseUsage(root)
        guard !quotas.isEmpty else {
            throw FetchError(issue: .unexpected("usage response has no limits"))
        }
        return ProviderSnapshot(quotas: quotas, plan: credentials.plan ?? cachedPlan(),
                                fetchedAt: now, isLive: true)
    }

    // MARK: Parsing

    /// Understands the current `limits` list and the older `five_hour` / `seven_day` fields.
    public static func parseUsage(_ root: [String: Any]) -> [Quota] {
        if let limits = root["limits"] as? [[String: Any]] {
            let quotas = limits.compactMap(parseLimit)
            if !quotas.isEmpty { return quotas }
        }
        var quotas: [Quota] = []
        let legacy: [(String, QuotaKind, String?, TimeInterval)] = [
            ("five_hour", .session, nil, sessionWindow),
            ("seven_day", .weekly, nil, weekWindow),
            ("seven_day_opus", .model, "Opus", weekWindow),
            ("seven_day_sonnet", .model, "Sonnet", weekWindow),
        ]
        for (key, kind, model, window) in legacy {
            guard let entry = root[key] as? [String: Any],
                  let used = JSON.double(entry["utilization"]) else { continue }
            quotas.append(Quota(kind: kind, modelName: model, usedPercent: used,
                                resetsAt: date(entry["resets_at"]), windowSeconds: window))
        }
        return quotas
    }

    private static func parseLimit(_ limit: [String: Any]) -> Quota? {
        guard let kindName = limit["kind"] as? String,
              let used = JSON.double(limit["percent"]) else { return nil }
        let resetsAt = date(limit["resets_at"])
        switch kindName {
        case "session":
            return Quota(kind: .session, usedPercent: used, resetsAt: resetsAt, windowSeconds: sessionWindow)
        case "weekly_all":
            return Quota(kind: .weekly, usedPercent: used, resetsAt: resetsAt, windowSeconds: weekWindow)
        case "weekly_scoped":
            let scope = limit["scope"] as? [String: Any]
            let model = scope?["model"] as? [String: Any]
            let name = (model?["display_name"] as? String)
                ?? (limit["scope_key"] as? String)?.capitalized
                ?? "Model"
            return Quota(kind: .model, modelName: name, usedPercent: used,
                         resetsAt: resetsAt, windowSeconds: weekWindow)
        default:
            return nil
        }
    }

    private static func date(_ value: Any?) -> Date? {
        (value as? String).flatMap(Timestamp.parse)
    }

    // MARK: What Claude Code left on disk

    /// The last usage Claude Code itself fetched (`cachedUsageUtilization` in ~/.claude.json).
    /// Can be days old, so it's only a fallback.
    public static func loadCached() -> ProviderSnapshot? {
        guard let root = stateFile(),
              let cached = root["cachedUsageUtilization"] as? [String: Any],
              let usage = cached["utilization"] as? [String: Any],
              let fetchedAtMs = JSON.double(cached["fetchedAtMs"]) else { return nil }
        let quotas = parseUsage(usage)
        guard !quotas.isEmpty else { return nil }
        return ProviderSnapshot(quotas: quotas, plan: cachedPlan(),
                                fetchedAt: Date(timeIntervalSince1970: fetchedAtMs / 1000), isLive: false)
    }

    private static func cachedPlan() -> String? {
        guard let account = stateFile()?["oauthAccount"] as? [String: Any],
              let type = account["organizationType"] as? String else { return nil }
        return planName(type, tier: account["organizationRateLimitTier"] as? String)
    }

    /// Max comes in two sizes; which one is only in the tier, e.g. "default_claude_max_5x".
    static func planName(_ raw: String, tier: String? = nil) -> String? {
        let trimmed = raw.replacingOccurrences(of: "claude_", with: "")
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "max", let tier,
           let size = tier.range(of: "(?<=max_)[0-9]+x$", options: .regularExpression) {
            return "Max \(tier[size])"
        }
        return trimmed.split(separator: "_").map { $0.capitalized }.joined(separator: " ")
    }

    private static func stateFile() -> [String: Any]? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = [home.appendingPathComponent(".claude.json")]
        if let dir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !dir.isEmpty {
            candidates.insert(URL(fileURLWithPath: dir).appendingPathComponent(".claude.json"), at: 0)
        }
        for url in candidates {
            if let data = try? Data(contentsOf: url), let root = JSON.object(data) { return root }
        }
        return nil
    }

    // MARK: Credentials

    /// How long Claude Code's current login stays valid. For diagnostics; never exposes the token.
    public static func loginValidity(now: Date = Date()) -> TimeInterval? {
        loadCredentials()?.expiresAt?.timeIntervalSince(now)
    }

    static func loadCredentials() -> Credentials? {
        for data in credentialSources() {
            if let credentials = parseCredentials(data) { return credentials }
        }
        return nil
    }

    /// Keychain first (how Claude Code stores its login on macOS), then the plain file.
    /// The Keychain is read through `/usr/bin/security`, the same tool Claude Code uses,
    /// so macOS doesn't ask for permission again.
    private static func credentialSources() -> [Data] {
        var sources: [Data] = []
        let user = NSUserName()
        let queries = [
            ["find-generic-password", "-a", user, "-s", keychainService, "-w"],
            ["find-generic-password", "-s", keychainService, "-w"],
        ]
        for query in queries {
            if let data = Shell.run("/usr/bin/security", query), !data.isEmpty {
                sources.append(data)
                break
            }
        }
        let configDir = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude")
        if let data = try? Data(contentsOf: configDir.appendingPathComponent(".credentials.json")) {
            sources.append(data)
        }
        return sources
    }

    static func parseCredentials(_ data: Data) -> Credentials? {
        guard let root = JSON.object(data),
              let oauth = root["claudeAiOauth"] as? [String: Any],
              let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        let expiresAt = JSON.double(oauth["expiresAt"]).map { Date(timeIntervalSince1970: $0 / 1000) }
        let plan = (oauth["subscriptionType"] as? String)
            .flatMap { planName($0, tier: oauth["rateLimitTier"] as? String) }
        return Credentials(accessToken: token, expiresAt: expiresAt, plan: plan)
    }
}
