import AppKit

/// Builds the menu bar in code. (There is no storyboard or XIB in this project.)
///
/// Most items use a `nil` target, which means "send the action to whichever object in the
/// responder chain implements it" — the focused view, then the window, then the document.
/// That is how Save, Undo and friends reach the right document without any wiring here.
enum MainMenu {
    static let appName = "PDF Writer"

    static func build(appDelegate: AppDelegate) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenuItem(appMenu(target: appDelegate)))
        main.addItem(submenuItem(fileMenu()))
        main.addItem(submenuItem(editMenu()))
        main.addItem(submenuItem(insertMenu()))
        main.addItem(submenuItem(toolsMenu(target: appDelegate)))
        main.addItem(submenuItem(viewMenu()))

        let window = windowMenu()
        main.addItem(submenuItem(window))
        NSApp.windowsMenu = window
        return main
    }

    // MARK: Menus

    private static func appMenu(target: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: appName)
        menu.addItem(item("About \(appName)", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        menu.addItem(.separator())
        let settings = item("Settings…", #selector(AppDelegate.showSettings(_:)), key: ",")
        settings.target = target
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(item("Hide \(appName)", #selector(NSApplication.hide(_:)), key: "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), key: "h",
                          modifiers: [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit \(appName)", #selector(NSApplication.terminate(_:)), key: "q"))
        return menu
    }

    private static func fileMenu() -> NSMenu {
        let menu = NSMenu(title: "File")
        // ⌘N is New Page (Insert menu), the more frequent action, so a new document is ⇧⌘N.
        menu.addItem(item("New PDF Window", #selector(NSDocumentController.newDocument(_:)), key: "n",
                          modifiers: [.command, .shift]))
        menu.addItem(item("Open…", #selector(NSDocumentController.openDocument(_:)), key: "o"))

        // AppKit fills this submenu with recent files automatically: it recognises the menu
        // that contains the "Clear Menu" (clearRecentDocuments:) item.
        let recent = NSMenu(title: "Open Recent")
        recent.addItem(item("Clear Menu", #selector(NSDocumentController.clearRecentDocuments(_:))))
        menu.addItem(submenuItem(recent))

        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(NSWindow.performClose(_:)), key: "w"))
        menu.addItem(item("Save…", #selector(NSDocument.save(_:)), key: "s"))
        menu.addItem(item("Save As…", #selector(NSDocument.saveAs(_:)), key: "s",
                          modifiers: [.command, .shift]))
        menu.addItem(item("Revert to Saved", #selector(NSDocument.revertToSaved(_:))))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // NSWindow implements undo:/redo: using the document's undo manager and rewrites these
        // titles to e.g. "Undo Pen Stroke".
        menu.addItem(item("Undo", Selector(("undo:")), key: "z"))
        menu.addItem(item("Redo", Selector(("redo:")), key: "z", modifiers: [.command, .shift]))
        menu.addItem(.separator())
        // The window decides what these act on: text being typed, a lasso or Move selection,
        // or text selected in the PDF.
        menu.addItem(item("Cut", #selector(DocumentWindowController.performCut(_:)), key: "x"))
        menu.addItem(item("Copy", #selector(DocumentWindowController.performCopy(_:)), key: "c"))
        menu.addItem(item("Paste", #selector(DocumentWindowController.performPaste(_:)), key: "v"))
        menu.addItem(item("Select All", #selector(NSResponder.selectAll(_:)), key: "a"))
        menu.addItem(.separator())
        // No shortcut here on purpose: a menu shortcut on the Delete key would also swallow
        // Delete while typing a file name in the Save panel. The canvas handles the key itself.
        menu.addItem(item("Delete Selected Stroke or Shape", #selector(DocumentWindowController.deleteSelection(_:))))
        // Both are switched off while text is being typed or a panel is open, where ⌘E and
        // ⌘⌫ already mean something (⌘⌫ deletes to the start of the line).
        // Shift+E with no ⌘. A capital letter as the key means "with Shift"; the empty modifier
        // list means no ⌘. It is switched off while typing, so a capital E can still be typed.
        menu.addItem(item("Clear Page", #selector(DocumentWindowController.clearPage(_:)), key: "E", modifiers: []))
        menu.addItem(item("Delete Page", #selector(DocumentWindowController.deleteCurrentPage(_:)), key: "\u{8}"))
        return menu
    }

    private static func insertMenu() -> NSMenu {
        let menu = NSMenu(title: "Insert")
        menu.addItem(item("New Page", #selector(DocumentWindowController.insertNewPage(_:)), key: "n"))
        menu.addItem(.separator())
        for (index, kind) in ShapeKind.allCases.enumerated() {
            let entry = item(kind.title, #selector(DocumentWindowController.insertShape(_:)))
            entry.tag = index
            menu.addItem(entry)
        }
        return menu
    }

    private static func toolsMenu(target: AppDelegate) -> NSMenu {
        let menu = NSMenu(title: "Tools")
        for (index, tool) in Tool.allCases.enumerated() {
            let entry = item(tool.title, #selector(AppDelegate.selectTool(_:)), key: "\(index + 1)")
            entry.target = target
            entry.tag = index
            menu.addItem(entry)
        }
        menu.addItem(.separator())
        // These reach the window through the responder chain and are enabled only while a
        // text box is being typed in.
        menu.addItem(item("Bulleted List", #selector(DocumentWindowController.toggleBulletList(_:)), key: "8",
                          modifiers: [.command, .shift]))
        menu.addItem(item("Numbered List", #selector(DocumentWindowController.toggleNumberedList(_:)), key: "7",
                          modifiers: [.command, .shift]))
        menu.addItem(.separator())
        let ruler = item("Ruler", #selector(AppDelegate.toggleRuler(_:)), key: "r")
        ruler.target = target
        menu.addItem(ruler)
        let straight = item("Straight-Line Mode", #selector(AppDelegate.toggleStraightLineMode(_:)), key: "l")
        straight.target = target
        menu.addItem(straight)
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Actual Size", #selector(DocumentWindowController.zoomToActualSize(_:)), key: "0"))
        menu.addItem(item("Zoom to Fit", #selector(DocumentWindowController.zoomToFit(_:)), key: "9"))
        menu.addItem(item("Zoom In", #selector(DocumentWindowController.zoomIn(_:)), key: "+"))
        menu.addItem(item("Zoom Out", #selector(DocumentWindowController.zoomOut(_:)), key: "-"))
        menu.addItem(.separator())
        menu.addItem(item("Previous Page", #selector(DocumentWindowController.goToPreviousPage(_:)), key: "[",
                          modifiers: [.command]))
        menu.addItem(item("Next Page", #selector(DocumentWindowController.goToNextPage(_:)), key: "]",
                          modifiers: [.command]))
        menu.addItem(.separator())
        menu.addItem(item("Show Page Sidebar", #selector(DocumentWindowController.togglePageSidebar(_:)), key: "s",
                          modifiers: [.command, .option]))
        // The standard full-screen command. `DocumentWindow` answers it with this app's own
        // full-screen mode and renames the item to "Exit Full Screen" while it is on.
        menu.addItem(item("Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), key: "f",
                          modifiers: [.command, .control]))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), key: "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }

    // MARK: Helpers

    private static func item(_ title: String,
                             _ action: Selector,
                             key: String = "",
                             modifiers: NSEvent.ModifierFlags = [.command]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        return item
    }

    private static func submenuItem(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }
}
