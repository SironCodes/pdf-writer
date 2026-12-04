import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var isOpenPanelVisible = false

    // MARK: Launch

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Each document has its own window. Merging windows into tabs would put a tab bar in
        // the title bar, which this app's full-screen mode removes.
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApp.mainMenu = MainMenu.build(appDelegate: self)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A tablet reports far more points per second than a mouse. By default AppKit merges
        // ("coalesces") them, which makes fast handwriting look angular. Turn that off.
        NSEvent.isMouseCoalescingEnabled = false
        TabletMonitor.shared.start()
        AutosaveScheduler.shared.start()
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
        true
    }

    // MARK: No untitled documents

    // The app only opens existing files. When AppKit would normally create a blank "Untitled"
    // document (launch with no file, or clicking the Dock icon with no windows), show the
    // Open panel instead.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        guard !isOpenPanelVisible else { return true }
        isOpenPanelVisible = true
        let controller = NSDocumentController.shared
        controller.beginOpenPanel { [weak self] urls in
            self?.isOpenPanelVisible = false
            for url in urls ?? [] {
                controller.openDocument(withContentsOf: url, display: true) { _, _, error in
                    if let error {
                        controller.presentError(error)
                    }
                }
            }
        }
        return true
    }

    // MARK: Settings

    @objc func showSettings(_ sender: Any?) {
        SettingsWindowController.shared.show()
    }

    // MARK: Tools menu

    /// Action for the Tools menu. The menu item's `tag` is the index into `Tool.allCases`.
    @objc func selectTool(_ sender: NSMenuItem) {
        guard Tool.allCases.indices.contains(sender.tag) else { return }
        ToolState.shared.selectedTool = Tool.allCases[sender.tag]
    }

    @objc func toggleRuler(_ sender: Any?) {
        ToolState.shared.isRulerVisible.toggle()
    }

    @objc func toggleStraightLineMode(_ sender: Any?) {
        AppSettings.shared.straightLineMode.toggle()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(selectTool(_:)):
            let isSelected = Tool.allCases.indices.contains(menuItem.tag)
                && Tool.allCases[menuItem.tag] == ToolState.shared.selectedTool
            menuItem.state = isSelected ? .on : .off
        case #selector(toggleRuler(_:)):
            menuItem.state = ToolState.shared.isRulerVisible ? .on : .off
        case #selector(toggleStraightLineMode(_:)):
            menuItem.state = AppSettings.shared.straightLineMode ? .on : .off
        default:
            break
        }
        return true
    }
}
