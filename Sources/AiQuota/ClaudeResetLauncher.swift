import AppKit
import AiQuotaCore

/// Opens Claude Code on its limit-reset screen in a Terminal window.
///
/// The app itself sends nothing to Anthropic for this and uses no reset: it writes a small
/// script and opens it. Showing the resets and asking before one is used is Claude Code's part.
@MainActor
final class ClaudeResetLauncher {
    let folder: URL
    /// Opens the script. Replaced in the self-test, which must not start a Terminal.
    var open: (URL) -> Bool = { NSWorkspace.shared.open($0) }

    init(folder: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AiQuota", isDirectory: true)) {
        self.folder = folder
    }

    var scriptURL: URL { folder.appendingPathComponent("Claude-Resets.command") }
    /// Claude Code starts here: an empty folder of its own, so it reads no project.
    var workingDirectory: URL { folder.appendingPathComponent("claude-resets", isDirectory: true) }

    @discardableResult
    func launch() -> Bool {
        do {
            try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
            try Data(ClaudeResets.terminalScript(workingDirectory: workingDirectory.path).utf8)
                .write(to: scriptURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)
        } catch {
            Diagnostics.log("claude resets: could not write the start script (\(error.localizedDescription))")
            return false
        }
        let opened = open(scriptURL)
        Diagnostics.log("claude resets: opened Claude Code in a terminal -> \(opened)")
        return opened
    }
}
