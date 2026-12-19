import Foundation

/// Says whether a session's screen is asking a question that typed text and
/// Return would answer: a permission menu ("Do you want to proceed? ❯ 1. Yes"),
/// a trust prompt, a y/n question, a password. Relay never types a message
/// into such a screen, because Return would pick the highlighted choice.
///
/// Without hooks, an agent showing a permission menu looks the same as one
/// waiting for its next prompt (both are quiet), so this reads the screen.
/// It errs towards "asking": a message held back is only delayed.
public enum PromptGuard {
    /// How many of the last non-empty lines are read.
    public static let window = 10

    public static func isAskingQuestion(screen: String) -> Bool {
        let lines = screen.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .suffix(window)
        return lines.contains { line in patterns.contains { line.range(of: $0, options: .regularExpression) != nil } }
    }

    private static let patterns = [
        // Claude Code, Codex and most TUIs: a numbered choice list.
        #"^[❯›>▌▶*]?\s*[1-9][.)]\s+(Yes|No|Allow|Approve|Deny|Reject|Always|Don'?t)\b"#,
        // Menus that say how to answer.
        #"(?i)\b(enter|return) to (confirm|select|continue|approve)\b"#,
        #"(?i)\besc to (cancel|deny|reject)\b"#,
        // Questions an approval asks.
        #"(?i)^(do you want to|would you like to|allow\b|approve\b|trust this)"#,
        #"(?i)\b(proceed|continue|overwrite|allow this)\s*\?\s*$"#,
        // Shell-style questions.
        #"(?i)[\[(]\s*(y/n|y/N|Y/n|yes/no)\s*[\])]"#,
        #"(?i)(password|passphrase|passcode)[^:]{0,40}:\s*$"#,
    ]
}
