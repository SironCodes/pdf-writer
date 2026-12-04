import AppKit
import Combine
import PDFKit

/// Connects one document to its on-screen canvas (the PDF view plus the drawing overlay) and
/// publishes the state the toolbar displays: page number, zoom, and whether undo/redo are possible.
final class CanvasController: NSObject, ObservableObject {
    private(set) weak var document: PDFWriterDocument?

    let pdfView = CanvasPDFView()
    let overlay = DrawingOverlayView()
    /// The view placed in the window: the PDF view with the overlay on top.
    let containerView = NSView()

    @Published private(set) var pageIndex = 0
    @Published private(set) var pageCount = 0
    @Published private(set) var zoomPercent = 100
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false
    /// True while a stroke or shape is picked with the Move tool.
    @Published private(set) var hasSelection = false
    /// True while a text box is being typed in.
    @Published private(set) var isEditingText = false

    private var toolObserver: AnyCancellable?
    /// Where the view was scrolled to just before pages were replaced: page number and the
    /// point on that page shown at the top-left of the view.
    private var positionBeforePageReplacement: (pageIndex: Int, point: CGPoint)?
    private weak var observedClipView: NSView?

    /// Every page in order, for the sidebar.
    @Published private(set) var pages: [PDFPage] = []
    /// Goes up whenever page pictures in the sidebar may be out of date.
    @Published private(set) var thumbnailRevision = 0
    /// Whether the page sidebar is shown (it is always hidden in full-screen mode).
    @Published var isSidebarVisible = UserDefaults.standard.bool(forKey: "sidebarVisible") {
        didSet { UserDefaults.standard.set(isSidebarVisible, forKey: "sidebarVisible") }
    }
    private var thumbnailRefresh: DispatchWorkItem?

    /// True while the window fills the screen and shows one fitted page on a dark background.
    @Published private(set) var isFullScreen = false
    /// Height of the camera housing ("notch") on screens that have one; the toolbar starts
    /// below it in full-screen mode.
    @Published private(set) var fullScreenTopInset: CGFloat = 0
    /// Switches full-screen mode on or off. Set by the window controller, which owns the window.
    var fullScreenToggle: (() -> Void)?

    /// In full-screen mode: true while the page is kept fitted to the screen, false once the
    /// user has zoomed in or out by hand.
    private(set) var isFittingPage = false
    private var isApplyingFit = false
    /// How the PDF view was set up before full-screen mode, to put back afterwards.
    private var windowedDisplay: (mode: PDFDisplayMode, pageBreaks: Bool, autoScales: Bool,
                                  scale: CGFloat, background: NSColor)?

    /// Space left around the fitted page, in screen points.
    private static let fullScreenMargin: CGFloat = 10

