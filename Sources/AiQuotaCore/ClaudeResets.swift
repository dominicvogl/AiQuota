import Foundation

/// Claude's limit resets can't be read by this app: Anthropic tells them only to Claude Code.
/// So the app hands over to Claude Code instead, which shows them and asks before using one.
public enum ClaudeResets {
    /// The Claude Code command that lists the resets. It uses nothing until confirmed there.
    public static let command = "/limit-reset"

    /// A shell script that starts Claude Code on that command. Opened as a `.command` file it
    /// runs in a Terminal window, with the user's own shell environment.
    public static func terminalScript(workingDirectory: String) -> String {
        """
        #!/bin/zsh
        # Written by AiQuota. Starts Claude Code on its own limit-reset screen.
        # AiQuota uses no reset itself; Claude Code asks before it uses one.
        cd \(quoted(workingDirectory)) || exit 1
        if command -v claude >/dev/null 2>&1; then
          exec claude "\(command)"
        elif [ -x "$HOME/.local/bin/claude" ]; then
          exec "$HOME/.local/bin/claude" "\(command)"
        fi
        echo "Claude Code (claude) wurde nicht gefunden / was not found."

        """
    }

    /// Single-quoted for the shell, so nothing in a path is expanded.
    static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
