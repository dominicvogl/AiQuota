import AppKit
import AiQuotaCore

/// Holds the latest numbers and refreshes them every two minutes.
///
/// Anthropic's usage endpoint has answered "too many requests" (twice, a minute apart, cause
/// unknown). So after a refusal the store backs off, and it never asks on its own more often
/// than `RefreshPolicy.minimumGap` — e.g. not again right after a restart.
@MainActor
final class UsageStore {
    private(set) var statuses: [Provider: ProviderStatus] = [:]
    private(set) var lastRefresh: Date?
    private(set) var isRefreshing = false
    /// When each provider is asked next on its own.
    private(set) var nextAttempt: [Provider: Date] = [:]
    var onChange: (() -> Void)?

    private var backoff: [Provider: TimeInterval] = [:]
    private var timer: Timer?
    /// A reset was attempted while a refresh was under way: ask once more when that one is done.
    private var refreshAgain = false

    // MARK: Codex limit resets

    /// Codex's usable resets with their expiry, from a separate list that is read hourly at most.
    private(set) var codexCredits: [ResetCredit] = []
    private var creditsReadAt: Date?
    private var isReadingCredits = false

    /// How many resets Codex says the account holds (comes with every usage answer).
    var codexResetCount: Int? { statuses[.codex]?.snapshot?.resetCount }

    /// How many of them Codex would accept right now.
    var codexUsableResetCount: Int? {
        guard let snapshot = statuses[.codex]?.snapshot, let held = snapshot.resetCount else { return nil }
        return min(snapshot.usableResetCount ?? held, held)
    }

    /// When the reset that would be used next expires — only while the list agrees with the count,
    /// so an hour-old list never stands in for a reset spent or granted since.
    var codexNextResetExpiry: Date? {
        codexCredits.count == codexResetCount ? codexCredits.first?.expiresAt : nil
    }

    /// A failure here only costs the expiry text, never the bars.
    private func readCodexCreditsIfDue() {
        guard let count = codexResetCount, count > 0 else {
            codexCredits = []
            return
        }
        if let creditsReadAt, Date().timeIntervalSince(creditsReadAt) < RefreshPolicy.resetListInterval { return }
        guard !isReadingCredits, let auth = CodexProvider.loadAuth() else { return }
        isReadingCredits = true
        Task {
            let credits = try? await CodexProvider.fetchResetCredits(auth: auth)
            self.isReadingCredits = false
            self.creditsReadAt = Date()
            if let credits {
                self.codexCredits = credits
                let expiry = credits.first?.expiresAt?.formatted(date: .abbreviated, time: .shortened) ?? "-"
                Diagnostics.log("codex resets: count \(count), \(credits.count) usable in the list, next expires \(expiry)")
                self.onChange?()
            } else {
                Diagnostics.log("codex resets: the list could not be read")
            }
        }
    }

    /// After an attempt to use a reset: fresh numbers and a fresh list, now.
    func refreshAfterReset() {
        creditsReadAt = nil
        codexCredits = []
        // A refresh already under way may have asked before the reset, so its numbers don't count.
        if isRefreshing { refreshAgain = true } else { refresh(manual: true) }
    }

    /// Fixed list without fetching — for `--selftest`.
    func load(credits: [ResetCredit]) {
        codexCredits = credits
        creditsReadAt = Date()
        onChange?()
    }

    func start() {
        // Numbers this app fetched moments ago (before a restart) are shown right away
        // instead of asking again too soon.
        let now = Date()
        for provider in Provider.allCases {
            guard let snapshot = UsageFetcher.remembered(provider),
                  now.timeIntervalSince(snapshot.fetchedAt) < RefreshPolicy.minimumGap else { continue }
            statuses[provider] = ProviderStatus(snapshot: snapshot)
            nextAttempt[provider] = snapshot.fetchedAt.addingTimeInterval(RefreshPolicy.minimumGap)
            lastRefresh = max(lastRefresh ?? .distantPast, snapshot.fetchedAt)
        }
        refresh()

        let timer = Timer(timeInterval: RefreshPolicy.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        timer.tolerance = 10
        // .common so it also fires while the menu is open.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // Give the network a moment to come back after sleep.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.refresh()
            }
        }
    }

    func status(_ provider: Provider) -> ProviderStatus {
        statuses[provider] ?? ProviderStatus()
    }

    /// Asks every provider that is due; the others keep their current numbers.
    /// - Parameter manual: the user asked for it — then every provider is asked, right away.
    func refresh(manual: Bool = false) {
        guard !isRefreshing else { return }
        let now = Date()
        let due = Provider.allCases.filter {
            RefreshPolicy.isDue(manual: manual, nextAttempt: nextAttempt[$0], now: now)
        }
        guard !due.isEmpty else {
            // Nothing to fetch, but there may be remembered numbers to show (right after a start).
            onChange?()
            return
        }

        isRefreshing = true
        onChange?()
        let previous = statuses
        Task {
            let fetched = await withTaskGroup(of: (Provider, ProviderStatus).self) { group in
                for provider in due {
                    let known = previous[provider]
                    group.addTask { (provider, await UsageFetcher.fetch(provider, previous: known)) }
                }
                var results: [Provider: ProviderStatus] = [:]
                for await (provider, status) in group { results[provider] = status }
                return results
            }
            let finished = Date()
            for (provider, status) in fetched {
                self.statuses[provider] = status
                if status.issue == .rateLimited {
                    let wait = RefreshPolicy.backoff(after: self.backoff[provider])
                    self.backoff[provider] = wait
                    self.nextAttempt[provider] = finished.addingTimeInterval(wait)
                } else {
                    self.backoff[provider] = nil
                    self.nextAttempt[provider] = finished.addingTimeInterval(RefreshPolicy.minimumGap)
                }
            }
            self.lastRefresh = finished
            self.isRefreshing = false
            Diagnostics.log(Diagnostics.describe(self.statuses))
            self.onChange?()
            if fetched[.codex]?.issue == nil, fetched[.codex] != nil { self.readCodexCreditsIfDue() }
            if self.refreshAgain {
                self.refreshAgain = false
                self.refresh(manual: true)
            }
        }
    }

    /// Puts fixed numbers in place without fetching — for `--selftest`.
    func load(_ statuses: [Provider: ProviderStatus]) {
        self.statuses = statuses
        lastRefresh = Date()
        onChange?()
    }

    /// Refreshes unless the numbers are already fresh.
    func refreshIfOlder(than age: TimeInterval) {
        guard let lastRefresh else { return refresh() }
        if Date().timeIntervalSince(lastRefresh) > age { refresh() }
    }
}
