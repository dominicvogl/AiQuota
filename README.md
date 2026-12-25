# AiQuota

Kleine native macOS-Menüleisten-App: zeigt auf einen Blick, wie weit die Kontingente von
**Claude** (Sitzung, Woche, Fable) und **Codex** (Sitzung, Woche) verbraucht sind.

> **English:** AiQuota is a small native macOS menu bar app that shows how much of your Claude and
> Codex usage limits is used up. It reuses the logins of the `claude` and `codex` CLIs. Requires
> macOS 13+ and Xcode; install with `scripts/build-app.sh install`. MIT licensed.

![Menüleisten-Symbol in verschiedenen Zuständen, hell und dunkel](docs/icons.png)

<details>
<summary>Detailansicht nach einem Klick (drei Beispielzustände mit Beispieldaten)</summary>

<img src="docs/panel-light.png" width="300" alt="Detailansicht mit Balken für Claude und Codex: normal, fast aufgebraucht, abgelaufener Login">

</details>

In der Menüleiste bedeutet:

- **5h** – Sitzung (5-Stunden-Fenster)
- **Wo.** – Woche
- **Fab** – Fable (Wochenlimit für das Modell; andere Modelle mit ihren ersten drei Buchstaben)

Codex zeigt je nach Plan nur **Wo.** oder **5h** und **Wo.** Die Kürzel stehen links neben
ihrem Balken und sind hochkant gesetzt (von unten nach oben zu lesen), so brauchen drei
Zeichen nur die Breite von einem. Auf einem MacBook muss das Item zwischen Notch und die
übrigen Menüleisten-Symbole passen, sonst blendet macOS es samt Menü aus. Reicht der Platz
dafür nicht, weicht die App auf je einen Buchstaben unter den Balken aus (S, W, F – etwa
25 pt schmaler), bis sich die Bildschirm-Anordnung ändert.

Jeder Balken ist ein Füllstand. Ab 75 % wird er orange, ab 90 % rot. Ein Klick öffnet die
Details: verbraucht, übrig, Zeit bis zum Reset. Der kleine Strich im Balken zeigt, wie viel
vom Zeitfenster schon vorbei ist – liegt die Füllung links davon, reicht das Kontingent.

## Installieren

Voraussetzung: macOS 13 oder neuer, Xcode (oder die Command Line Tools) und ein Login in
`claude` bzw. `codex`.

```bash
git clone https://github.com/dominicvogl/AiQuota.git
cd AiQuota
scripts/build-app.sh install
```

Das baut `build/AiQuota.app`, kopiert sie nach `/Applications` und startet sie.
Nur bauen: `scripts/build-app.sh`.

## Bedienung

- **Aktualisierung:** automatisch alle 2 Minuten, nach dem Aufwachen und manuell mit
  „Jetzt aktualisieren“ (⌘R). Lehnt ein Anbieter eine Abfrage mit „zu viele Abfragen“ ab
  (bei Claude zweimal beobachtet, Ursache unbekannt), wartet die App 4, dann 8, 16 und
  höchstens 30 Minuten und zeigt so lange den letzten Stand; ⌘R fragt immer sofort. Nach
  einem Neustart fragt sie nicht erneut, wenn ihr letzter Abruf jünger als 90 Sekunden ist.
- **Übrig statt verbraucht anzeigen:** dreht Balken und Zahlen um.
- **Codex-Reset einlösen …:** erscheint nur, solange Codex einen Limit-Reset meldet (siehe unten).
- **Claude-Resets in Claude Code öffnen …:** öffnet Claude Code mit `/limit-reset` im Terminal (siehe unten).
- **Bei Anmeldung starten:** trägt die App als Anmeldeobjekt ein.

## Woher die Daten kommen

Kein eigener Login. Die App liest, was die CLIs ohnehin haben, und fragt damit die
Auslastung ab – dieselben Endpunkte, die die CLIs selbst benutzen.

| | Login | Abfrage | Falls das nicht geht |
|---|---|---|---|
| Claude | Schlüsselbund-Eintrag „Claude Code-credentials“ (über `/usr/bin/security`, daher ohne Rückfrage), sonst `~/.claude/.credentials.json` | `api.anthropic.com/api/oauth/usage` | letzter Stand aus `~/.claude.json` |
| Codex | `~/.codex/auth.json` | `chatgpt.com/backend-api/wham/usage` | letzter Stand aus den Sitzungslogs in `~/.codex/sessions` |

Die App **liest nur**. Sie erneuert keine Tokens und schreibt nichts zurück – sie kann die
CLIs also nicht ausloggen. Die Kehrseite: Das Claude-Token gilt nur einige Stunden. Ist es
abgelaufen, zeigt die App den letzten bekannten Stand (blasser, mit Hinweis im Menü), bis
`claude` das nächste Mal läuft und den Login selbst erneuert. Ein Limit, dessen Zeitfenster
seit dem letzten Abruf neu begonnen hat, erscheint dann als leerer Umriss statt als
irreführende 0 %.

Außer an die beiden Adressen oben und – nur für Codex-Resets – an die im nächsten Abschnitt
wird nichts gesendet.

## Limit-Resets

Ein Limit-Reset setzt die Limits eines Anbieters sofort zurück. Er lässt sich **nicht
rückgängig machen**.

