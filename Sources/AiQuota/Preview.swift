import AppKit
import SwiftUI
import AiQuotaCore

/// `AiQuota --render <folder>` draws the menu bar icon and the dropdown with sample numbers
/// into PNG files, so the look can be checked without launching the app.
@MainActor
enum Preview {
    static func render(into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let sheet = iconSheet() {
            try sheet.write(to: folder.appendingPathComponent("icons.png"))
        }
        for dark in [false, true] {
            if let panel = panel(dark: dark) {
                try panel.write(to: folder.appendingPathComponent(dark ? "panel-dark.png" : "panel-light.png"))
            }
        }
    }

    private static let now = Date()

    private static func status(_ values: [(QuotaKind, String?, Double, TimeInterval)], plan: String,
                               age: TimeInterval = 0, live: Bool = true,
                               issue: ProviderIssue? = nil, resets: Int? = nil, usableResets: Int? = nil) -> ProviderStatus {
        let quotas = values.map { kind, model, used, resetIn in
            Quota(kind: kind, modelName: model, usedPercent: used, resetsAt: now.addingTimeInterval(resetIn),
                  windowSeconds: kind == .session ? 5 * 3600 : 7 * 86400)
        }
        return ProviderStatus(snapshot: ProviderSnapshot(quotas: quotas, plan: plan,
                                                         fetchedAt: now.addingTimeInterval(-age), isLive: live,
                                                         resetCount: resets, usableResetCount: usableResets),
                              issue: issue)
    }

    static var typical: [(Provider, ProviderStatus)] {
        [(.claude, status([(.session, nil, 22, 3.5 * 3600), (.weekly, nil, 5, 5.9 * 86400),
                           (.model, "Fable", 8, 5.9 * 86400)], plan: "Max 5x")),
         (.codex, status([(.weekly, nil, 7, 6.9 * 86400)], plan: "Pro 100", resets: 1))]
    }

    /// Like `typical`, but Codex says its reset doesn't apply right now.
    static var resetNotApplicable: [(Provider, ProviderStatus)] {
        [typical[0], (.codex, status([(.weekly, nil, 7, 6.9 * 86400)], plan: "Pro 100", resets: 1, usableResets: 0))]
    }

    static var busy: [(Provider, ProviderStatus)] {
        [(.claude, status([(.session, nil, 82, 1.2 * 3600), (.weekly, nil, 95, 1.5 * 86400),
                           (.model, "Fable", 46, 1.5 * 86400)], plan: "Max 5x")),
         (.codex, status([(.session, nil, 61, 2 * 3600), (.weekly, nil, 33, 3 * 86400)], plan: "Pro 100"))]
    }

    private static var troubled: [(Provider, ProviderStatus)] {
        [(.claude, status([(.session, nil, 40, -3600), (.weekly, nil, 55, 3 * 86400),
                           (.model, "Fable", 30, 3 * 86400)], plan: "Max 5x",
                          age: 3 * 3600, live: false, issue: .tokenExpired)),
         (.codex, ProviderStatus(snapshot: nil, issue: .network("offline")))]
    }

    // MARK: Icon

    private static func iconSheet() -> Data? {
        // Last column: labels under the bars, the narrow fallback next to a MacBook notch.
        let scenarios: [(statuses: [(Provider, ProviderStatus)], remaining: Bool, below: Bool)] = [
            (typical, false, false), (typical, true, false),
            (busy, false, false), (troubled, false, false), (typical, false, true), ([], false, false),
        ]
        let rowHeight: CGFloat = 28, columnWidth: CGFloat = 150, scale: CGFloat = 4
        let size = NSSize(width: columnWidth * 2, height: rowHeight * CGFloat(scenarios.count))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return nil }
        // Point size must be set before the context is created, or drawing happens at 1x.
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for (column, dark) in [false, true].enumerated() {
            (dark ? NSColor(white: 0.17, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
            NSRect(x: CGFloat(column) * columnWidth, y: 0, width: columnWidth, height: size.height).fill()
            for (row, scenario) in scenarios.enumerated() {
                let groups = StatusIcon.groups(for: scenario.statuses, now: now,
                                               showRemaining: scenario.remaining, showPercent: false)
                let icon = StatusIcon.image(groups: groups, foreground: dark ? .white : .black,
                                            labels: scenario.below ? .below : .beside)
                let y = size.height - CGFloat(row + 1) * rowHeight + (rowHeight - icon.size.height) / 2
                icon.draw(in: NSRect(x: CGFloat(column) * columnWidth + 12, y: y,
                                     width: icon.size.width, height: icon.size.height))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    // MARK: Dropdown

    private static func panel(dark: Bool) -> Data? {
        let content = VStack(spacing: 0) {
            QuotaPanel(statuses: typical, now: now, showRemaining: false,
                       resetNotes: [.codex: L10n.resets(count: 1, nextExpiry: now.addingTimeInterval(11.2 * 3600), now: now)])
            Divider()
            QuotaPanel(statuses: busy, now: now, showRemaining: false)
            Divider()
            QuotaPanel(statuses: troubled, now: now, showRemaining: true)
        }
        .background(Color(nsColor: dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.96, alpha: 1)))
        .environment(\.colorScheme, dark ? .dark : .light)

        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
