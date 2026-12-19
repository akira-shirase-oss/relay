import AppKit
import RelayCore

/// Asks before possible secrets leave the Mac in a commit, a merge or an
/// exported transcript (PRD 7). Values are shown masked.
@MainActor enum SecretsAlert {
    /// True when there is something to ask about: findings, or text too
    /// large to check whole.
    static func needed(_ report: SecretReport) -> Bool { !report.findings.isEmpty || !report.complete }

    /// The index of the chosen button in `buttons`, or nil for Cancel.
    /// Return presses `defaultButton` (nil: Cancel); Escape cancels.
    static func ask(_ report: SecretReport, in what: String, detail: String,
                    buttons: [String], defaultButton: Int? = nil) -> Int? {
        let alert = NSAlert()
        alert.alertStyle = .warning
        let count = report.findings.count
        alert.messageText = count == 0
            ? "Relay could not check all of \(what) for secrets"
            : "\(count) possible secret\(count == 1 ? "" : "s") in \(what)"
        var text = detail
        if count > 0 { text += "\n\n" + SecretScanner.summary(report.findings) }
        if !report.complete { text += "\n\nOnly the first \(SecretScanner.maxBytes / 1_048_576) MB were checked." }
        alert.informativeText = text
        for title in buttons { alert.addButton(withTitle: title) }
        alert.addButton(withTitle: "Cancel")
        for (i, button) in alert.buttons.enumerated() {
            let isDefault = i == (defaultButton ?? buttons.count)
            button.keyEquivalent = isDefault ? "\r" : (i == buttons.count ? "\u{1B}" : "")
        }
        let index = alert.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
        return index < buttons.count ? index : nil
    }

    /// The scan itself failed (git refused, a folder vanished): say so and
    /// let the user decide.
    static func couldNotCheck(_ error: Error, action: String) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Relay could not check these changes for secrets"
        alert.informativeText = "\(error)"
        alert.addButton(withTitle: "\(action) Anyway")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = ""
        alert.buttons[1].keyEquivalent = "\r"
        return alert.runModal() == .alertFirstButtonReturn
    }
}
