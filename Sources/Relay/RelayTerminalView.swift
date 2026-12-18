import AppKit
import Carbon.HIToolbox
import SwiftTerm
import RelayCore

/// The terminal view: SwiftTerm's, plus file links that open in an editor.
final class RelayTerminalView: LocalProcessTerminalView {
    /// The session's current directory, for relative paths.
    var directoryProvider: (() -> String?)?

    /// ⌘-click on `src/app.ts:42` opens the file at that line; URLs keep
    /// SwiftTerm's normal handling.
    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        if !request.isExplicit, let link = FileLink.resolve(request.link, base: directoryProvider?()) {
            Editor.open(link)
            return
        }
        super.requestOpenLink(source: source, request: request)
    }
}

/// Opens files in the user's editor at a line: Cursor, VS Code or Zed when
/// installed (they take `path:line:col`), otherwise the default app.
@MainActor
enum Editor {
    private static let candidates: [(command: String, goFlag: Bool)] = [("cursor", true), ("code", true), ("zed", false)]

    static func open(_ link: FileLink) {
        let path = AppEnvironment.shared.loginPath ?? ProcessInfo.processInfo.environment["PATH"] ?? ""
        let dirs = path.split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        for (command, goFlag) in candidates {
            if let dir = dirs.first(where: { FileManager.default.isExecutableFile(atPath: "\($0)/\(command)") }) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "\(dir)/\(command)")
                process.arguments = link.editorArguments(goFlag: goFlag)
                if (try? process.run()) != nil { return }
            }
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: link.path))
    }
}

/// ⌃` shows Relay from anywhere, or hides it when it is in front.
@MainActor
final class GlobalHotKey {
    nonisolated(unsafe) private var ref: EventHotKeyRef?
    nonisolated(unsafe) private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, _, user in
            guard let user else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { hotKey.action() } }
            return noErr
        }, 1, &spec, me, &handler)
        let id = EventHotKeyID(signature: OSType(0x524C4159), id: 1) // "RLAY"
        RegisterEventHotKey(UInt32(kVK_ANSI_Grave), UInt32(controlKey), id, GetApplicationEventTarget(), 0, &ref)
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}
