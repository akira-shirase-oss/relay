import AppKit

/// The main window. Double-clicking empty title-bar space toggles full
/// screen (instead of macOS's default zoom), so a session can take the whole
/// display in one gesture.
final class RelayWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, event.clickCount == 2, isInTitleBarSpace(event.locationInWindow) {
            toggleFullScreen(nil)
            return
        }
        super.sendEvent(event)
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
