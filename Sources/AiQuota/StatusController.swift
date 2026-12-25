import AppKit
import SwiftUI
import AiQuotaCore

/// Owns the menu bar item and its dropdown.
@MainActor
final class StatusController: NSObject, NSMenuDelegate {
    private enum Key {
        static let showRemaining = "showRemaining"
    }

    private let store: UsageStore
    private let resets: ResetController?
    private let claudeResets: ClaudeResetLauncher
    private var resetItem: NSMenuItem?
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    let panelItem = NSMenuItem()
    private let updatedItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private var hosting: NSHostingView<QuotaPanel>?
    private var remainingItem: NSMenuItem?
    private var loginItem: NSMenuItem?
    private var appearanceObservation: NSKeyValueObservation?
    private let defaults = UserDefaults.standard

    // What the button currently shows, so it is only touched when something changed.
    private var shownGroups: [IconGroup]?
    private var shownDark: Bool?
    private var shownPlacement: StatusIcon.LabelPlacement?
    private var shownSummary: String?
    /// Labels sit beside the bars unless that makes the item too wide for this menu bar.
    private(set) var labelPlacement: StatusIcon.LabelPlacement = .beside
    private var screenObservers: [NSObjectProtocol] = []
    private var lastImageChange = Date.distantPast
    /// How often the button's image was actually replaced (checked by `--selftest`).
    private(set) var imageAssignments = 0

    private var showRemaining: Bool { defaults.bool(forKey: Key.showRemaining) }

    private var orderedStatuses: [(Provider, ProviderStatus)] {
        Provider.allCases.map { ($0, store.status($0)) }
    }

