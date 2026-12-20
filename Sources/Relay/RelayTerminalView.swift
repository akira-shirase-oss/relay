import AppKit
import Carbon.HIToolbox
import SwiftTerm
import RelayCore

/// The terminal view: SwiftTerm's, plus file links that open in an editor.
final class RelayTerminalView: LocalProcessTerminalView {
    /// The session's current directory, for relative paths.
    var directoryProvider: (() -> String?)?
    /// Every byte going to the program: typed keys, pastes and Relay's own
    /// input (`relay send`, delivered messages).
    var onInput: ((ArraySlice<UInt8>) -> Void)?

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onInput?(data)
        super.send(source: source, data: data)
    }

    // MARK: Memory

    /// SwiftTerm's Metal surface keeps Core Animation's default pool of three
    /// drawables, each the size of the pane in pixels (32.5 MB for a full
    /// window on a scaled Retina display). A terminal draws on demand, so two
    /// are enough: one on screen, one being drawn. This catches both the first
    /// Metal surface and the one SwiftTerm rebuilds when the window changes.
    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if let metal = subview.layer as? CAMetalLayer, metal.maximumDrawableCount > 2 {
            metal.maximumDrawableCount = 2
        }
    }

    // MARK: Drag and drop

    /// Accept files and images dropped on the terminal.
    func enableDrops() {
        registerForDraggedTypes([.fileURL, .png, .tiff, .string])
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    /// Files paste as shell-quoted paths (Claude Code and Codex attach a
    /// pasted image path); an image without a file (from a browser, a
    /// screenshot thumbnail) is saved to a temporary file first.
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let board = sender.draggingPasteboard
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return paste(droppedFiles: urls, image: urls.isEmpty ? NSImage(pasteboard: board) : nil,
                     string: board.string(forType: .string))
    }

    /// The drop itself (separate so it can be exercised without a drag).
    @discardableResult
    func paste(droppedFiles urls: [URL], image: NSImage?, string: String?) -> Bool {
        var text: String?
        if !urls.isEmpty {
            text = urls.map { SSH.quote($0.path) }.joined(separator: " ")
        } else if let image, let path = Self.saveDroppedImage(image) {
            text = SSH.quote(path)
        } else if let string {
            text = string
        }
        guard let text else { return false }
        pasteText(text + " ")
        window?.makeFirstResponder(self)
        return true
    }

    /// ~/Library/Caches/Relay/drops/drop-<time>.png (owner-only folder).
    static func saveDroppedImage(_ image: NSImage) -> String? {
        guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Relay/drops")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = dir.appendingPathComponent("drop-\(stamp)-\(Int.random(in: 100...999)).png")
        do { try png.write(to: url); return url.path } catch { return nil }
    }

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
