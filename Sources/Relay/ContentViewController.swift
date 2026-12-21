import AppKit
import SwiftUI

/// Shows the selected session's panes. Terminal views are re-parented, never
/// recreated, so switching sessions keeps scrollback and running programs.
@MainActor
final class ContentViewController: NSViewController {
    private let store: SessionStore
    private var shownSessionID: Session.ID?

    init(store: SessionStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let view = NSView()
        view.wantsLayer = true
        view.layer?.backgroundColor = Theme.background.cgColor
        self.view = view
    }

    /// Rebuilds the view tree for the selected session.
    /// Panes currently on screen; only these use Metal.
    private var visiblePanes: [Pane] = []
    /// Shows the Overview instead of the selected session.
    var showsOverview = false { didSet { if showsOverview != oldValue { if showsOverview { showsReview = false }; reload() } } }
    var showsReview = false { didSet { if showsReview != oldValue { if showsReview { showsOverview = false }; reload() } } }
    var onOpenFromOverview: ((Session.ID) -> Void)?

    func reload(focus: Bool = true) {
        view.subviews.forEach { $0.removeFromSuperview() }
        defer { updateRenderers() }
        if showsOverview || showsReview {
            shownSessionID = nil
            let overview: NSView = showsReview
                ? NSHostingView(rootView: ReviewView(store: store) { [weak self] id in self?.onOpenFromOverview?(id) })
                : NSHostingView(rootView: OverviewView(store: store) { [weak self] id in self?.onOpenFromOverview?(id) })
            overview.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(overview)
            NSLayoutConstraint.activate([
                overview.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                overview.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                overview.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
                overview.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            ])
            return
        }
        guard let session = store.selected else { shownSessionID = nil; return }
        shownSessionID = session.id
        let zoomed = session.zoomedPaneID.flatMap { id in session.panes.first { $0.id == id } }
        let content = build(zoomed.map { .pane($0) } ?? session.root)
        content.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            content.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            content.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        updateDimming()
        if focus { focusSelectedPane() }
    }

    func layoutChanged(in session: Session) {
        if session.id == shownSessionID { reload() } else { updateDimming() }
    }

    /// Puts on-screen panes on Metal and everything else on Core Text.
    private func updateRenderers() {
        let shown: [Pane]
        if showsOverview || showsReview {
            shown = []
        } else if let session = store.selected {
            let zoomed = session.zoomedPaneID.flatMap { id in session.panes.first { $0.id == id } }
            shown = zoomed.map { [$0] } ?? session.panes
        } else {
            shown = []
        }
        let shownIDs = Set(shown.map(\.id))
        for pane in visiblePanes where !shownIDs.contains(pane.id) { Theme.setVisible(false, pane.terminal) }
        // Also covers turning GPU rendering off: visible panes go to Core Text.
        for pane in shown { Theme.setVisible(true, pane.terminal) }
        visiblePanes = shown
    }

    func focusSelectedPane() {
        guard !showsOverview, !showsReview, let pane = store.selected?.focusedPane,
              let window = view.window, pane.terminal.window === window else { return }
        if window.firstResponder !== pane.terminal { window.makeFirstResponder(pane.terminal) }
    }

    func updateDimming() {
        guard let session = store.selected else { return }
        let several = session.panes.count > 1 && session.zoomedPaneID == nil
        for pane in session.panes {
            pane.host.isDimmed = several && pane.id != session.focusedPaneID
        }
    }

    private func build(_ node: PaneNode) -> NSView {
        switch node {
        case .pane(let pane):
            pane.host.removeFromSuperview()
            pane.host.translatesAutoresizingMaskIntoConstraints = true
            pane.host.autoresizingMask = [.width, .height]
            return pane.host
        case .split(let axis, let children):
            let split = EvenSplitView()
            split.isVertical = axis == .horizontal
            split.dividerStyle = .thin
            for child in children {
                let view = build(child)
                split.addArrangedSubview(view)
            }
            return split
        }
    }
}

/// A split view that shares space evenly the first time it is laid out.
final class EvenSplitView: NSSplitView {
    private var didEqualise = false

    override var dividerColor: NSColor { NSColor(white: 1, alpha: 0.08) }

    override func layout() {
        super.layout()
        guard !didEqualise, arrangedSubviews.count > 1 else { return }
        let total = isVertical ? bounds.width : bounds.height
        guard total > 0 else { return }
        didEqualise = true
        let n = CGFloat(arrangedSubviews.count)
        let each = (total - dividerThickness * (n - 1)) / n
        for i in 0..<(arrangedSubviews.count - 1) {
            setPosition(each * CGFloat(i + 1) + dividerThickness * CGFloat(i), ofDividerAt: i)
        }
    }
}
