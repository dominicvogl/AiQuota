import SwiftUI
import AiQuotaCore

/// The content of the dropdown: per provider one row per limit with used / left / reset.
struct QuotaPanel: View {
    var statuses: [(Provider, ProviderStatus)]
    var now: Date
    var showRemaining: Bool
    /// When a provider that refused the last request will be asked again.
    var retryAt: [Provider: Date] = [:]
    /// "1 Reset verfügbar · …" for a provider that holds limit resets.
    var resetNotes: [Provider: String] = [:]

    static let width: CGFloat = 300

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(statuses, id: \.0) { provider, status in
                ProviderSection(provider: provider, status: status, now: now, showRemaining: showRemaining,
                                retryAt: retryAt[provider], resetNote: resetNotes[provider])
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(width: Self.width, alignment: .leading)
    }
}

private struct ProviderSection: View {
    var provider: Provider
    var status: ProviderStatus
    var now: Date
    var showRemaining: Bool
    var retryAt: Date?
    var resetNote: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: StatusIcon.symbolName(for: provider))
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 16)
                Text(provider.displayName)
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                if let plan = status.snapshot?.plan {
                    Text(plan)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(.quaternary))
                }
            }

            if let snapshot = status.current(at: now) {
                ForEach(snapshot.quotas) { quota in
                    QuotaRow(quota: quota, now: now, showRemaining: showRemaining)
                }
                if let resetNote {
                    Label(resetNote, systemImage: "arrow.counterclockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                if !snapshot.isLive || status.isStale(at: now) {
                    note(L10n.t("Stand: ", "As of ") + L10n.age(snapshot.fetchedAt, now: now)
                         + (snapshot.isLive ? "" : L10n.t(" (aus den CLI-Daten)", " (from CLI data)")))
                }
            } else if status.snapshot != nil {
                note(L10n.t("Keine aktuellen Zahlen – der letzte Stand ist zu alt.",
                            "No current numbers – the last known ones are too old."))
            } else if status.issue == nil {
                note(L10n.t("Wird geladen …", "Loading…"))
            }

            if let issue = status.issue {
                note(L10n.describe(issue, provider: provider, retryAt: retryAt))
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct QuotaRow: View {
    var quota: Quota
    var now: Date
    var showRemaining: Bool

    private var severity: Severity { Severity(usedPercent: quota.usedPercent) }

    private var tint: Color {
        switch severity {
        // Fixed blue rather than the system accent: a pink or red accent would look like a warning.
        case .normal: return .blue
        case .warning: return .orange
        case .critical: return .red
        }
    }

    var body: some View {
        let used = L10n.percent(quota.usedPercent) + L10n.t(" verbraucht", " used")
        let left = L10n.percent(quota.remainingPercent) + L10n.t(" übrig", " left")

        if !quota.isKnown {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.label(for: quota))
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(L10n.t("seit dem Reset unbekannt", "unknown since its reset"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.label(for: quota))
                        .font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(showRemaining ? left : used)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                        .foregroundStyle(severity == .normal ? Color.primary : tint)
                }
                LevelBar(fraction: (showRemaining ? quota.remainingPercent : quota.usedPercent) / 100,
                         marker: quota.elapsedFraction(at: now).map { showRemaining ? 1 - $0 : $0 },
                         tint: tint)
                HStack {
                    Text(L10n.reset(quota, now: now) ?? " ")
                    Spacer()
                    Text(showRemaining ? used : left)
                }
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
    }
}

/// A level bar with an optional tick showing how far through the time window we are —
/// fill left of the tick means usage is slower than time is passing.
private struct LevelBar: View {
    var fraction: Double
    var marker: Double?
    var tint: Color

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(tint)
                    .frame(width: fraction > 0 ? max(width * fraction, 5) : 0)
                if let marker {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(.primary.opacity(0.55))
                        .frame(width: 2, height: 10)
                        .offset(x: min(max(width * marker - 1, 0), width - 2))
                }
            }
            .frame(height: 6)
            .frame(maxHeight: .infinity)
        }
        .frame(height: 10)
    }
}
