import AppKit

/// The main window. Double-clicking empty title-bar space makes the window
/// fill the current screen (menu bar and Dock stay); double-clicking again
/// restores its size. macOS full screen stays on View ▸ Enter Full Screen.
final class RelayWindow: NSWindow {
    /// The frame to go back to after filling the screen.
    private var frameBeforeFill: NSRect?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, isInTitleBarSpace(event.locationInWindow) {
            toggleFillScreen()
            return
        }
        super.sendEvent(event)
    }

    var fillsScreen: Bool {
        guard let visible = screen?.visibleFrame else { return false }
        return frame.insetBy(dx: -2, dy: -2).contains(visible) && visible.insetBy(dx: -2, dy: -2).contains(frame)
    }

    /// Fills the current screen's visible area, or restores the old size.
    func toggleFillScreen() {
        guard !styleMask.contains(.fullScreen), let visible = screen?.visibleFrame else { return }
        if fillsScreen {
            // Back to the old size; with none saved, a centred 70% window.
            let restored = frameBeforeFill ?? NSRect(x: visible.midX - visible.width * 0.35,
                                                     y: visible.midY - visible.height * 0.35,
                                                     width: visible.width * 0.7, height: visible.height * 0.7)
            setFrame(restored, display: true, animate: true)
            frameBeforeFill = nil
        } else {
            frameBeforeFill = frame
            setFrame(visible, display: true, animate: true)
        }
    }

    /// Fills the screen (no toggle), used when opening a session this way.
    func fillScreen() {
        guard !styleMask.contains(.fullScreen), !fillsScreen, let visible = screen?.visibleFrame else { return }
        frameBeforeFill = frame
        setFrame(visible, display: true, animate: true)
    }

    /// True for the title bar / toolbar strip, but not over its buttons.
    private func isInTitleBarSpace(_ point: NSPoint) -> Bool {
        guard point.y >= contentLayoutRect.maxY, let frameView = contentView?.superview else { return false }
        var view = frameView.hitTest(frameView.convert(point, from: nil))
        while let current = view {
            if current is NSControl { return false }
            view = current.superview
        }
        return true
    }
}