    init(document: PDFWriterDocument) {
        self.document = document
        super.init()

        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.autoScales = true
        pdfView.backgroundColor = .underPageBackgroundColor
        pdfView.document = document.pdfDocument

        overlay.canvas = self
        pdfView.keyHandler = { [weak self] event in self?.handleKey(event) ?? false }

        for view in [pdfView, overlay] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            containerView.addSubview(view)   // added in order, so the overlay ends up in front
            NSLayoutConstraint.activate([
                view.leadingAnchor.constraint(equalTo: containerView.leadingAnchor),
                view.trailingAnchor.constraint(equalTo: containerView.trailingAnchor),
                view.topAnchor.constraint(equalTo: containerView.topAnchor),
                view.bottomAnchor.constraint(equalTo: containerView.bottomAnchor),
            ])
        }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(viewStateChanged(_:)), name: .PDFViewPageChanged, object: pdfView)
        center.addObserver(self, selector: #selector(viewStateChanged(_:)), name: .PDFViewScaleChanged, object: pdfView)
        center.addObserver(self, selector: #selector(annotationsChanged(_:)), name: .documentAnnotationsDidChange, object: document)
        center.addObserver(self, selector: #selector(documentReloaded(_:)), name: .documentDidReload, object: document)
        center.addObserver(self, selector: #selector(pagesWillBeReplaced(_:)), name: .documentWillReplacePages, object: document)
        center.addObserver(self, selector: #selector(pagesWereReplaced(_:)), name: .documentDidReplacePages, object: document)

        if let undoManager = document.undoManager {
            for name in [Notification.Name.NSUndoManagerDidCloseUndoGroup,
                         .NSUndoManagerDidUndoChange,
                         .NSUndoManagerDidRedoChange] {
                center.addObserver(self, selector: #selector(undoStateChanged(_:)), name: name, object: undoManager)
            }
        }

        // Update cursors after the tool changes. `objectWillChange` fires just before the change,
        // so hop to the next run-loop turn to read the new value.
        toolObserver = ToolState.shared.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateCursor()
                self?.overlay.toolStateDidChange()
            }

        updateCursor()
        refreshPages()
        refreshViewState()
    }

    /// The ruler and the selection frame are drawn in window coordinates, so they must be
    /// redrawn whenever the page scrolls underneath them. PDFKit scrolls with an ordinary
    /// scroll view; its "clip view" announces every scroll once asked to.
    private func observeScrollingIfPossible() {
        guard let clipView = pdfView.documentView?.enclosingScrollView?.contentView,
              clipView !== observedClipView
        else { return }
        // PDFKit may build a new scroll view when its display mode changes (as it does for
        // full-screen), so follow whichever one is current.
        if let old = observedClipView {
            NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: old)
        }
        clipView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(viewScrolled(_:)),
                                               name: NSView.boundsDidChangeNotification, object: clipView)
        observedClipView = clipView
    }

    @objc private func viewScrolled(_ notification: Notification) {
        overlay.viewGeometryDidChange()
    }

    // MARK: Commands

    /// While a text box is being typed in, Undo and Redo act on the typing.
    func undo() {
        if let editor = overlay.textEditor { editor.undo() } else { document?.undoManager?.undo() }
    }

    func redo() {
        if let editor = overlay.textEditor { editor.redo() } else { document?.undoManager?.redo() }
    }

    /// Called by the overlay when a text box opens or closes.
    func textEditingDidChange() {
        let editing = overlay.isEditingText
        if isEditingText != editing { isEditingText = editing }
        refreshUndoState()
    }

    /// Turns whatever is still being typed into a real annotation. Called before saving.
    func commitPendingEdits() {
        overlay.commitTextEditing()
    }

    func toggleList(_ style: ListStyle) {
        overlay.toggleList(style)
    }

    private var didReportRotatedPage = false

    /// Explains, once per window, why the Text tool does nothing on a rotated page.
    func reportTextUnavailableOnRotatedPage() {
        guard !didReportRotatedPage, let window = pdfView.window else {
            NSSound.beep()
            return
        }
        didReportRotatedPage = true
        let alert = NSAlert()
        alert.messageText = "Text and pictures are not available on this page"
        alert.informativeText = """
            This page is stored turned on its side (common for scans), so typed text would come \
            out sideways, and so would a pasted picture. The pen, highlighter, shapes and the \
            other tools all work here.
            """
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window)
    }

    func zoomIn() { pdfView.zoomIn(nil) }
    func zoomOut() { pdfView.zoomOut(nil) }
    func zoomToActualSize() { pdfView.scaleFactor = 1 }

    /// In a window: fits the page width and keeps it fitted as the window resizes.
    /// In full-screen: fits the whole page again after zooming.
    func zoomToFit() {
        if isFullScreen {
            isFittingPage = true
            fitPageToScreen()
        } else {
            pdfView.autoScales = true
        }
    }

    // MARK: Full-screen mode

    func toggleFullScreen() { fullScreenToggle?() }

    /// Switches the PDF view between its normal scrolling layout and the full-screen layout:
    /// one whole page at a time, fitted to the screen, on a dark background.
    func setFullScreen(_ on: Bool, topInset: CGFloat) {
        if fullScreenTopInset != topInset { fullScreenTopInset = topInset }
        guard on != isFullScreen else {
            if on { fitPageToScreen() }
            return
        }
        let page = pdfView.currentPage

        if on {
            windowedDisplay = (pdfView.displayMode, pdfView.displaysPageBreaks, pdfView.autoScales,
                               pdfView.scaleFactor, pdfView.backgroundColor)
            isFullScreen = true
            isFittingPage = true
            pdfView.autoScales = false
            pdfView.displayMode = .singlePage
            // Page breaks add a margin round the page; without them the page can be larger.
            pdfView.displaysPageBreaks = false
            pdfView.backgroundColor = NSColor(white: 0.08, alpha: 1)
        } else {
            isFullScreen = false
            isFittingPage = false
            if let saved = windowedDisplay {
                pdfView.displayMode = saved.mode
                pdfView.displaysPageBreaks = saved.pageBreaks
                pdfView.backgroundColor = saved.background
                if saved.autoScales {
                    pdfView.autoScales = true
                } else {
                    pdfView.scaleFactor = saved.scale
                }
            }
            windowedDisplay = nil
        }

        pdfView.layoutDocumentView()
        if let page { pdfView.go(to: page) }
        fitPageToScreen()
        refreshViewState()
        overlay.viewGeometryDidChange()
        // PDFKit finishes rearranging its pages a moment later; fit and redraw once more then.
        DispatchQueue.main.async { [weak self] in
            self?.fitPageToScreen()
            self?.refreshViewState()
            self?.overlay.viewGeometryDidChange()
        }
    }

    /// Called when the canvas has been given a new size.
    func viewDidLayout() {
        fitPageToScreen()
    }

    /// Scales the current page so that all of it is visible. Pages can differ in size, so this
    /// runs again whenever the page changes.
    private func fitPageToScreen() {
        guard isFullScreen, isFittingPage, let page = pdfView.currentPage else { return }
        var size = page.bounds(for: pdfView.displayBox).size
        if page.rotation % 180 != 0 {
            size = CGSize(width: size.height, height: size.width)   // stored on its side
        }
        let room = CGSize(width: pdfView.bounds.width - 2 * Self.fullScreenMargin,
                          height: pdfView.bounds.height - 2 * Self.fullScreenMargin)
        guard size.width > 0, size.height > 0, room.width > 0, room.height > 0 else { return }

        let scale = min(room.width / size.width, room.height / size.height)
        guard abs(pdfView.scaleFactor - scale) > 0.0005 else { return }
        isApplyingFit = true
        pdfView.minScaleFactor = min(pdfView.minScaleFactor, scale)
        pdfView.maxScaleFactor = max(pdfView.maxScaleFactor, scale)
        pdfView.scaleFactor = scale
        isApplyingFit = false
    }

    var canGoToNextPage: Bool { pdfView.canGoToNextPage }
    var canGoToPreviousPage: Bool { pdfView.canGoToPreviousPage }
    func goToNextPage() { pdfView.goToNextPage(nil) }
    func goToPreviousPage() { pdfView.goToPreviousPage(nil) }

    /// Adds a blank page after the one being viewed and shows it.
    func insertBlankPage() {
        guard let page = pdfView.currentPage else { return }
        insertBlankPage(after: page)
    }

    func insertBlankPage(after page: PDFPage) {
        commitPendingEdits()
        document?.insertBlankPage(after: page)
    }

    func go(to page: PDFPage) {
        guard page.document != nil, pdfView.currentPage !== page else { return }
        pdfView.go(to: page)
    }

    func deletePage(_ page: PDFPage) {
        overlay.clearSelection()
        document?.deletePage(page)
    }

    func deleteCurrentPage() {
        if let page = pdfView.currentPage { deletePage(page) }
    }

    /// Called by the sidebar when a page is dragged. `destination` is the gap the page was
    /// dropped into, counted in the list as it was before the drag.
    func movePages(from source: IndexSet, to destination: Int) {
        guard let index = source.first, pages.indices.contains(index) else { return }
        overlay.clearSelection()
        // Taking the page out first shifts every later gap down by one.
        document?.movePage(pages[index], to: destination > index ? destination - 1 : destination)
    }

    /// Gives every page of the document the chosen shape (undoable).
    func applyPageFormat(_ format: PageFormat) {
        overlay.clearSelection()
        document?.applyPageFormat(format)
    }

    /// Asks for a custom ratio, adds it to the list, and makes it the shape of new pages.
    func addCustomPageFormat() {
        guard let window = pdfView.window else { return }
        let alert = NSAlert()
        alert.messageText = "Add a page shape"
        alert.informativeText = "Enter the shape as width to height, for example 16 and 9, or 5 and 7. It is added to the list and used for new pages."
        let width = NSTextField(string: "16"), height = NSTextField(string: "9")
        for field in [width, height] {
            field.alignment = .right
            field.widthAnchor.constraint(equalToConstant: 70).isActive = true
        }
        let row = NSStackView(views: [NSTextField(labelWithString: "Width"), width,
                                      NSTextField(labelWithString: ":  Height"), height])
        row.orientation = .horizontal
        row.spacing = 6
        row.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
        alert.accessoryView = row
        alert.addButton(withTitle: "Add")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = width
        alert.beginSheetModal(for: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            let settings = AppSettings.shared
            // Accept a comma as the decimal mark as well as a point.
            func number(_ field: NSTextField) -> Double {
                Double(field.stringValue.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) ?? 0
            }
            if let format = settings.addCustomPageFormat(width: number(width), height: number(height)) {
                settings.newPageFormatID = format.id
            } else {
                NSSound.beep()
            }
        }
    }

    /// Removes everything drawn on the page being viewed (undoable).
    func clearCurrentPage() {
        guard let page = pdfView.currentPage else { return }
        commitPendingEdits()
        overlay.clearSelection()
        document?.clearPage(page)
    }

    func toggleSidebar() { isSidebarVisible.toggle() }

    private func refreshPages() {
        guard let pdf = pdfView.document else { return }
        let current = (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }
        if current != pages { pages = current }
    }

    /// Redraws the sidebar's page pictures shortly after the last change, not once per
    /// stroke: each picture means drawing a whole page.
    private func scheduleThumbnailRefresh() {
        thumbnailRefresh?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.thumbnailRevision += 1 }
        thumbnailRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }

    /// Places a template shape in the middle of the visible part of the current page, in the
    /// pen's colour and width, and selects it ready to be moved or resized.
    func insertShape(_ kind: ShapeKind) {
        guard let document, let page = pdfView.currentPage else { return }
        let pageBounds = page.bounds(for: pdfView.displayBox)
        let spec = ShapeSpec(kind: kind, quarterTurns: quarterTurns(for: page))

        // The shape's size on the page: swapped when the page is stored on its side, and
        // shrunk if the page is small.
        var size = kind.defaultSize
        if spec.quarterTurns % 2 != 0 {
            size = CGSize(width: size.height, height: size.width)
        }
        let fit = min(1, pageBounds.width * 0.9 / size.width, pageBounds.height * 0.9 / size.height)
        size = CGSize(width: size.width * fit, height: size.height * fit)

        let visible = pdfView.convert(pdfView.bounds, to: page).intersection(pageBounds)
        let center = visible.isNull || visible.isEmpty
            ? CGPoint(x: pageBounds.midX, y: pageBounds.midY)
            : CGPoint(x: visible.midX, y: visible.midY)
        var rect = CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                          width: size.width, height: size.height)

        // Do not hide a new shape exactly on top of an earlier one: step it aside.
        let taken = page.annotations.filter { InkStroke.isInk($0) }.map { InkStroke.frame(of: $0).origin }
        var attempts = 0
        while attempts < 12, taken.contains(where: { abs($0.x - rect.minX) < 1 && abs($0.y - rect.minY) < 1 }) {
            rect = rect.offsetBy(dx: 14, dy: -14)
            attempts += 1
        }
        // Slide it back onto the page if any of that pushed it over an edge.
        rect.origin.x = min(max(rect.minX, pageBounds.minX), pageBounds.maxX - rect.width)
        rect.origin.y = min(max(rect.minY, pageBounds.minY), pageBounds.maxY - rect.height)

        let tools = ToolState.shared
        guard let annotation = ShapeTemplate.makeAnnotation(spec: spec, in: rect,
                                                            color: tools.penColor, width: tools.penWidth)
        else { return }
        document.insertAnnotations([PlacedAnnotation(annotation: annotation, page: page, index: nil)],
                                   actionName: "Insert \(kind.title)")
        tools.selectedTool = .arrange
        overlay.select(annotation, on: page)
    }

    /// How many quarter turns (anticlockwise) lie between "up" on screen and "up" in the page's
    /// own coordinates. Zero for ordinary pages; non-zero for pages stored rotated.
    private func quarterTurns(for page: PDFPage) -> Int {
        let middle = CGPoint(x: pdfView.bounds.midX, y: pdfView.bounds.midY)
        let above = CGPoint(x: middle.x, y: middle.y + (pdfView.isFlipped ? -10 : 10))
        let from = pdfView.convert(middle, to: page), to = pdfView.convert(above, to: page)
        let dx = to.x - from.x, dy = to.y - from.y
        if abs(dy) >= abs(dx) {
            return dy > 0 ? 0 : 2
        }
        return dx < 0 ? 1 : 3
    }

    func deleteSelection() { overlay.deleteSelection() }

    // MARK: Cut, copy and paste

    /// How many times the same clipboard contents have been pasted, so each copy lands a
    /// little further along instead of exactly on top of the last.
    private var pasteCount = 0
    /// The clipboard used for cut, copy and paste: the system one, except in tests.
    var pasteboard = NSPasteboard.general
    private var lastPasteChange = -1

    /// Puts the selected strokes, shapes, text boxes and pictures on the clipboard.
    @discardableResult
    func copySelection() -> Bool {
        guard let selected = overlay.selectedAnnotations,
              let data = GroupEdit.encode(selected.annotations)
        else { return false }
        pasteboard.clearContents()
        pasteboard.setData(data, forType: GroupEdit.pasteboardType)
        lastPasteChange = pasteboard.changeCount
        pasteCount = 0
        return true
    }

    func cutSelection() {
        guard copySelection() else { return }
        overlay.deleteSelection()
        document?.undoManager?.setActionName("Cut")
    }

    var canPaste: Bool {
        return pasteboard.data(forType: GroupEdit.pasteboardType) != nil
            || pasteboard.canReadObject(forClasses: [NSImage.self], options: nil)
    }

    /// Pastes things copied in this app, or a picture (a screenshot, for example) copied
    /// anywhere, onto the page being viewed, and selects what was pasted.
    func paste() {
        guard let document, let page = pdfView.currentPage else { return }
        commitPendingEdits()
        let pageBounds = page.bounds(for: pdfView.displayBox)

        var pasted: [PDFAnnotation] = []
        if let data = pasteboard.data(forType: GroupEdit.pasteboardType) {
            if pasteboard.changeCount != lastPasteChange {
                lastPasteChange = pasteboard.changeCount
                pasteCount = 0
            }
            pasteCount += 1
            let step = CGFloat(pasteCount) * 14
            pasted = GroupEdit.decode(data, offset: CGPoint(x: step, y: -step))
            // Slide the whole group back onto the page if the offset pushed it over an edge.
            let frame = GroupEdit.frame(of: pasted)
            if !pasted.isEmpty, !frame.isNull {
                let dx = min(max(0, pageBounds.minX - frame.minX), pageBounds.maxX - frame.maxX)
                let dy = max(min(0, pageBounds.maxY - frame.maxY), pageBounds.minY - frame.minY)
                if dx != 0 || dy != 0 {
                    let shifted = GroupEdit.Mapping(old: frame, new: frame.offsetBy(dx: dx, dy: dy))
                    pasted = pasted.compactMap { GroupEdit.transformed($0, by: shifted) }
                }
            }
        } else if let image = (pasteboard.readObjects(forClasses: [NSImage.self], options: nil) as? [NSImage])?.first,
                  let picture = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            guard page.rotation % 360 == 0 else {
                reportTextUnavailableOnRotatedPage()
                return
            }
            // A screenshot keeps its on-screen size unless that is too big for the page.
            let visible = pdfView.convert(pdfView.bounds, to: page).intersection(pageBounds)
            let area = visible.isNull || visible.isEmpty ? pageBounds : visible
            let size = ImageStamp.fittedSize(for: image.size,
                                             within: CGSize(width: min(area.width, pageBounds.width) * 0.9,
                                                            height: min(area.height, pageBounds.height) * 0.9))
            guard size.width > 0 else { return }
            let bounds = CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2,
                                width: size.width, height: size.height)
            pasted = [ImageStamp.makeAnnotation(image: picture, bounds: bounds)]
        }
        guard !pasted.isEmpty else { return }

        document.insertAnnotations(pasted.map { PlacedAnnotation(annotation: $0, page: page, index: nil) },
                                   actionName: "Paste")
        ToolState.shared.selectedTool = .lasso
        overlay.selectGroup(pasted, on: page)
    }

    /// Called by the overlay when the Move tool's selection changes.
    func selectionDidChange() {
        let selected = overlay.selection != nil || overlay.group != nil
        if hasSelection != selected { hasSelection = selected }
    }

    /// Keys the canvas handles itself. Returns false to let PDFKit have the key.
    private func handleKey(_ event: NSEvent) -> Bool {
        // Leave anything typed with ⌘, ⌥ or ⌃ held to the menus and to PDFKit.
        guard event.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return false }

        switch event.keyCode {
        case 51, 117:   // Delete (backspace) and Forward Delete
            guard hasSelection else { return false }
            deleteSelection()
            return true
        case 53:        // Esc: first lets go of a selection, then leaves full-screen
            if hasSelection {
                overlay.clearSelection()
                return true
            }
            if isFullScreen {
                toggleFullScreen()
                return true
            }
            return false
        case 123, 116:  // Left arrow, Page Up
            guard isFullScreen else { return false }
            goToPreviousPage()
            return true
        case 124, 121:  // Right arrow, Page Down
            guard isFullScreen else { return false }
            goToNextPage()
            return true
        case 126:       // Up arrow: turns the page, unless zoomed in, where it scrolls
            guard isFullScreen, isFittingPage else { return false }
            goToPreviousPage()
            return true
        case 125:       // Down arrow
            guard isFullScreen, isFittingPage else { return false }
            goToNextPage()
            return true
        default:
            return false
        }
    }

    // MARK: State updates

    @objc private func viewStateChanged(_ notification: Notification) {
        if isFullScreen {
            if notification.name == .PDFViewScaleChanged {
                // A zoom the app did not make itself means the user zoomed: stop refitting.
                if !isApplyingFit { isFittingPage = false }
            } else {
                // Another page: it may be a different size.
                fitPageToScreen()
            }
        }
        refreshViewState()
        overlay.viewGeometryDidChange()
        // PDFKit may finish moving the pages just after it announces a zoom change.
        DispatchQueue.main.async { [weak self] in self?.overlay.viewGeometryDidChange() }
    }

    @objc private func annotationsChanged(_ notification: Notification) {
        let pages = notification.userInfo?["pages"] as? [PDFPage] ?? []
        var seen = Set<ObjectIdentifier>()
        for page in pages where seen.insert(ObjectIdentifier(page)).inserted {
            pdfView.annotationsChanged(on: page)
        }
        overlay.validateSelection()
        scheduleThumbnailRefresh()
        // The undo stack is updated just after this notification, so read it on the next turn.
        DispatchQueue.main.async { [weak self] in self?.refreshUndoState() }
    }

    @objc private func documentReloaded(_ notification: Notification) {
        // The pages being typed on are gone: drop the half-typed box.
        overlay.cancelTextEditing()
        pdfView.document = document?.pdfDocument
        refreshPages()
        thumbnailRevision += 1
        refreshViewState()
        overlay.validateSelection()
        DispatchQueue.main.async { [weak self] in self?.refreshUndoState() }
    }

    @objc private func pagesWillBeReplaced(_ notification: Notification) {
        positionBeforePageReplacement = nil
        guard let pdf = pdfView.document,
              let destination = pdfView.currentDestination,
              let page = destination.page
        else { return }
        let index = pdf.index(for: page)
        if index != NSNotFound {
            positionBeforePageReplacement = (index, destination.point)
        }
    }

    @objc private func pagesWereReplaced(_ notification: Notification) {
        pdfView.layoutDocumentView()
        let pageCount = pdfView.document?.pageCount ?? 0
        if let index = notification.userInfo?["showIndex"] as? Int {
            // A page was added or removed: show the page the document asks for.
            if pageCount > 0, let page = pdfView.document?.page(at: min(max(index, 0), pageCount - 1)) {
                pdfView.go(to: page)
            }
        } else if let position = positionBeforePageReplacement,
                  position.pageIndex < pageCount,
                  let page = pdfView.document?.page(at: position.pageIndex) {
            // Scroll back to where the user was: the page object they were looking at may be gone.
            pdfView.go(to: PDFDestination(page: page, at: position.point))
        }
        positionBeforePageReplacement = nil
        refreshPages()
        thumbnailRevision += 1
        refreshViewState()
        overlay.validateSelection()
        overlay.viewGeometryDidChange()
        DispatchQueue.main.async { [weak self] in self?.refreshUndoState() }
    }

    @objc private func undoStateChanged(_ notification: Notification) {
        refreshUndoState()
    }

    private func refreshViewState() {
        observeScrollingIfPossible()
        let pdf = pdfView.document
        let count = pdf?.pageCount ?? 0
        var index = 0
        if let pdf, let page = pdfView.currentPage {
            let found = pdf.index(for: page)
            if found != NSNotFound { index = found }
        }
        let zoom = Int((pdfView.scaleFactor * 100).rounded())

        // Assign only when changed, to avoid needless toolbar redraws while scrolling.
        if pageCount != count { pageCount = count }
        if pageIndex != index { pageIndex = index }
        if zoomPercent != zoom { zoomPercent = zoom }
    }

    private func refreshUndoState() {
        // While typing, the buttons act on the typing, so keep them available.
        let undo = isEditingText || (document?.undoManager?.canUndo ?? false)
        let redo = isEditingText || (document?.undoManager?.canRedo ?? false)
        if canUndo != undo { canUndo = undo }
        if canRedo != redo { canRedo = redo }
    }

    // MARK: Cursor

    private func updateCursor() {
        let tools = ToolState.shared
        switch tools.activeTool {
        case .select: pdfView.drawingCursor = nil
        case .pen, .redact: pdfView.drawingCursor = .crosshair
        case .arrange: pdfView.drawingCursor = .arrow
        case .lasso: pdfView.drawingCursor = .crosshair
        case .text: pdfView.drawingCursor = .iBeam
        case .highlighter: pdfView.drawingCursor = tools.highlighterMode == .text ? .iBeam : .crosshair
        case .eraser: pdfView.drawingCursor = Self.eraserCursor
        }
        overlay.window?.invalidateCursorRects(for: overlay)
    }

    /// A ring the same size as the eraser's reach, so the cursor shows what will be erased.
    private static let eraserCursor: NSCursor = {
        let radius = PenPresets.eraserRadius
        let side = radius * 2 + 4
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let ring = rect.insetBy(dx: 2, dy: 2)
            // White under black, so the ring is visible on both light and dark content.
            NSColor.white.setStroke()
            let outer = NSBezierPath(ovalIn: ring)
            outer.lineWidth = 3
            outer.stroke()
            NSColor.black.setStroke()
            let inner = NSBezierPath(ovalIn: ring)
            inner.lineWidth = 1.25
            inner.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: side / 2, y: side / 2))
    }()
}
