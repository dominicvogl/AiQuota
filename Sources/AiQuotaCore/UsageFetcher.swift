import Foundation

public enum UsageFetcher {
    /// Live data if possible; otherwise the newest of what we already had, what this app last
    /// fetched before it was restarted, and what the CLI left on disk,
    /// together with the reason the live fetch failed.
    public static func fetch(_ provider: Provider, previous: ProviderStatus? = nil,
                             now: Date = Date()) async -> ProviderStatus {
        do {
            let snapshot: ProviderSnapshot
            switch provider {
            case .claude: snapshot = try await ClaudeProvider.fetchLive(now: now)
            case .codex: snapshot = try await CodexProvider.fetchLive(now: now)
            }
            LastLive.save(snapshot, for: provider)
            return ProviderStatus(snapshot: snapshot)
        } catch {
            let issue = (error as? FetchError)?.issue ?? .unexpected(error.localizedDescription)
            let onDisk: ProviderSnapshot?
            switch provider {
            case .claude: onDisk = ClaudeProvider.loadCached()
            case .codex: onDisk = CodexProvider.loadCached()
            }
            let best = [previous?.snapshot, LastLive.load(provider), onDisk]
                .compactMap { $0 }.max { $0.fetchedAt < $1.fetchedAt }
            return ProviderStatus(snapshot: best, issue: issue)
        }
    }
}

public extension UsageFetcher {
    /// The last numbers this app fetched itself, as remembered across restarts.
    static func remembered(_ provider: Provider) -> ProviderSnapshot? { LastLive.load(provider) }
}

/// How often the providers are asked.
public enum RefreshPolicy {
    /// Regular refresh.
    public static let interval: TimeInterval = 120
    /// The app never asks the same provider more often than this on its own (timer, wake,
    /// restart). A manual refresh always asks.
    public static let minimumGap: TimeInterval = 90
    public static let maxBackoff: TimeInterval = 30 * 60
    /// The list of Codex resets (with expiry) is a separate request; it is read this often at most.
    public static let resetListInterval: TimeInterval = 3600

    public static func isDue(manual: Bool, nextAttempt: Date?, now: Date) -> Bool {
        manual || (nextAttempt ?? .distantPast) <= now
    }

    /// How long to stay away after "too many requests": 4, 8, 16, then 30 minutes.
    public static func backoff(after previous: TimeInterval?) -> TimeInterval {
        min((previous ?? interval) * 2, maxBackoff)
    }
}

/// The last numbers this app fetched itself, kept across restarts — so a start with an
/// expired login shows yesterday's real numbers (marked as old) instead of nothing.
enum LastLive {
    /// The snapshot holds the plan name as displayed, so bump the version when plan names
    /// change — otherwise the old name shows up again after a restart.
    private static func key(_ provider: Provider) -> String { "lastLive.v2.\(provider.rawValue)" }

    static func save(_ snapshot: ProviderSnapshot, for provider: Provider) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: key(provider))
    }

    static func load(_ provider: Provider) -> ProviderSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: key(provider)) else { return nil }
        return try? JSONDecoder().decode(ProviderSnapshot.self, from: data)
    }
}
