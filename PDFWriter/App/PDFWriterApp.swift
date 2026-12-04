import AppKit

/// Program entry point.
///
/// The app uses the AppKit lifecycle (NSApplication + NSDocument) rather than a SwiftUI `App`,
/// because NSDocument supplies open/save/revert, unsaved-change prompts and per-document undo
/// for free. SwiftUI is used for the views hosted inside each document window.
@main
enum PDFWriterApp {
    /// Held for the lifetime of the process; `NSApplication.delegate` is a weak reference.
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}
