import AppKit

public struct IconBar: Equatable {
    /// How much of the bar is filled, 0...1.
    public var fraction: Double
    public var severity: Severity
    /// Optional number drawn after the bar.
    public var text: String?
    /// Optional name drawn upright beside the bar ("5h", "Wo.", "Fab").
    public var label: String?
    /// One-letter form of it for the narrow layout with the names under the bars ("S", "W", "F").
    public var shortLabel: String?
    /// Level not known (drawn as an empty outline). Keeps the bar's position, so the
    /// order session – week – model stays readable.
    public var unknown: Bool

    public init(fraction: Double, severity: Severity, text: String? = nil, label: String? = nil,
                shortLabel: String? = nil, unknown: Bool = false) {
        self.fraction = min(max(fraction, 0), 1)
        self.severity = severity
        self.text = text
        self.label = label
        self.shortLabel = shortLabel
        self.unknown = unknown
    }
}

public struct IconGroup: Equatable {
    public var provider: Provider
    public var bars: [IconBar]
    /// Drawn faded: the numbers are old or couldn't be refreshed.
    public var dimmed: Bool

    public init(provider: Provider, bars: [IconBar], dimmed: Bool = false) {
        self.provider = provider
        self.bars = bars
        self.dimmed = dimmed
    }
}

/// Draws the menu bar item: per provider a small glyph followed by one level bar per limit
/// (session, week, model), like a row of tiny fuel gauges, each with its initial.
public enum StatusIcon {
    /// Where a bar's initial goes.
    public enum LabelPlacement: Sendable {
        /// Left of its bar, turned upright (reads bottom to top): up to three characters
        /// in the width of one.
        case beside
        /// One letter under its bar, like a chart axis: narrow. Width is precious on a MacBook, where the
        /// item has to fit between the notch and the items already in the menu bar — macOS
        /// hides one that doesn't, together with its menu.
        case below
    }

    public static let height: CGFloat = 20
    static let barWidth: CGFloat = 5
    static let barGap: CGFloat = 2.5
    static let glyphGap: CGFloat = 3
    static let groupGap: CGFloat = 9
    static let textGap: CGFloat = 2
    static let labelGap: CGFloat = 1.5
    /// Between two bars that carry a number or a label beside them, so each stays with its own bar.
    static let annotatedBarGap: CGFloat = 4.5
    static var textFont: NSFont { .monospacedDigitSystemFont(ofSize: 10, weight: .medium) }

    static func labelFont(_ placement: LabelPlacement) -> NSFont {
        switch placement {
        case .beside: return .systemFont(ofSize: 8.5, weight: .semibold)
        case .below: return .systemFont(ofSize: 7, weight: .bold)
        }
    }

    /// Room an upright label takes beside its bar: the height of its tallest letters.
    static var uprightLabelWidth: CGFloat { ceil(labelFont(.beside).capHeight * 1.08) }

    /// The name to draw for a bar in this layout.
    static func shownLabel(_ bar: IconBar, _ placement: LabelPlacement) -> String? {
        placement == .below ? (bar.shortLabel ?? bar.label) : bar.label
    }

    /// Vertical layout. With labels underneath: letters at the bottom, a shorter bar above them.
    private struct Rows {
        var barY: CGFloat
        var barHeight: CGFloat
        var labelY: CGFloat
        var centerY: CGFloat { barY + barHeight / 2 }

        init(labelsBelow: Bool) {
            if labelsBelow {
                (barY, barHeight, labelY) = (7.5, 12, -1.5)
            } else {
                (barY, barHeight, labelY) = (3, 14, 0)
            }
        }
    }

    public static func symbolName(for provider: Provider) -> String {
        switch provider {
        case .claude: return "asterisk"
        case .codex: return "apple.terminal"
        }
    }

    // MARK: What to draw

