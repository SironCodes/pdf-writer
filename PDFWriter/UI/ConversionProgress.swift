import AppKit

/// A small floating panel shown while LibreOffice converts a Word document, which can take
/// several seconds. Without it the app would appear to ignore the Open command.
///
/// Conversion runs on a background thread; these methods may be called from any thread.
enum ConversionProgress {
    private static var panel: NSPanel?
    private static var activeCount = 0

    static func show(fileName: String) {
        DispatchQueue.main.async {
            activeCount += 1
            guard panel == nil else { return }

            let spinner = NSProgressIndicator()
            spinner.style = .spinning
            spinner.controlSize = .small
            spinner.startAnimation(nil)

            let label = NSTextField(labelWithString: "Converting “\(fileName)” with LibreOffice…")
            label.lineBreakMode = .byTruncatingMiddle

            let stack = NSStackView(views: [spinner, label])
            stack.orientation = .horizontal
            stack.spacing = 10
            stack.edgeInsets = NSEdgeInsets(top: 16, left: 18, bottom: 16, right: 18)

            let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 56),
                                 styleMask: [.titled, .utilityWindow],
                                 backing: .buffered,
                                 defer: false)
            window.title = "Opening Word Document"
            window.contentView = stack
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.center()
            window.orderFront(nil)
            panel = window
        }
    }

    static func hide() {
        DispatchQueue.main.async {
            activeCount = max(activeCount - 1, 0)
            guard activeCount == 0 else { return }
            panel?.close()
            panel = nil
        }
    }
}
