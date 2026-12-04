import AppKit

/// The window of one document. It differs from a plain window only in how it handles
/// full-screen mode.
///
/// The app does not use macOS's built-in full-screen mode. In that mode, moving the pointer to
/// the top of the screen slides the menu bar and title bar down over the window, which would
/// cover the annotation toolbar exactly when the pen reaches for it. Instead the window itself
/// is stretched over the whole screen with its frame removed, and the menu bar and Dock are
/// hidden outright (see `DocumentWindowController`). The toolbar is then never covered.
final class DocumentWindow: NSWindow {
    /// True while the window fills the screen.
    var isCustomFullScreen = false
    /// Switches full-screen mode on or off. Set by the window controller.
    var fullScreenToggle: (() -> Void)?

    // A window without a title bar refuses keyboard focus unless told otherwise.
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    /// Every standard route into full-screen (the View menu item, ⌃⌘F, the green button)
    /// ends up here, so they all use this app's mode.
    override func toggleFullScreen(_ sender: Any?) {
        if let fullScreenToggle {
            fullScreenToggle()
        } else {
            super.toggleFullScreen(sender)
        }
    }

    /// macOS normally nudges a window so it stays clear of the menu bar. In full-screen the
    /// window is meant to cover the whole screen, so the frame is left exactly as asked.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        isCustomFullScreen ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleFullScreen(_:)) {
            menuItem.title = isCustomFullScreen ? "Exit Full Screen" : "Enter Full Screen"
            return true
        }
        return super.validateMenuItem(menuItem)
    }

    /// Esc, when nothing nearer the keyboard focus has used it, leaves full-screen.
    override func cancelOperation(_ sender: Any?) {
        if isCustomFullScreen {
            fullScreenToggle?()
        }
    }
}
