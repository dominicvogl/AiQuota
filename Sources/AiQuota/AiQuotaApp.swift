import AppKit
import AiQuotaCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = UsageStore()
    private var controller: StatusController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Started twice (e.g. login item plus a manual launch): keep the one already running.
        if let bundleID = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count > 1 {
            NSApp.terminate(nil)
            return
        }
        // Spending a reset is possible only here: in the menu bar app proper, and not in a
        // timed test run. Every other mode leaves the gate shut.
        if ProcessInfo.processInfo.environment["AIQUOTA_EXIT_AFTER"] == nil { ResetGate.arm() }
        let resets = ResetController(store: store, redeemer: CodexResetRedeemer(
            transport: LiveResetTransport(), log: { ResetLog.write($0) }, memory: UnsettledResetFile()))
        resets.afterwards = { [store] in store.refreshAfterReset() }

        let controller = StatusController(store: store, resets: resets)
        self.controller = controller
        store.start()

        if Diagnostics.enabled {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                let window = controller.statusItem.button?.window
                // On a display with a notch, an item only shows if it lies in the strip right of the notch.
                var fit = "no notch on this display"
                if let frame = window?.frame, let strip = window?.screen?.auxiliaryTopRightArea {
                    fit = frame.minX >= strip.minX ? "fits right of the notch (\(Int(frame.minX - strip.minX)) pt to spare)"
                                                   : "DOES NOT FIT right of the notch"
                }
                Diagnostics.log("menu bar item: frame \(window?.frame ?? .zero) on "
                                + "\(window?.screen?.localizedName ?? "no screen"), visible \(controller.statusItem.isVisible), \(fit)")
            }
        }
        // AIQUOTA_EXIT_AFTER=<seconds>: quit by itself, for timed test runs.
        if let seconds = ProcessInfo.processInfo.environment["AIQUOTA_EXIT_AFTER"].flatMap(Double.init) {
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { NSApp.terminate(nil) }
        }
    }
}

/// `--dump`: fetch once and print what the menu bar would show. Never prints tokens.
func dump() async {
    let now = Date()
    if let validity = ClaudeProvider.loginValidity(now: now) {
        print("Claude login: " + (validity > 0 ? "valid for \(L10n.duration(validity))" : "expired \(L10n.duration(-validity)) ago"))
    }
    for provider in Provider.allCases {
        let status = await UsageFetcher.fetch(provider, now: now)
        print("\(provider.displayName):")
        if let snapshot = status.current(at: now) {
            let source = snapshot.isLive ? "live" : "from disk, \(L10n.age(snapshot.fetchedAt, now: now))"
            print("  source: \(source)   plan: \(snapshot.plan ?? "-")")
            for quota in snapshot.quotas {
                guard quota.isKnown else {
                    print("  \(L10n.label(for: quota)): unknown (reset since the last fetch)")
                    continue
                }
                let reset = L10n.reset(quota, now: now) ?? "-"
                print("  \(L10n.label(for: quota)): \(L10n.percent(quota.usedPercent)) used, "
                      + "\(L10n.percent(quota.remainingPercent)) left, \(reset)")
            }
            if let count = snapshot.resetCount {
                print("  limit resets held: \(count), usable right now: \(snapshot.usableResetCount.map(String.init) ?? "not said")")
            }
        } else {
            print("  no data")
        }
        if let issue = status.issue {
            print("  issue: \(L10n.describe(issue, provider: provider))")
        }
    }
}

@main
enum AiQuotaApp {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())

        /// The value that follows `flag`. A flag without one ends the run: it must not fall
        /// through to starting the menu bar app, the one mode in which resets can be spent.
        func value(after flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag) else { return nil }
            guard arguments.indices.contains(index + 1) else {
                FileHandle.standardError.write(Data("\(flag) needs a value\n".utf8))
                exit(2)
            }
            return arguments[index + 1]
        }

        if arguments.contains("--dump") {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await dump()
                done.signal()
            }
            done.wait()
            exit(0)
        }

        if let folder = value(after: "--render") {
            do {
                try Preview.render(into: URL(fileURLWithPath: folder))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("render failed: \(error)\n".utf8))
                exit(1)
            }
        }

        if arguments.contains("--probe-resets") {
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                print(await ResetProbe.run())
                done.signal()
            }
            done.wait()
            exit(0)
        }

        if let command = value(after: "--login-item") {
            exit(LoginItem.run(command) ? 0 : 1)
        }

        if let folder = value(after: "--selftest") {
            exit(SelfTest.run(into: URL(fileURLWithPath: folder)) ? 0 : 1)
        }

        if let folder = value(after: "--appicon") {
            do {
                try AppIcon.write(iconset: URL(fileURLWithPath: folder))
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("app icon failed: \(error)\n".utf8))
                exit(1)
            }
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // Menu bar only: no Dock icon, no main window.
        app.setActivationPolicy(.accessory)
        app.run()
    }
}
