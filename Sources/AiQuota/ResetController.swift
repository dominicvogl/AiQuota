import AppKit
import AiQuotaCore

/// Lets the user spend a Codex limit reset from the menu.
///
/// Spending can't be undone and can't be rehearsed against the real service, so the flow is
/// strict: nothing happens without an explicit yes in a dialog whose default button is
/// "Cancel", and exactly one request goes out per yes.
@MainActor
final class ResetController {
    struct Prompt: Equatable {
        var title: String
        var text: String
        var confirm: String
        var cancel: String
    }

    private let store: UsageStore
    private let redeemer: CodexResetRedeemer
    /// Asks the user. true only for an explicit yes.
    var confirm: @MainActor (Prompt) -> Bool = ResetController.ask
    var report: @MainActor (_ title: String, _ text: String) -> Void = ResetController.tell
    /// Runs after an attempt, whatever came of it: fetch fresh numbers.
    var afterwards: () -> Void = {}
    private(set) var isBusy = false

    init(store: UsageStore, redeemer: CodexResetRedeemer) {
        self.store = store
        self.redeemer = redeemer
    }

    /// Resets the account holds, by Codex's latest count. 0 hides the menu item.
    var available: Int { store.codexResetCount ?? 0 }
    /// Codex reports a second count, "applicable", that was 0 while a reset was held and no limit
    /// was reached. What exactly it means is not documented, so it doesn't lock the menu item —
    /// the question just says so.
    var codexSaysNotApplicable: Bool { available > 0 && store.codexUsableResetCount == 0 }

    var menuTitle: String {
        isBusy ? L10n.t("Codex-Reset wird eingelöst …", "Using Codex reset…")
               : L10n.t("Codex-Reset einlösen … (\(available) verfügbar)", "Use Codex Reset… (\(available) available)")
    }

    func prompt(now: Date = Date()) -> Prompt {
        let held = L10n.resets(count: available, nextExpiry: store.codexNextResetExpiry, now: now)
        // What is about to be thrown away — or, with old numbers, that we don't know.
        var usage = L10n.t("Der aktuelle Verbrauch ist nicht bekannt.\n\n", "Current usage is not known.\n\n")
        let status = store.status(.codex)
        if let snapshot = status.current(at: now), snapshot.isLive, !status.isStale(at: now) {
            let levels = snapshot.quotas.filter(\.isKnown)
                .map { "\(L10n.label(for: $0)) \(L10n.percent($0.usedPercent))" }
            if !levels.isEmpty {
                usage = L10n.t("Aktuell verbraucht: ", "Currently used: ") + levels.joined(separator: ", ") + ".\n\n"
            }
        }
        return Prompt(
            title: L10n.t("Codex-Limits jetzt zurücksetzen?", "Reset your Codex limits now?"),
            text: L10n.t("Das löst einen deiner Codex-Resets ein (\(held)) und setzt deine Codex-Limits sofort zurück.\n\n",
                         "This uses one of your Codex resets (\(held)) and resets your Codex limits right away.\n\n")
                + usage
                + (codexSaysNotApplicable
                   ? L10n.t("Achtung: Codex meldet, dass dieser Reset im Moment nicht anwendbar ist – vermutlich, weil kein Limit erreicht ist. Einlösen bringt dann wahrscheinlich nichts. Ob der Reset dabei trotzdem verbraucht wird, ist nicht bekannt.\n\n",
                            "Note: Codex reports that this reset doesn’t apply right now – probably because no limit is reached. Using it will likely do nothing. Whether the reset is spent anyway is not known.\n\n")
                   : "")
                + L10n.t("Das lässt sich nicht rückgängig machen.", "This can’t be undone."),
            confirm: L10n.t("Reset einlösen", "Use Reset"),
            cancel: L10n.t("Abbrechen", "Cancel"))
    }

    /// Asks, and on a yes spends one reset. nil if nothing was attempted.
    @discardableResult
    func useCodexReset() async -> ResetOutcome? {
        guard !isBusy, available > 0 else { return nil }
        // Busy before the dialog opens, so a second click can't stack a second one.
        isBusy = true
        defer { isBusy = false }
        guard confirm(prompt()) else { return nil }
        let outcome = await redeemer.redeem()
        afterwards()
        let message = L10n.describe(outcome)
        report(message.title, message.text)
        return outcome
    }

    // MARK: Dialogs

    /// The confirmation dialog. Cancel is the default button (Return); the button that spends
    /// the reset has no key at all — it takes a deliberate click.
    static func makeAlert(_ prompt: Prompt) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = prompt.title
        alert.informativeText = prompt.text
        let cancel = alert.addButton(withTitle: prompt.cancel)
        // Set explicitly: in a localized app AppKit gives a button titled "Abbrechen" the
        // Escape key instead and would leave the dialog without a default button.
        cancel.keyEquivalent = "\r"
        let use = alert.addButton(withTitle: prompt.confirm)
        use.hasDestructiveAction = true
        use.keyEquivalent = ""
        return alert
    }

    private static func ask(_ prompt: Prompt) -> Bool {
        let alert = makeAlert(prompt)
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertSecondButtonReturn
    }

    private static func tell(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// Every attempt to use a reset leaves a line in ~/Library/Logs/AiQuota/resets.log:
/// when, the HTTP status and the result code. Never tokens or ids.
enum ResetLog {
    static let file = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Logs/AiQuota/resets.log")

    static func write(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: file) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data(line.utf8))
        } else {
            // New file: readable by the user only.
            FileManager.default.createFile(atPath: file.path, contents: Data(line.utf8),
                                           attributes: [.posixPermissions: 0o600])
        }
        Diagnostics.log(message)
    }
}
