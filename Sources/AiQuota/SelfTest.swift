import AppKit
import SwiftUI
import AiQuotaCore

/// `AiQuota --selftest <folder>` builds the real menu bar item and menu with fixed numbers,
/// checks them and writes what they look like to PNG files — without touching the network.
@MainActor
enum SelfTest {
    static func run(into folder: URL) -> Bool {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var failures: [String] = []
        func check(_ condition: Bool, _ what: String) {
            print(condition ? "  ok    \(what)" : "  FAIL  \(what)")
            if !condition { failures.append(what) }
        }

        // Resets: the real controller and menu, but a stand-in for the network. Nothing here can
        // reach a provider — the gate that allows real sending stays shut in this mode.
        let transport = StubResetTransport()
        let lists = StubCounter()
        let store = UsageStore()
        let resets = ResetController(store: store, redeemer: CodexResetRedeemer(
            transport: transport,
            auth: { CodexProvider.Auth(accessToken: "selftest") },
            listCredits: { _ in lists.bump(); return [ResetCredit(id: "RateLimitResetCredit_selftest")] }))
        var prompts: [ResetController.Prompt] = [], reports: [String] = [], refreshes = 0
        var answer = false
        resets.confirm = { prompts.append($0); return answer }
        resets.report = { title, _ in reports.append(title) }
        resets.afterwards = { refreshes += 1 }
        // Claude's resets: the real launcher, but the script is only written, never opened.
        let launcher = ClaudeResetLauncher(folder: folder.appendingPathComponent("claude-launcher", isDirectory: true))
        var opened: [URL] = []
        launcher.open = { (url: URL) in opened.append(url); return true }
        let controller = StatusController(store: store, resets: resets, claudeResets: launcher)

        // Before any data: placeholder gauge.
        let placeholder = controller.statusItem.button?.image
        check(placeholder != nil && placeholder!.size.width < 30, "placeholder icon before first fetch")

        // Typical numbers: plain template icon, 3 Claude bars + 1 Codex bar.
        store.load(Dictionary(uniqueKeysWithValues: Preview.typical))
        let typical = controller.statusItem.button?.image
        check(typical?.isTemplate == true, "normal levels use a template image (macOS tints it)")
        check((typical?.size.width ?? 0) > 50, "icon has both provider groups (width \(typical?.size.width ?? 0))")
        check(typical?.size.height == StatusIcon.height, "icon height fits the menu bar")
        check(controller.statusItem.button?.toolTip?.contains("Fable") == true, "tooltip names the Fable limit")
        write(typical, to: folder.appendingPathComponent("selftest-item-normal.png"))

        // High usage: coloured icon.
        store.load(Dictionary(uniqueKeysWithValues: Preview.busy))
        let busy = controller.statusItem.button?.image
        check(busy?.isTemplate == false, "warning levels switch to a coloured image")
        write(busy, to: folder.appendingPathComponent("selftest-item-busy.png"))

        // Idle: with the event loop running and no new data, the button must be left alone.
        // (Replacing the image re-triggers the appearance observer; unguarded that loops forever.)
        // The menu bar's appearance settles once, and the layout may fall back to the narrow one.
        RunLoop.main.run(until: Date().addingTimeInterval(2.5))
        let before = controller.imageAssignments
        let cpuBefore = clock()
        RunLoop.main.run(until: Date().addingTimeInterval(2))
        let cpuSeconds = Double(clock() - cpuBefore) / Double(CLOCKS_PER_SEC)
        check(controller.imageAssignments == before,
              "icon is not redrawn while idle (\(controller.imageAssignments - before) redraws in 2 s)")
        check(cpuSeconds < 0.3, "idle CPU stays low (\(String(format: "%.2f", cpuSeconds)) s CPU in 2 s)")

        // Menu structure.
        let items = controller.menu.items
        print("  menu:")
        for item in items where !item.isHidden {
            if item.isSeparatorItem { print("    ────") }
            else if let view = item.view { print("    [panel \(Int(view.frame.width))×\(Int(view.frame.height))]") }
            else { print("    \(item.title)\(item.keyEquivalent.isEmpty ? "" : "  ⌘\(item.keyEquivalent.uppercased())")") }
        }
        let panel = controller.panelItem.view
        check(panel != nil && panel!.frame.width == QuotaPanel.width && panel!.frame.height > 150,
              "dropdown panel is laid out (\(Int(panel?.frame.width ?? 0))×\(Int(panel?.frame.height ?? 0)))")
        check(items.contains { $0.keyEquivalent == "r" && $0.action != nil }, "has Refresh (⌘R)")
        check(items.contains { $0.keyEquivalent == "q" && $0.action != nil }, "has Quit (⌘Q)")
        check(items.filter { $0.action != nil }.allSatisfy { $0.target === controller }, "menu items are wired up")

        // Claude resets hand over to Claude Code.
        check(controller.menu.items.contains { $0.title.contains("Claude-Resets") || $0.title.contains("Claude Resets") },
              "has the entry that opens Claude's resets in Claude Code")
        check(launcher.launch() && opened == [launcher.scriptURL], "it opens exactly its own start script")
        let script = (try? String(contentsOf: launcher.scriptURL, encoding: .utf8)) ?? ""
        check(script.contains("exec claude \"/limit-reset\"") && FileManager.default.isExecutableFile(atPath: launcher.scriptURL.path),
              "the script is executable and starts claude with /limit-reset")
        check(!ResetLog.file.path.isEmpty && transport.requests.isEmpty, "opening Claude's resets sends nothing from this app")

        // Limit resets. The "busy" numbers above hold none, the "typical" ones hold one.
        func resetItem() -> NSMenuItem? { controller.menu.items.first { $0.title.contains("Reset") && $0.action != nil } }
        check(!ResetGate.isArmed, "real sending is switched off in the self-test")
        check(resetItem() == nil || resetItem()!.isHidden, "no reset item while Codex holds no reset")
        check(await_(resets.useCodexReset) == nil && prompts.isEmpty, "without a reset nothing is asked or sent")

        store.load(Dictionary(uniqueKeysWithValues: Preview.typical))
        store.load(credits: [ResetCredit(id: "RateLimitResetCredit_selftest", expiresAt: Date().addingTimeInterval(11.2 * 3600))])
        check(resetItem()?.isHidden == false && resetItem()?.title.contains("1") == true,
              "reset item appears with the count (\(resetItem()?.title ?? "-"))")

        // Codex holds a reset but says it doesn't apply right now: still clickable, and the
        // question says so.
        store.load(Dictionary(uniqueKeysWithValues: Preview.resetNotApplicable))
        check(resetItem()?.isHidden == false && resetItem()?.isEnabled == true,
              "a reset Codex calls not applicable is still offered (\(resetItem()?.title ?? "-"))")
        let warned = resets.prompt().text
        check(warned.contains("nicht anwendbar") || warned.contains("doesn’t apply"),
              "and the question warns that Codex says it doesn't apply right now")
        store.load(Dictionary(uniqueKeysWithValues: Preview.typical))
        check(!resets.prompt().text.contains("nicht anwendbar") && !resets.prompt().text.contains("doesn’t apply"),
              "no such warning when Codex accepts the reset")

        answer = false
        check(await_(resets.useCodexReset) == nil && prompts.count == 1, "clicking asks first")
        check(transport.requests.isEmpty && lists.value == 0 && reports.isEmpty,
              "cancel sends nothing (\(transport.requests.count) requests)")
        let text = prompts.last?.text ?? ""
        check(text.contains("7") && (text.contains("rückgängig") || text.contains("undone")),
              "the question names current usage and that it can't be undone")
        print("  prompt: \(prompts.last?.title ?? "") / \(text.replacingOccurrences(of: "\n", with: " "))")

        // The real dialog, built but not shown.
        if let prompt = prompts.last {
            let buttons = ResetController.makeAlert(prompt).buttons
            check(buttons.count == 2 && buttons[0].title == prompt.cancel && buttons[0].keyEquivalent == "\r",
                  "the dialog's default button (Return) is Cancel (keys: \(buttons.map { $0.keyEquivalent.debugDescription }))")
            check(buttons.count == 2 && buttons[1].title == prompt.confirm && buttons[1].keyEquivalent.isEmpty
                  && buttons[1].hasDestructiveAction, "the button that spends the reset has no key")
        }
        resets.confirm = { prompts.append($0); return resets.isBusy && answer }
        check(await_(resets.useCodexReset) == nil && !resets.isBusy,
              "the controller is busy while the question is open and free afterwards")

        answer = true
        let outcome = await_(resets.useCodexReset)
        let sent = transport.requests
        check(outcome == .done && sent.count == 1, "a yes sends exactly one request (\(sent.count) sent)")
        check(sent.first?.httpMethod == "POST"
              && sent.first?.url?.absoluteString == "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits/consume",
              "the request is the consume call")
        check(String(data: sent.first?.httpBody ?? Data(), encoding: .utf8)?.contains("RateLimitResetCredit_selftest") == true,
              "it names the reset from a freshly read list (\(lists.value) list read)")
        check(reports == [L10n.describe(.done).title] && refreshes == 1, "the result is reported and the numbers refreshed once")

        // The panel as it sits in the menu, rendered through an offscreen window.
        if let panel {
            let window = NSWindow(contentRect: panel.frame, styleMask: .borderless, backing: .buffered, defer: false)
            // The capture has no backdrop of its own (white), so render with dark-on-light text.
            window.appearance = NSAppearance(named: .aqua)
            controller.panelItem.view = nil
            window.contentView = panel
            panel.layoutSubtreeIfNeeded()
            if let rep = panel.bitmapImageRepForCachingDisplay(in: panel.bounds) {
                panel.cacheDisplay(in: panel.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?
                    .write(to: folder.appendingPathComponent("selftest-panel.png"))
            }
        }

        print(failures.isEmpty ? "self-test passed" : "self-test FAILED: \(failures.count) problem(s)")
        return failures.isEmpty
    }

    /// Runs a main-actor async step to its end from this synchronous test.
    private static func await_<T>(_ step: @escaping @MainActor () async -> T) -> T {
        var result: [T] = []
        Task { @MainActor in result.append(await step()) }
        while result.isEmpty { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        return result[0]
    }

    private static func write(_ image: NSImage?, to url: URL) {
        guard let image else { return }
        let scale: CGFloat = 4
        let size = NSSize(width: image.size.width + 16, height: 24)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                         pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return }
        rep.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor(white: 0.92, alpha: 1).setFill()
        NSRect(origin: .zero, size: size).fill()
        image.draw(in: NSRect(x: 8, y: (size.height - image.size.height) / 2,
                              width: image.size.width, height: image.size.height))
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}

/// Stands in for the network in `--selftest`: records the request and answers "reset".
final class StubResetTransport: ResetTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        lock.withLock { recorded.append(request) }
        return (200, Data(#"{"code":"reset"}"#.utf8))
    }
}

final class StubCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func bump() { lock.withLock { count += 1 } }
    var value: Int { lock.withLock { count } }
}