    init(store: UsageStore, resets: ResetController? = nil, claudeResets: ClaudeResetLauncher? = nil) {
        self.store = store
        self.resets = resets
        self.claudeResets = claudeResets ?? ClaudeResetLauncher()
        super.init()
        statusItem.autosaveName = "AiQuota"
        buildMenu()
        statusItem.menu = menu
        store.onChange = { [weak self] in self?.update() }
        // The menu bar can be light or dark independently of the system theme (it follows the wallpaper).
        appearanceObservation = statusItem.button?.observe(\.effectiveAppearance) { [weak self] _, _ in
            Task { @MainActor in self?.updateIcon() }
        }
        // Another display (or another arrangement) has different room: try the wide layout again.
        for name in [NSApplication.didChangeScreenParametersNotification, NSWindow.didChangeScreenNotification] {
            screenObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let window = note.object as? NSWindow
                Task { @MainActor in
                    guard let self, window == nil || window === self.statusItem.button?.window else { return }
                    self.labelPlacement = .beside
                    self.updateIcon()
                }
            })
        }
        update()
    }

    // MARK: Fitting next to the notch

    /// macOS hides a status item that doesn't fit into the strip right of a MacBook's notch,
    /// and with it the only way to reach this app. If that happens to the wide layout,
    /// fall back to the narrow one (labels under the bars).
    private func checkFit() {
        // Right after a change the menu bar hasn't placed the item yet; its frame means nothing then.
        guard labelPlacement == .beside, Date().timeIntervalSince(lastImageChange) >= 0.9,
              let window = statusItem.button?.window,
              let strip = window.screen?.auxiliaryTopRightArea,
              window.frame.minX < strip.minX else { return }
        labelPlacement = .below
        Diagnostics.log("item is too wide for the space beside the notch: labels moved under the bars")
        updateIcon()
    }

    // MARK: Menu

    private func buildMenu() {
        menu.delegate = self
        menu.autoenablesItems = false

        let hosting = NSHostingView(rootView: makePanel())
        self.hosting = hosting
        panelItem.view = hosting
        menu.addItem(panelItem)
        menu.addItem(.separator())

        updatedItem.isEnabled = false
        menu.addItem(updatedItem)
        menu.addItem(item(L10n.t("Jetzt aktualisieren", "Refresh Now"), #selector(refreshNow), key: "r"))
        if resets != nil {
            // Shown only while Codex reports a reset to use.
            let reset = item("", #selector(useCodexReset))
            reset.isHidden = true
            resetItem = reset
            menu.addItem(reset)
        }
        // Claude's resets can't be read here; Claude Code shows them and asks before using one.
        menu.addItem(item(L10n.t("Claude-Resets in Claude Code öffnen …", "Open Claude Resets in Claude Code…"),
                          #selector(openClaudeResets)))
        menu.addItem(.separator())

        let remaining = item(L10n.t("Übrig statt verbraucht anzeigen", "Show Remaining Instead of Used"),
                             #selector(toggleRemaining))
        remainingItem = remaining
        menu.addItem(remaining)

        // Login items only work for a real .app bundle, not for a bare binary.
        if Bundle.main.bundleURL.pathExtension == "app" {
            let login = item(L10n.t("Bei Anmeldung starten", "Launch at Login"), #selector(toggleLogin))
            loginItem = login
            menu.addItem(login)
        }
        menu.addItem(.separator())
        menu.addItem(item(L10n.t("AiQuota beenden", "Quit AiQuota"), #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    func menuWillOpen(_ menu: NSMenu) {
        update()
        // Catch up if the regular refresh is overdue (e.g. after sleep). Not more eagerly:
        // the usage endpoints refuse requests that come in quick succession.
        store.refreshIfOlder(than: RefreshPolicy.interval)
    }

    // MARK: Updating

    private func makePanel() -> QuotaPanel {
        let now = Date()
        var resetNotes: [Provider: String] = [:]
        if let count = store.codexResetCount, count > 0 {
            resetNotes[.codex] = L10n.resets(count: count, nextExpiry: store.codexNextResetExpiry, now: now)
        }
        return QuotaPanel(statuses: orderedStatuses, now: now, showRemaining: showRemaining,
                          retryAt: store.nextAttempt, resetNotes: resetNotes)
    }

    private func update() {
        updateIcon()
        // Also catches a menu bar that got more crowded since the last look.
        checkFit()

        if let hosting {
            hosting.rootView = makePanel()
            hosting.frame = NSRect(origin: .zero, size: hosting.fittingSize)
        }

        let interval = L10n.t("alle 2 Min", "every 2 min")
        if store.isRefreshing {
            updatedItem.title = L10n.t("Aktualisiere …", "Refreshing…")
        } else if let lastRefresh = store.lastRefresh {
            let time = lastRefresh.formatted(date: .omitted, time: .shortened)
            updatedItem.title = L10n.t("Aktualisiert um \(time) · \(interval)", "Updated \(time) · \(interval)")
        } else {
            updatedItem.title = interval
        }
        remainingItem?.state = showRemaining ? .on : .off
        loginItem?.state = LoginItem.isEnabled ? .on : .off
        if let resets, let resetItem {
            resetItem.isHidden = resets.available == 0
            resetItem.isEnabled = !resets.isBusy
            resetItem.title = resets.menuTitle
        }
    }

    private func updateIcon() {
        guard let button = statusItem.button else { return }
        let now = Date()
        // No numbers in the menu bar: they would make the item far too wide for a MacBook.
        let groups = StatusIcon.groups(for: orderedStatuses, now: now,
                                       showRemaining: showRemaining, showPercent: false)
        // Only a coloured icon depends on the menu bar's appearance; a template image is tinted by macOS.
        let dark: Bool? = StatusIcon.needsColor(groups)
            ? button.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            : nil

        // Assign only on change. Replacing the image makes AppKit announce the button's
        // appearance again, which calls straight back into this method — unguarded, that
        // is an endless loop that keeps one CPU core busy.
        if groups != shownGroups || dark != shownDark || labelPlacement != shownPlacement {
            shownGroups = groups
            shownDark = dark
            shownPlacement = labelPlacement
            lastImageChange = Date()
            imageAssignments += 1
            button.image = StatusIcon.image(groups: groups, foreground: dark.map { $0 ? .white : .black },
                                            labels: labelPlacement)
            // The menu bar needs a moment to place the item at its new width.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.checkFit() }
        }

        let summary = summaryText(now: now)
        if summary != shownSummary {
            shownSummary = summary
            button.toolTip = summary
            button.setAccessibilityLabel("AiQuota. " + summary.replacingOccurrences(of: "\n", with: ". "))
        }
    }

    private func summaryText(now: Date) -> String {
        let lines = orderedStatuses.compactMap { provider, status -> String? in
            guard let snapshot = status.current(at: now) else { return nil }
            let parts = snapshot.quotas.map { quota -> String in
                guard quota.isKnown else { return "\(L10n.label(for: quota)) ?" }
                return "\(L10n.label(for: quota)) \(L10n.percent(showRemaining ? quota.remainingPercent : quota.usedPercent))"
            }
            return "\(provider.displayName): " + parts.joined(separator: ", ")
        }
        guard !lines.isEmpty else { return "AiQuota" }
        let heading = showRemaining ? L10n.t("Übrig", "Remaining") : L10n.t("Verbraucht", "Used")
        return ([heading] + lines).joined(separator: "\n")
    }

    // MARK: Actions

    @objc private func refreshNow() { store.refresh(manual: true) }

    @objc private func openClaudeResets() {
        guard !claudeResets.launch() else { return }
        let alert = NSAlert()
        alert.messageText = L10n.t("Claude Code ließ sich nicht öffnen", "Couldn’t open Claude Code")
        alert.informativeText = L10n.t("Starte Claude Code selbst und gib dort /limit-reset ein.",
                                       "Start Claude Code yourself and enter /limit-reset there.")
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    @objc private func useCodexReset() {
        guard let resets else { return }
        Task {
            await resets.useCodexReset()
            self.update()
        }
    }

    @objc private func toggleRemaining() {
        defaults.set(!showRemaining, forKey: Key.showRemaining)
        update()
    }

    @objc private func toggleLogin() {
        do {
            try LoginItem.set(!LoginItem.isEnabled)
        } catch {
            let alert = NSAlert()
            alert.messageText = L10n.t("Anmeldeobjekt konnte nicht geändert werden",
                                       "Couldn’t change the login item")
            alert.informativeText = error.localizedDescription
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
        update()
    }

    @objc private func quit() { NSApp.terminate(nil) }
}
