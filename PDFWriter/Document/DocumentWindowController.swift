import AppKit
import SwiftUI

/// Owns one document window: an AppKit window whose content is a SwiftUI view (toolbar on top,
/// PDF canvas below).
final class DocumentWindowController: NSWindowController {
    let canvas: CanvasController

    /// True while the window fills the screen.
    private(set) var isFullScreen = false
    /// The window's frame and style before it went full-screen, to put back afterwards.
    private var windowedFrame = NSRect.zero
    private var windowedStyleMask: NSWindow.StyleMask = []

    init(document: PDFWriterDocument) {
        canvas = CanvasController(document: document)

        let window = DocumentWindow(contentRect: NSRect(x: 0, y: 0, width: 1160, height: 820),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.minSize = NSSize(width: 1150, height: 460)

        let hostingView = NSHostingView(rootView: DocumentRootView(canvas: canvas, tools: .shared))
        // Do not let SwiftUI's preferred sizes constrain how the window can be resized.
        hostingView.sizingOptions = []
        window.contentView = hostingView
        // Keyboard focus goes to the PDF view so arrow keys and Page Up/Down scroll it.
        window.initialFirstResponder = canvas.pdfView
        window.center()

        super.init(window: window)
        shouldCascadeWindows = true

        window.fullScreenToggle = { [weak self] in self?.toggleFullScreen() }
        canvas.fullScreenToggle = { [weak self] in self?.toggleFullScreen() }

        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification] {
            center.addObserver(self, selector: #selector(mainWindowChanged(_:)), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(windowWillClose(_:)),
                           name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(screensChanged(_:)),
                           name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DocumentWindowController is created in code, not from a storyboard or XIB.")
    }

    // MARK: Full-screen mode

    func toggleFullScreen() {
        if isFullScreen {
            exitFullScreen()
        } else {
            enterFullScreen()
        }
    }

    private func enterFullScreen() {
        guard !isFullScreen, let window = window as? DocumentWindow,
              let screen = window.screen ?? NSScreen.main
        else { return }

        // Changing a window's frame style can drop its keyboard focus; remember where it was
        // (a text box being typed in, for example) and give it back afterwards.
        let focused = window.firstResponder as? NSView
        windowedFrame = window.frame
        windowedStyleMask = window.styleMask

        isFullScreen = true
        window.isCustomFullScreen = true
        window.styleMask = [.borderless]     // no title bar, no buttons, no border
        window.hasShadow = false
        window.setFrame(screen.frame, display: true)
        window.contentView?.layoutSubtreeIfNeeded()

        canvas.setFullScreen(true, topInset: screen.safeAreaInsets.top)
        Self.refreshPresentationOptions()
        restoreFocus(to: focused, in: window)
        // Come to the front only when the app is the one being used.
        if window.isVisible && NSApp.isActive {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func exitFullScreen() {
        guard isFullScreen, let window = window as? DocumentWindow else { return }
        let focused = window.firstResponder as? NSView

        isFullScreen = false
        window.isCustomFullScreen = false
        window.styleMask = windowedStyleMask
        window.hasShadow = true
        window.setFrame(windowedFrame, display: true)
        synchronizeWindowTitleWithDocumentName()
        window.contentView?.layoutSubtreeIfNeeded()

        canvas.setFullScreen(false, topInset: 0)
        Self.refreshPresentationOptions()
        restoreFocus(to: focused, in: window)
    }

    private func restoreFocus(to view: NSView?, in window: NSWindow) {
        if let view, view.window === window, view !== window.contentView {
            window.makeFirstResponder(view)
        } else {
            window.makeFirstResponder(canvas.pdfView)
        }
    }

    /// Hides the menu bar and Dock while a full-screen document is the one in use, and shows
    /// them again otherwise. Hidden outright rather than set to appear on hover: a menu bar
    /// that slides down would cover the toolbar.
    static func refreshPresentationOptions() {
        let controllers = NSApp.windows.compactMap { $0.windowController as? DocumentWindowController }
        let hide: Bool
        if let main = NSApp.mainWindow?.windowController as? DocumentWindowController {
            hide = main.isFullScreen
        } else {
            // Settings or a panel is in front: keep things as the documents behind it need.
            hide = controllers.contains { $0.isFullScreen && $0.window?.isVisible == true }
        }
        let options: NSApplication.PresentationOptions = hide ? [.hideDock, .hideMenuBar] : []
        if NSApp.presentationOptions != options {
            NSApp.presentationOptions = options
        }
    }

    @objc private func mainWindowChanged(_ notification: Notification) {
        // The app's main window is updated just after this notification.
        DispatchQueue.main.async { Self.refreshPresentationOptions() }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        isFullScreen = false
        DispatchQueue.main.async { Self.refreshPresentationOptions() }
    }

    /// A display was unplugged or its resolution changed: keep covering the whole screen.
    @objc private func screensChanged(_ notification: Notification) {
        guard isFullScreen, let window, let screen = window.screen ?? NSScreen.main else { return }
        window.setFrame(screen.frame, display: true)
        canvas.setFullScreen(true, topInset: screen.safeAreaInsets.top)
    }

    // MARK: View menu actions (reached through the responder chain)

    @objc func zoomIn(_ sender: Any?) { canvas.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { canvas.zoomOut() }
    @objc func zoomToFit(_ sender: Any?) { canvas.zoomToFit() }
    @objc func zoomToActualSize(_ sender: Any?) { canvas.zoomToActualSize() }
    @objc func goToNextPage(_ sender: Any?) { canvas.goToNextPage() }
    @objc func goToPreviousPage(_ sender: Any?) { canvas.goToPreviousPage() }

    // MARK: Insert and Edit menu actions

    @objc func insertNewPage(_ sender: Any?) { canvas.insertBlankPage() }

    /// The menu item's `tag` is the index into `ShapeKind.allCases`.
    @objc func insertShape(_ sender: NSMenuItem) {
        guard ShapeKind.allCases.indices.contains(sender.tag) else { return }
        canvas.insertShape(ShapeKind.allCases[sender.tag])
    }

    @objc func deleteSelection(_ sender: Any?) { canvas.deleteSelection() }

    @objc func toggleBulletList(_ sender: Any?) { canvas.toggleList(.bullet) }
    @objc func toggleNumberedList(_ sender: Any?) { canvas.toggleList(.numbered) }

    // MARK: Cut, copy and paste

    /// Text being edited anywhere in the app (a text box, or a file name in the Save panel).
    private var activeTextEditor: NSText? {
        NSApp.keyWindow?.firstResponder as? NSText
    }

    /// True when page shortcuts are safe: nothing is being typed and no panel is open.
    private var isPageInFocus: Bool {
        activeTextEditor == nil && window?.attachedSheet == nil && NSApp.keyWindow === window
    }

    @objc func performCut(_ sender: Any?) {
        if let text = activeTextEditor { text.cut(sender) } else { canvas.cutSelection() }
    }

    @objc func performCopy(_ sender: Any?) {
        if let text = activeTextEditor {
            text.copy(sender)
        } else if !canvas.copySelection() {
            canvas.pdfView.copy(sender)     // text selected in the PDF itself
        }
    }

    @objc func performPaste(_ sender: Any?) {
        if let text = activeTextEditor { text.paste(sender) } else { canvas.paste() }
    }

    @objc func clearPage(_ sender: Any?) { canvas.clearCurrentPage() }
    @objc func deleteCurrentPage(_ sender: Any?) { canvas.deleteCurrentPage() }
    @objc func togglePageSidebar(_ sender: Any?) { canvas.toggleSidebar() }
}

extension DocumentWindowController: NSMenuItemValidation {
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(goToNextPage(_:)):
            return canvas.canGoToNextPage
        case #selector(goToPreviousPage(_:)):
            return canvas.canGoToPreviousPage
        case #selector(deleteSelection(_:)):
            return canvas.hasSelection
        case #selector(toggleBulletList(_:)), #selector(toggleNumberedList(_:)):
            return canvas.isEditingText
        case #selector(deleteCurrentPage(_:)):
            return canvas.pageCount > 1 && isPageInFocus
        case #selector(clearPage(_:)):
            return isPageInFocus
        case #selector(performCut(_:)):
            return activeTextEditor != nil || canvas.hasSelection
        case #selector(performCopy(_:)):
            return activeTextEditor != nil || canvas.hasSelection || canvas.pdfView.currentSelection != nil
        case #selector(performPaste(_:)):
            return activeTextEditor != nil || canvas.canPaste
        case #selector(togglePageSidebar(_:)):
            menuItem.title = canvas.isSidebarVisible ? "Hide Page Sidebar" : "Show Page Sidebar"
            return !canvas.isFullScreen
        default:
            return true
        }
    }
}