    /// Turns provider data into bars. Providers without a login are left out.
    public static func groups(for statuses: [(Provider, ProviderStatus)], now: Date,
                              showRemaining: Bool, showPercent: Bool, showLabels: Bool = true) -> [IconGroup] {
        statuses.compactMap { provider, status in
            guard let snapshot = status.current(at: now) else {
                // Not logged in (or nothing fetched yet): leave the provider out.
                // Logged in but no usable numbers: show it with a dash.
                let hidden = status.snapshot == nil && (status.issue == .notLoggedIn || status.issue == nil)
                return hidden ? nil : IconGroup(provider: provider, bars: [], dimmed: true)
            }
            let bars = snapshot.quotas.map { quota -> IconBar in
                let label = showLabels ? L10n.barLabel(for: quota) : nil
                let short = showLabels ? L10n.shortLabel(for: quota) : nil
                guard quota.isKnown else {
                    return IconBar(fraction: 0, severity: .normal, text: showPercent ? "?" : nil,
                                   label: label, shortLabel: short, unknown: true)
                }
                let shown = showRemaining ? quota.remainingPercent : quota.usedPercent
                return IconBar(fraction: shown / 100,
                               severity: Severity(usedPercent: quota.usedPercent),
                               text: showPercent ? String(Int(saturating: shown)) : nil,
                               label: label, shortLabel: short)
            }
            return IconGroup(provider: provider, bars: bars, dimmed: status.isStale(at: now))
        }
    }

    /// Colour is only needed once something reaches the warning level;
    /// otherwise the icon can be a plain template image that macOS tints itself.
    public static func needsColor(_ groups: [IconGroup]) -> Bool {
        groups.contains { $0.bars.contains { $0.severity > .normal } }
    }

    // MARK: Drawing

