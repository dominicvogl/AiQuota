import Foundation

public enum Provider: String, CaseIterable, Sendable {
    case claude
    case codex

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        }
    }
}

public enum QuotaKind: Int, Sendable, Comparable, Codable {
    /// Short rolling window (Claude's 5-hour session, Codex's 5-hour window).
    case session = 0
    /// Weekly window across all models.
    case weekly = 1
    /// Weekly window scoped to one model (e.g. Fable).
    case model = 2

    public static func < (lhs: QuotaKind, rhs: QuotaKind) -> Bool { lhs.rawValue < rhs.rawValue }
}

public struct Quota: Equatable, Identifiable, Sendable, Codable {
    public var kind: QuotaKind
    /// Set for model-scoped limits, e.g. "Fable".
    public var modelName: String?
    /// 0...100
    public var usedPercent: Double
    public var resetsAt: Date?
    public var windowSeconds: TimeInterval?
    /// false: the window has reset since these numbers were fetched, so the level isn't known.
    public var isKnown = true

    public var id: String { "\(kind.rawValue)-\(modelName ?? "")" }

    public init(kind: QuotaKind, modelName: String? = nil, usedPercent: Double,
                resetsAt: Date? = nil, windowSeconds: TimeInterval? = nil) {
        self.kind = kind
        self.modelName = modelName
        // Not-a-number would slip through min/max.
        self.usedPercent = usedPercent.isNaN ? 0 : min(max(usedPercent, 0), 100)
        self.resetsAt = resetsAt
        self.windowSeconds = windowSeconds
    }

    public var remainingPercent: Double { 100 - usedPercent }

    /// A window whose reset time has passed has started over: nothing used yet.
    public func rolledOver(at now: Date) -> Quota {
        guard let resetsAt, resetsAt <= now else { return self }
        var copy = self
        copy.usedPercent = 0
        copy.resetsAt = nil
        return copy
    }

    /// The limit still exists, but what has been used since its reset is not known.
    public func unknown() -> Quota {
        var copy = self
        copy.usedPercent = 0
        copy.resetsAt = nil
        copy.isKnown = false
        return copy
    }

    /// How far through the window we are (0...1), if both reset time and window length are known.
    public func elapsedFraction(at now: Date) -> Double? {
        guard let resetsAt, let windowSeconds, windowSeconds > 0 else { return nil }
        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining >= 0 else { return nil }
        return min(max(1 - remaining / windowSeconds, 0), 1)
    }
}

public enum Severity: Int, Sendable, Comparable {
    case normal, warning, critical

    public static func < (lhs: Severity, rhs: Severity) -> Bool { lhs.rawValue < rhs.rawValue }

    public init(usedPercent: Double) {
        if usedPercent >= 90 { self = .critical }
        else if usedPercent >= 75 { self = .warning }
        else { self = .normal }
    }
}

public struct ProviderSnapshot: Equatable, Sendable, Codable {
    public var quotas: [Quota]
    public var plan: String?
    public var fetchedAt: Date
    /// true: fresh from the provider's API. false: read from what the CLI left on disk.
    public var isLive: Bool
    /// How many limit resets the account holds, if the provider says (Codex does).
    public var resetCount: Int?
    /// How many of them the provider would accept right now. Codex reports 0 here while it
    /// holds one that doesn't apply at the moment (seen with no limit reached). nil: not said.
    public var usableResetCount: Int?

    public init(quotas: [Quota], plan: String? = nil, fetchedAt: Date, isLive: Bool,
                resetCount: Int? = nil, usableResetCount: Int? = nil) {
        self.quotas = quotas.sorted { ($0.kind, $0.modelName ?? "") < ($1.kind, $1.modelName ?? "") }
        self.plan = plan
        self.fetchedAt = fetchedAt
        self.isLive = isLive
        self.resetCount = resetCount
        self.usableResetCount = usableResetCount
    }

    /// The snapshot as it should be shown at `now`.
    ///
    /// A limit whose reset time has passed has started over. Right after a fetch that means
    /// "nothing used yet". For old numbers we don't know what has been used since, so that
    /// limit is marked unknown rather than shown as a misleading 0 %.
    public func current(at now: Date) -> ProviderSnapshot {
        let fresh = now.timeIntervalSince(fetchedAt) <= ProviderStatus.staleAfter
        var copy = self
        copy.quotas = quotas.map { quota in
            guard let resetsAt = quota.resetsAt, resetsAt <= now else { return quota }
            return fresh ? quota.rolledOver(at: now) : quota.unknown()
        }
        return copy
    }
}

public enum ProviderIssue: Equatable, Sendable {
    case notLoggedIn
    case tokenExpired
    case rateLimited
    case network(String)
    case unexpected(String)
}

public struct ProviderStatus: Equatable, Sendable {
    public var snapshot: ProviderSnapshot?
    public var issue: ProviderIssue?

    public init(snapshot: ProviderSnapshot? = nil, issue: ProviderIssue? = nil) {
        self.snapshot = snapshot
        self.issue = issue
    }

    /// Data older than this is drawn dimmed.
    public static let staleAfter: TimeInterval = 10 * 60

    /// What can be shown at `now`, or nil if nothing trustworthy is left.
    public func current(at now: Date) -> ProviderSnapshot? {
        guard let shown = snapshot?.current(at: now), shown.quotas.contains(where: \.isKnown) else { return nil }
        return shown
    }

    public func isStale(at now: Date) -> Bool {
        guard let snapshot else { return false }
        return now.timeIntervalSince(snapshot.fetchedAt) > Self.staleAfter
    }
}

struct FetchError: Error {
    let issue: ProviderIssue
}
