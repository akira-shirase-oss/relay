import AppKit
import SwiftUI
import RelayCore

/// One thing the launcher can do.
struct PaletteItem: Identifiable {
    enum Kind { case agent, session, action, run }
    let id: String
    let kind: Kind
    let title: String
    let subtitle: String
    let symbol: String
    let shortcut: String?
    /// Runs the item. `isolated` is true when chosen with ⌥↩ (agents only:
    /// start in a new git worktree).
    let perform: (_ isolated: Bool) -> Void
    var supportsIsolation: Bool { kind == .agent }
}

/// A floating panel above the main window.
@MainActor
final class CommandPalette {
    private var panel: PalettePanel?
    private let itemsProvider: (String) -> [PaletteItem]

    init(items: @escaping (String) -> [PaletteItem]) {
        itemsProvider = items
    }

    var isVisible: Bool { panel?.isVisible ?? false }

    func toggle(over window: NSWindow?) {
        if isVisible { close() } else { show(over: window) }
    }

    func show(over window: NSWindow?) {
        let panel = PalettePanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
                                 styleMask: [.titled, .fullSizeContentView],
                                 backing: .buffered, defer: false)
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.onResign = { [weak self] in self?.close() }
        let view = PaletteView(items: itemsProvider) { [weak self] in self?.close() }
        panel.contentView = NSHostingView(rootView: view)
        if let frame = window?.frame {
            panel.setFrameOrigin(NSPoint(x: frame.midX - 280, y: frame.maxY - 140 - 380))
        } else {
            panel.center()
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let panel else { return }
        self.panel = nil
        panel.onResign = nil
        panel.orderOut(nil)
    }
}

final class PalettePanel: NSPanel {
    var onResign: (() -> Void)?
    override var canBecomeKey: Bool { true }
    override func resignKey() {
        super.resignKey()
        onResign?()
    }
}

private struct PaletteView: View {
    let items: (String) -> [PaletteItem]
    let close: () -> Void
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        let results = items(query)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Start an agent, open a folder, or type a command", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .onSubmit { run(results, isolated: NSEvent.modifierFlags.contains(.option)) }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, item in
                            row(item, selected: index == selection)
                                .id(index)
                                .onTapGesture { selection = index; run(results, isolated: false) }
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selection) { _, value in proxy.scrollTo(value) }
            }
            Divider()
            HStack(spacing: 14) {
                hint("↩", "run")
                hint("⌥↩", "agent in new worktree")
                hint("esc", "close")
                Spacer()
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .frame(width: 560, height: 380)
        .background(.regularMaterial)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selection = 0 }
        .onKeyPress(.downArrow) { move(1, count: results.count); return .handled }
        .onKeyPress(.upArrow) { move(-1, count: results.count); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
    }

    private func move(_ delta: Int, count: Int) {
        guard count > 0 else { return }
        selection = (selection + delta + count) % count
    }

    private func run(_ results: [PaletteItem], isolated: Bool) {
        guard results.indices.contains(selection) else { return }
        let item = results[selection]
        close()
        item.perform(isolated && item.supportsIsolation)
    }

    private func row(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: item.symbol)
                .frame(width: 18)
                .foregroundStyle(selected ? Color.white : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title).font(.system(size: 13))
                if !item.subtitle.isEmpty {
                    Text(item.subtitle).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let shortcut = item.shortcut {
                Text(shortcut).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(selected ? Color(nsColor: Theme.accent).opacity(0.35) : .clear))
        .contentShape(Rectangle())
    }

    private func hint(_ key: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 10.5, weight: .medium, design: .monospaced))
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 3).fill(Color.white.opacity(0.08)))
            Text(text)
        }
    }
}

/// Case-insensitive subsequence match ("cc" matches "Claude Code").
func fuzzyMatches(_ query: String, _ text: String) -> Bool {
    let q = query.lowercased().filter { !$0.isWhitespace }
    guard !q.isEmpty else { return true }
    var it = text.lowercased().makeIterator()
    for ch in q {
        var found = false
        while let c = it.next() { if c == ch { found = true; break } }
        if !found { return false }
    }
    return true
}