    /// - Parameter foreground: explicit drawing colour. Pass nil for a template image.
    public static func image(groups: [IconGroup], foreground: NSColor?,
                             labels placement: LabelPlacement = .beside) -> NSImage {
        let color = foreground ?? .black
        guard !groups.isEmpty else { return placeholder(color: color, template: foreground == nil) }

        let labeled = groups.contains { $0.bars.contains { $0.label != nil } }
        let rows = Rows(labelsBelow: labeled && placement == .below)
        let labelFont = labelFont(placement)
        let glyphs = groups.map { glyph(for: $0.provider, color: color) }
        var width: CGFloat = 0
        for (index, group) in groups.enumerated() {
            if index > 0 { width += groupGap }
            width += glyphs[index].size.width + glyphGap + barsWidth(group, placement)
        }
        let size = NSSize(width: ceil(width) + 2, height: height)

        let image = NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 1
            for (index, group) in groups.enumerated() {
                if index > 0 { x += groupGap }
                let alpha: CGFloat = group.dimmed ? 0.45 : 1
                let ink = color.withAlphaComponent(alpha)
                let glyph = glyphs[index]
                glyph.draw(in: NSRect(x: x, y: (rows.centerY - glyph.size.height / 2).rounded(),
                                      width: glyph.size.width, height: glyph.size.height),
                           from: .zero, operation: .sourceOver, fraction: alpha)
                x += glyph.size.width + glyphGap

                if group.bars.isEmpty {
                    x += drawText("–", at: x, centerY: rows.centerY, font: textFont, color: ink)
                    continue
                }
                x = layOut(group.bars, from: x, placement) { bar, labelX, barX, textX in
                    if let label = shownLabel(bar, placement) {
                        switch placement {
                        case .beside:
                            drawUpright(label, left: labelX, centerY: rows.centerY, font: labelFont, color: ink)
                        case .below:
                            (label as NSString).draw(at: NSPoint(x: labelX, y: rows.labelY),
                                                     withAttributes: [.font: labelFont, .foregroundColor: ink])
                        }
                    }
                    draw(bar, in: NSRect(x: barX, y: rows.barY, width: barWidth, height: rows.barHeight),
                         color: color, alpha: alpha, tinted: foreground != nil)
                    if let text = bar.text {
                        drawText(text, at: textX, centerY: rows.centerY, font: textFont, color: ink)
                    }
                }
            }
            return true
        }
        image.isTemplate = foreground == nil
        return image
    }

    private static func barsWidth(_ group: IconGroup, _ placement: LabelPlacement) -> CGFloat {
        guard !group.bars.isEmpty else { return textWidth("–", font: textFont) }
        return layOut(group.bars, from: 0, placement)
    }

    /// Places each bar with its label (left of it, or centred under it) and an optional number
    /// after it, and returns where the row ends. Used both to measure the row and to draw it,
    /// so the two can't drift apart.
    @discardableResult
    private static func layOut(_ bars: [IconBar], from start: CGFloat, _ placement: LabelPlacement,
                               place: ((_ bar: IconBar, _ labelX: CGFloat, _ barX: CGFloat, _ textX: CGFloat) -> Void)? = nil) -> CGFloat {
        let font = labelFont(placement)
        let beside = placement == .beside && bars.contains { $0.label != nil }
        let annotated = beside || bars.contains { $0.text != nil }
        var x = start
        for (index, bar) in bars.enumerated() {
            if index > 0 { x += annotated ? annotatedBarGap : barGap }
            let label = shownLabel(bar, placement)
            let labelWidth = label.map { textWidth($0, font: font) } ?? 0
            let labelX: CGFloat, barX: CGFloat
            if beside {
                labelX = x
                barX = x + (label != nil ? uprightLabelWidth + labelGap : 0)
                x = barX + barWidth
            } else {
                let column = max(barWidth, labelWidth)
                labelX = x + (column - labelWidth) / 2
                barX = x + ((column - barWidth) / 2).rounded()
                x += column
            }
            let textX = x + textGap
            if let text = bar.text { x = textX + textWidth(text, font: textFont) }
            place?(bar, labelX, barX, textX)
        }
        return x
    }

    private static func draw(_ bar: IconBar, in rect: NSRect, color: NSColor, alpha: CGFloat, tinted: Bool) {
        if bar.unknown {
            let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 1.5, yRadius: 1.5)
            outline.lineWidth = 1
            color.withAlphaComponent(0.5 * alpha).setStroke()
            outline.stroke()
            return
        }
        let track = NSBezierPath(roundedRect: rect, xRadius: 1.5, yRadius: 1.5)
        color.withAlphaComponent(0.28 * alpha).setFill()
        track.fill()

        guard bar.fraction > 0 else { return }
        let fillColor: NSColor
        switch (tinted, bar.severity) {
        case (true, .warning): fillColor = .systemOrange
        case (true, .critical): fillColor = .systemRed
        default: fillColor = color
        }
        NSGraphicsContext.saveGraphicsState()
        track.addClip()
        fillColor.withAlphaComponent(alpha).setFill()
        // Even 1 % should be visible as a sliver.
        let fillHeight = max(rect.height * bar.fraction, 1.5)
        NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: fillHeight).fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func textWidth(_ text: String, font: NSFont) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    @discardableResult
    private static func drawText(_ text: String, at x: CGFloat, centerY: CGFloat, font: NSFont,
                                 color: NSColor) -> CGFloat {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: x, y: (centerY - size.height / 2).rounded() + 0.5),
                                withAttributes: attributes)
        return ceil(size.width)
    }

    /// Draws text turned a quarter left (reading bottom to top) in the column that starts at
    /// `left`, centred on `centerY`. Text too long for the icon's height is drawn smaller.
    private static func drawUpright(_ text: String, left: CGFloat, centerY: CGFloat, font: NSFont, color: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var font = font
        var length = (text as NSString).size(withAttributes: [.font: font]).width
        if length > height {
            font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * height / length) ?? font
            length = (text as NSString).size(withAttributes: [.font: font]).width
        }
        context.saveGState()
        // The baseline runs up the column's right edge, next to the bar.
        context.translateBy(x: left + uprightLabelWidth, y: centerY)
        context.rotate(by: .pi / 2)
        (text as NSString).draw(at: NSPoint(x: -length / 2, y: font.descender),
                                withAttributes: [.font: font, .foregroundColor: color])
        context.restoreGState()
    }

    /// How tall an upright label comes out — for tests: it has to fit the icon's height.
    static func uprightLabelLength(_ text: String) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: labelFont(.beside)]).width
    }

    private static func glyph(for provider: Provider, color: NSColor) -> NSImage {
        symbol(symbolName(for: provider), pointSize: 12, color: color)
    }

    private static func symbol(_ name: String, pointSize: CGFloat, color: NSColor) -> NSImage {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) ?? NSImage(size: NSSize(width: 12, height: 12))
    }

    /// Shown before the first numbers arrive, or when neither CLI is logged in.
    private static func placeholder(color: NSColor, template: Bool) -> NSImage {
        let glyph = symbol("gauge.with.dots.needle.33percent", pointSize: 13, color: color)
        let image = NSImage(size: NSSize(width: glyph.size.width + 2, height: height), flipped: false) { _ in
            glyph.draw(in: NSRect(x: 1, y: ((height - glyph.size.height) / 2).rounded(),
                                  width: glyph.size.width, height: glyph.size.height),
                       from: .zero, operation: .sourceOver, fraction: 0.6)
            return true
        }
        image.isTemplate = template
        return image
    }
}
