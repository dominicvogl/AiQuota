import Foundation

/// German if the system prefers German, English otherwise.
public enum L10n {
    public static var isGerman: Bool = Locale.preferredLanguages.first?.hasPrefix("de") ?? false

    public static func t(_ german: String, _ english: String) -> String { isGerman ? german : english }

    public static func label(for quota: Quota) -> String {
        switch quota.kind {
        case .session: return t("Sitzung", "Session")
        case .weekly: return t("Woche", "Week")
        case .model: return quota.modelName ?? t("Modell", "Model")
        }
    }

    /// Up to three characters, drawn upright beside the bar in the menu bar: "5h", "Wo.", "Fab".
    public static func barLabel(for quota: Quota) -> String {
        switch quota.kind {
        case .session: return "5h"
        case .weekly: return t("Wo.", "Wk.")
        case .model: return String((quota.modelName ?? t("Modell", "Model")).prefix(3))
        }
    }

    /// One letter, for the narrow layout with the names under the bars: S(itzung/ession),
    /// W(oche/eek), and the model's initial (F for Fable).
    public static func shortLabel(for quota: Quota) -> String {
        switch quota.kind {
        case .session: return "S"
        case .weekly: return "W"
        case .model:
            let name = quota.modelName ?? t("Modell", "Model")
            let initial = String(name.prefix(1)).uppercased()
            // "Sonnet" would read like "Session": use two letters when the initial is taken.
            return ["S", "W"].contains(initial) ? String(name.prefix(2)) : initial
        }
    }

    public static func percent(_ value: Double) -> String {
        let rounded = Int(saturating: value)
        return isGerman ? "\(rounded) %" : "\(rounded)%"
    }

    /// "5 T 23 Std" / "3 Std 51 Min" / "12 Min" (English: "5d 23h" / "3h 51m" / "12m")
    public static func duration(_ interval: TimeInterval) -> String {
        let minutes = max(Int(saturating: interval / 60), 1)
        let (d, h, m) = (minutes / 1440, (minutes % 1440) / 60, minutes % 60)
        if d > 0 { return isGerman ? "\(d) T \(h) Std" : "\(d)d \(h)h" }
        if h > 0 { return isGerman ? "\(h) Std \(m) Min" : "\(h)h \(m)m" }
        return isGerman ? "\(m) Min" : "\(m)m"
    }

    public static func reset(_ quota: Quota, now: Date) -> String? {
        guard let resetsAt = quota.resetsAt, resetsAt > now else { return nil }
        return t("neu in ", "resets in ") + duration(resetsAt.timeIntervalSince(now))
    }

    public static func age(_ date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return t("gerade eben", "just now") }
        return t("vor ", "") + duration(seconds) + t("", " ago")
    }

    public static func describe(_ issue: ProviderIssue, provider: Provider, retryAt: Date? = nil) -> String {
        let cli = provider == .claude ? "claude" : "codex"
        if issue == .rateLimited, let retryAt {
            let time = retryAt.formatted(date: .omitted, time: .shortened)
            return t("Zu viele Abfragen – nächster Versuch um \(time).",
                     "Too many requests – trying again at \(time).")
        }
        switch issue {
        case .notLoggedIn:
            return t("Kein Login gefunden – einmal „\(cli)“ im Terminal starten und anmelden.",
                     "No login found – run “\(cli)” in a terminal and sign in.")
        case .tokenExpired:
            return t("Login abgelaufen – wird erneuert, sobald „\(cli)“ wieder läuft.",
                     "Login expired – it renews the next time “\(cli)” runs.")
        case .rateLimited:
            return t("Zu viele Abfragen – nächster Versuch beim nächsten Intervall.",
                     "Too many requests – retrying on the next interval.")
        case .network(let message):
            return t("Keine Verbindung: ", "No connection: ") + message
        case .unexpected(let message):
            return t("Unerwartete Antwort: ", "Unexpected response: ") + message
        }
    }

    // MARK: Limit resets

    /// "1 Reset verfügbar · verfällt in 11 Std 2 Min"
    public static func resets(count: Int, nextExpiry: Date?, now: Date) -> String {
        var text = isGerman ? (count == 1 ? "1 Reset verfügbar" : "\(count) Resets verfügbar")
                            : (count == 1 ? "1 reset available" : "\(count) resets available")
        if let nextExpiry, nextExpiry > now {
            text += t(" · verfällt in ", " · expires in ") + duration(nextExpiry.timeIntervalSince(now))
        }
        return text
    }

    /// What to tell the user after an attempt to use a reset. Says plainly whether anything was spent.
    public static func describe(_ outcome: ResetOutcome) -> (title: String, text: String) {
        switch outcome {
        case .done:
            return (t("Reset eingelöst", "Reset used"),
                    t("Codex hat deine Limits zurückgesetzt.", "Codex has reset your limits."))
        case .alreadyUsed:
            return (t("Reset war schon eingelöst", "Reset was already used"),
                    t("Ein früherer Versuch ist durchgegangen. Jetzt wurde nichts Neues eingelöst.",
                      "An earlier attempt went through. Nothing new was used now."))
        case .earlierResetGone:
            return (t("Früherer Reset nicht mehr verfügbar", "Earlier reset no longer available"),
                    t("Der Reset aus deinem früheren, unklaren Versuch steht nicht mehr in der Liste: Er wurde eingelöst oder ist verfallen. Jetzt wurde nichts gesendet.",
                      "The reset from your earlier, unclear attempt is no longer listed: it was used or has expired. Nothing was sent now."))
        case .nothingToReset:
            return (t("Nichts zurückzusetzen", "Nothing to reset"),
                    t("Codex meldet, dass es gerade nichts zurückzusetzen gibt. Der Reset wurde nicht eingelöst.",
                      "Codex says there is nothing to reset right now. The reset was not used."))
        case .noCredit:
            return (t("Kein Reset verfügbar", "No reset available"),
                    t("Codex meldet keinen einlösbaren Reset. Es wurde nichts eingelöst.",
                      "Codex reports no usable reset. Nothing was used."))
        case .loginRejected:
            return (t("Codex-Login nicht akzeptiert", "Codex login not accepted"),
                    t("Starte „codex“ einmal im Terminal und versuche es dann erneut. Es wurde nichts eingelöst.",
                      "Run “codex” once in a terminal, then try again. Nothing was used."))
        case .refused(let detail):
            return (t("Reset nicht eingelöst", "Reset not used"),
                    t("Codex hat die Anfrage abgelehnt (\(detail)). Es wurde nichts eingelöst.",
                      "Codex turned the request down (\(detail)). Nothing was used."))
        case .notSent(let detail):
            return (t("Reset nicht eingelöst", "Reset not used"),
                    t("Die Anfrage wurde nicht abgeschickt (\(detail)). Es wurde nichts eingelöst.",
                      "The request was not sent (\(detail)). Nothing was used."))
        case .unconfirmed(let detail):
            return (t("Unklar, ob der Reset eingelöst wurde", "Unclear whether the reset was used"),
                    t("Codex hat nicht eindeutig geantwortet (\(detail)). Prüfe in einer Minute die Anzeige. Ein erneuter Versuch wiederholt genau dieselbe Anfrage, statt einen weiteren Reset anzufordern.",
                      "Codex gave no clear answer (\(detail)). Check the numbers in a minute. Trying again repeats exactly the same request instead of asking for another reset."))
        }
    }
}
