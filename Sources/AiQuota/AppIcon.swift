import AppKit

/// `AiQuota --appicon <folder.iconset>` draws the app icon in all sizes `iconutil` expects.
/// Used by scripts/build-app.sh, so the icon needs no binary asset in the repository.
enum AppIcon {
    static func write(iconset folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let name = scale == 1 ? "icon_\(points)x\(points).png" : "icon_\(points)x\(points)@2x.png"
                guard let data = png(pixels: pixels) else { continue }
                try data.write(to: folder.appendingPathComponent(name))
            }
        }
    }

    private static func png(pixels: Int) -> Data? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        draw(side: CGFloat(pixels))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }

    /// A dark rounded tile with three level bars — the same picture as the menu bar item.
    private static func draw(side: CGFloat) {
        let unit = side / 1024
        let tile = NSRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
        let shape = NSBezierPath(roundedRect: tile, xRadius: 185 * unit, yRadius: 185 * unit)
        NSGradient(starting: NSColor(white: 0.24, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))?
            .draw(in: shape, angle: -90)

        let levels: [(fraction: CGFloat, color: NSColor)] = [
            (0.42, NSColor(red: 0.25, green: 0.60, blue: 1.0, alpha: 1)),
            (0.78, NSColor(red: 1.0, green: 0.62, blue: 0.20, alpha: 1)),
            (0.22, NSColor(red: 0.25, green: 0.60, blue: 1.0, alpha: 1)),
        ]
        let barWidth = 130 * unit, barHeight = 480 * unit, gap = 70 * unit
        let total = barWidth * 3 + gap * 2
        var x = tile.midX - total / 2
        let y = tile.midY - barHeight / 2
        for level in levels {
            let rect = NSRect(x: x, y: y, width: barWidth, height: barHeight)
            let track = NSBezierPath(roundedRect: rect, xRadius: 42 * unit, yRadius: 42 * unit)
            NSColor(white: 1, alpha: 0.16).setFill()
            track.fill()
            NSGraphicsContext.saveGraphicsState()
            track.addClip()
            level.color.setFill()
            NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height * level.fraction).fill()
            NSGraphicsContext.restoreGraphicsState()
            x += barWidth + gap
        }
    }
}
