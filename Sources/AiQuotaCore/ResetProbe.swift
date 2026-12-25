import Foundation

/// `--probe-resets`: asks once (GET only, nothing is spent) what each provider tells this app
/// about limit resets, and prints structure and counts — never ids or tokens.
public enum ResetProbe {
    public static func run() async -> String {
        var out: [String] = []
        out.append(contentsOf: await claude())
        out.append(contentsOf: await codex())
        return out.joined(separator: "\n")
    }

    private static func get(_ url: URL, headers: [String: String]) async -> (status: Int, body: [String: Any]?)? {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await HTTP.session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, JSON.object(data))
    }

    private static func claude() async -> [String] {
        guard let credentials = ClaudeProvider.loadCredentials(),
              credentials.expiresAt.map({ $0 > Date() }) ?? true else { return ["Claude: no valid login"] }
        let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
        guard let answer = await get(url, headers: ["Authorization": "Bearer \(credentials.accessToken)",
                                                    "anthropic-beta": "oauth-2025-04-20"]) else {
            return ["Claude: no answer"]
        }
        var lines = ["Claude grants read: HTTP \(answer.status)"]
        guard let block = answer.body?["cedar_ember"] else { return lines + ["  no cedar_ember field"] }
        lines.append(contentsOf: JSON.shape(block, prefix: "cedar_ember").map { "  \($0)" })
        if let object = block as? [String: Any] {
            lines.append("  eligible = \(object["eligible"] ?? "nil"), ineligible_reason = \(object["ineligible_reason"] ?? "nil")")
            lines.append("  next_grant_id present = \((object["next_grant_id"] as? String)?.isEmpty == false)")
            for grant in object["grants"] as? [[String: Any]] ?? [] {
                let shown = ["type", "resets_left", "clears", "usable_now", "paused", "gives_back_weekly", "ends_at"]
                lines.append("  grant: " + shown.map { "\($0)=\(grant[$0].map { "\($0)" } ?? "nil")" }.joined(separator: " "))
            }
        }
        return lines
    }

    private static func codex() async -> [String] {
        guard let auth = CodexProvider.loadAuth() else { return ["Codex: no login"] }
        let headers = CodexProvider.headers(auth)

        var lines: [String] = []
        if let usage = await get(CodexProvider.usageURL, headers: headers) {
            lines.append("Codex usage read: HTTP \(usage.status)")
            let keys = (usage.body ?? [:]).keys.sorted()
            lines.append("  top-level keys: \(keys.joined(separator: ", "))")
            if let embedded = usage.body?["rate_limit_reset_credits"] {
                lines.append(contentsOf: JSON.shape(embedded, prefix: "rate_limit_reset_credits").map { "  \($0)" })
                lines.append(contentsOf: credits(embedded))
            } else {
                lines.append("  no rate_limit_reset_credits field")
            }
        }
        if let list = await get(CodexProvider.resetCreditsURL, headers: headers) {
            lines.append("Codex reset-credit list: HTTP \(list.status)")
            if let body = list.body {
                lines.append(contentsOf: JSON.shape(body).map { "  \($0)" })
                lines.append(contentsOf: credits(body))
            }
        } else {
            lines.append("Codex reset-credit list: no answer")
        }
        return lines
    }

    private static func credits(_ value: Any) -> [String] {
        guard let object = value as? [String: Any] else { return [] }
        var lines = ["  available_count = \(object["available_count"] ?? "nil"), "
                     + "applicable_available_count = \(object["applicable_available_count"] ?? "nil")"]
        for credit in object["credits"] as? [[String: Any]] ?? [] {
            let shown = ["status", "reset_type", "expires_at", "is_supported_by_plan", "redeem_started_at"]
            lines.append("  credit: " + shown.map { "\($0)=\(credit[$0].map { "\($0)" } ?? "nil")" }.joined(separator: " "))
        }
        return lines
    }
}
