import AppKit
import SwiftTerm
import SwiftUI
import RelayCore

/// Relay's single dark theme: one ground, one accent, quiet status colours.
enum Theme {
    static let background = NSColor(srgbRed: 0.071, green: 0.075, blue: 0.086, alpha: 1)   // #121316
    static let foreground = NSColor(srgbRed: 0.878, green: 0.886, blue: 0.906, alpha: 1)   // #E0E2E7
    static let accent = NSColor(srgbRed: 0.416, green: 0.627, blue: 1.0, alpha: 1)         // #6AA0FF
    static let selection = NSColor(srgbRed: 0.416, green: 0.627, blue: 1.0, alpha: 0.28)
    static let dimOverlay = NSColor(white: 0, alpha: 0.32)
    static let padding: CGFloat = 10

    static let defaultFontSize: CGFloat = 13
    static let minimumFontSize: CGFloat = 9
    static let maximumFontSize: CGFloat = 28

    static func terminalFont(size: CGFloat) -> NSFont {
        NSFont(name: "SF Mono", size: size)
            ?? NSFont(name: "SFMono-Regular", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    /// The 16 ANSI colours, tuned for the dark ground.
    static let ansi: [SwiftTerm.Color] = [
        "1B1D22", "F0716B", "7FD08A", "E8C46A", "6AA0FF", "C792EA", "5FD3D8", "C9CDD6",
        "5A5F6B", "FF8F88", "9BE3A4", "F5D98C", "8DB8FF", "D8ADF2", "8AE4E8", "F3F4F7",
    ].map(color)

    private static func color(_ hex: String) -> SwiftTerm.Color {
        let v = UInt32(hex, radix: 16) ?? 0
        return SwiftTerm.Color(red8: UInt16((v >> 16) & 0xFF), green8: UInt16((v >> 8) & 0xFF), blue8: UInt16(v & 0xFF))
    }

    /// Metal is used only for panes on screen: each Metal view keeps ~25 MB
    /// of GPU buffers, while a hidden pane on Core Text costs ~1.4 MB
    /// (measured with 10 sessions: 290 MB all-Metal vs 65 MB all-Core-Text).
    /// View ▸ GPU Rendering. Off saves the ~20–30 MB of frame buffers the
    /// visible Metal view needs, at the cost of slower drawing of floods.
    @MainActor static var gpuRendering: Bool {
        get {
            ProcessInfo.processInfo.environment["RELAY_RENDERER"] != "coretext"
                && (AppDefaults.shared.object(forKey: "gpuRendering") as? Bool ?? true)
        }
        set { AppDefaults.shared.set(newValue, forKey: "gpuRendering") }
    }

    @MainActor static func setVisible(_ visible: Bool, _ view: TerminalView) {
        let metal = visible && gpuRendering
        guard metal != view.isUsingMetalRenderer else { return }
        do { try view.setUseMetal(metal) } catch { NSLog("Relay: Metal unavailable, using Core Text: \(error)") }
    }

    @MainActor static func apply(to view: TerminalView, fontSize: CGFloat) {
        view.font = terminalFont(size: fontSize)
        view.nativeBackgroundColor = background
        view.nativeForegroundColor = foreground
        view.caretColor = accent
        view.selectedTextBackgroundColor = selection
        view.installColors(ansi)
        view.optionAsMetaKey = true
        // GPU text rendering; fall back to Core Text if Metal is unavailable.

    }
}

/// How an activity looks in the sidebar and title bar.
extension Activity {
    var symbol: String {
        switch self {
        case .idle: "circle"
        case .running: "circle.lefthalf.filled"
        case .agentWorking: "circle.fill"
        case .agentWaiting: "exclamationmark.circle.fill"
        case .agentDone: "checkmark.circle.fill"
        case .exited: "xmark.circle"
        }
    }

    var tint: SwiftUI.Color {
        switch self {
        case .idle: .secondary.opacity(0.6)
        case .running: SwiftUI.Color(red: 0.50, green: 0.82, blue: 0.54)
        case .agentWorking: SwiftUI.Color(nsColor: Theme.accent)
        case .agentWaiting: SwiftUI.Color(red: 0.93, green: 0.73, blue: 0.30)
        case .agentDone: SwiftUI.Color(red: 0.50, green: 0.82, blue: 0.54)
        case .exited: .secondary.opacity(0.5)
        }
    }

    var label: String {
        switch self {
        case .idle: "Idle"
        case .running(let command): command
        case .agentWorking(let agent): "\(agent.name) is working"
        case .agentWaiting(_, let reason): reason
        case .agentDone(let agent, let summary): summary == "Turn finished" ? "\(agent.name) finished its turn" : summary
        case .exited(let code): code.map { "Exited (\($0))" } ?? "Exited"
        }
    }
}