**Codex:** Unter den Codex-Balken steht, wie viele Resets das Konto hält und wann der nächste
verfällt („1 Reset verfügbar · verfällt in 11 Std“). Die Anzahl kommt mit jeder normalen
Abfrage, die Verfallszeit aus einer eigenen Liste
(`chatgpt.com/backend-api/wham/rate-limit-reset-credits`), die höchstens einmal pro Stunde
gelesen wird.

Codex meldet zwei Zahlen: wie viele Resets das Konto hält und wie viele davon „anwendbar“
sind. Die zweite war im Test 0, obwohl ein Reset vorhanden war (bei 13 % Verbrauch,
vermutlich weil kein Limit erreicht war). Was sie genau bedeutet, ist nicht dokumentiert,
deshalb sperrt sie den Menüeintrag nicht; die Rückfrage weist dann aber darauf hin, dass
Einlösen wahrscheinlich nichts bringt.

„Codex-Reset einlösen …“ im Menü:

1. fragt nach, mit aktuellem Verbrauch und dem Hinweis, dass es nicht rückgängig geht.
   Vorbelegt ist „Abbrechen“.
2. liest nach einem Ja die Liste neu, nimmt den Reset, der zuerst verfällt, und schickt
   **genau eine** Anfrage (`…/rate-limit-reset-credits/consume`). Wiederholt wird nie von
   selbst.
3. meldet das Ergebnis und sagt dabei, ob etwas eingelöst wurde. Bleibt die Antwort aus,
   heißt es „unklar“. Ein erneuter Versuch schaut dann zuerst in die Liste: Ist der Reset
   von damals verschwunden, wird nichts gesendet (er wurde eingelöst oder ist verfallen).
   Steht er noch da, wird genau dieselbe Anfrage mit derselben Kennung wiederholt, statt
   einen zweiten Reset anzufordern. Das gilt auch nach einem Neustart der App: Bevor die
   Anfrage rausgeht, legt die App ihre zwei Kennungen (Reset und Anfrage, kein Token) in
   `~/Library/Application Support/AiQuota/pending-reset.json` ab und löscht die Datei, sobald
   eine eindeutige Antwort da ist. Lässt sich die Datei nicht schreiben, wird nichts gesendet.

Jeder Versuch hinterlässt eine Zeile in `~/Library/Logs/AiQuota/resets.log` (Zeit,
HTTP-Status, Ergebnis-Code – keine Tokens, keine Kennungen).

Das Einlösen selbst ließ sich nicht gegen den echten Dienst testen, weil jeder Test einen
Reset verbrauchen würde. Geprüft ist es gegen eine Attrappe (`swift test`, `--selftest`);
der erste echte Klick ist der erste echte Test. Echtes Senden ist nur in der laufenden
Menüleisten-App freigeschaltet, in allen Test- und Diagnose-Modi ist es gesperrt.

**Claude:** Anthropic nennt Claudes Resets nur Claude Code selbst. Jede andere App bekommt
auf die Frage die Antwort „nicht berechtigt“ (`ineligible_reason: surface`). AiQuota gibt
sich nicht als Claude Code aus und kann Claude-Resets deshalb weder zählen noch einlösen.

Stattdessen öffnet „Claude-Resets in Claude Code öffnen …“ ein Terminal-Fenster mit Claude
Code und dem Befehl `/limit-reset`. Dort stehen die Resets, und Claude Code fragt selbst
nach, bevor es einen einlöst. AiQuota schreibt dafür nur ein kleines Startskript
(`~/Library/Application Support/AiQuota/Claude-Resets.command`) und öffnet es; Claude Code
startet in einem eigenen leeren Ordner daneben und fragt beim ersten Mal, ob es diesem
Ordner vertraut.

## Entwickeln

```bash
swift build
```

```bash
swift test
```

Diagnose ohne Oberfläche (gibt nie Tokens aus):

```bash
.build/debug/AiQuota --dump
```

Was die Anbieter dieser App über Resets sagen (nur lesend, löst nichts ein; gibt Aufbau und
Anzahl aus, keine Kennungen):

```bash
.build/debug/AiQuota --probe-resets
```

Abrufe mitprotokollieren (eine Zeile pro Aktualisierung, optional mit Selbstbeenden nach N Sekunden;
in so einem Lauf ist das Einlösen von Resets gesperrt):

```bash
AIQUOTA_LOG=1 AIQUOTA_EXIT_AFTER=300 build/AiQuota.app/Contents/MacOS/AiQuota
```

Aussehen prüfen, ohne die App zu starten – schreibt PNGs in den angegebenen Ordner:

```bash
.build/debug/AiQuota --render build/preview
```

```bash
.build/debug/AiQuota --selftest build/selftest
```

Aufbau: `Sources/AiQuotaCore` enthält Abruf, Parser und die Icon-Zeichnung,
`Sources/AiQuota` die Menüleisten-App.

## Hinweis

AiQuota ist ein inoffizielles Projekt und steht in keiner Verbindung zu Anthropic oder OpenAI.
Die abgefragten Endpunkte sind nicht öffentlich dokumentiert und können sich jederzeit ändern;
dann zeigt die App womöglich nichts oder nur alte Werte an. Nutzung auf eigene Verantwortung.

## Lizenz

[MIT](LICENSE) – frei verwendbar, auch verändert und kommerziell, solange der Lizenztext
erhalten bleibt.
