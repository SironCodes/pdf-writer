import AppKit
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// An annotation together with the page it belongs to and, when known, its position in that
/// page's annotation list (its stacking order: later annotations draw on top).
struct PlacedAnnotation {
    let annotation: PDFAnnotation
    let page: PDFPage
    var index: Int?
}

extension Notification.Name {
    /// Posted by a document after annotations were added or removed. `userInfo["pages"]` holds
    /// the affected `[PDFPage]`.
    static let documentAnnotationsDidChange = Notification.Name("PDFWriterDocumentAnnotationsDidChange")
    /// Posted after the underlying PDF was replaced (File > Revert to Saved).
    static let documentDidReload = Notification.Name("PDFWriterDocumentDidReload")
    /// Posted just before and just after pages are replaced, added or removed. The "after"
    /// notification may carry `userInfo["showIndex"]`: the page number the view should show.
    static let documentWillReplacePages = Notification.Name("PDFWriterDocumentWillReplacePages")
    static let documentDidReplacePages = Notification.Name("PDFWriterDocumentDidReplacePages")
}

enum DocumentError: LocalizedError {
    case unreadablePDF
    case lockedPDF
    case emptyPDF
    case unreadableImage
    case unsupportedType(String)
    case cannotSerialize
    case pendingRedactions
    case libreOfficeMissing
    case conversionFailed(name: String, details: String)

    var errorDescription: String? {
        switch self {
        case .unreadablePDF:
            return "The file could not be read as a PDF."
        case .lockedPDF:
            return "This PDF is password-protected."
        case .emptyPDF:
            return "This PDF has no pages."
        case .unreadableImage:
            return "The image could not be read."
        case .unsupportedType(let type):
            return "PDF Writer cannot open files of type “\(type)”."
        case .cannotSerialize:
            return "The document could not be converted to PDF data."
        case .pendingRedactions:
            return "The document has redaction boxes that have not been applied."
        case .libreOfficeMissing:
            return "LibreOffice is needed to open Word documents."
        case .conversionFailed(let name, _):
            return "LibreOffice could not convert “\(name)” to PDF."
        }
    }

    var recoverySuggestion: String? {
        switch self {
        case .unreadablePDF:
            return "The file may be damaged or may not be a PDF."
        case .lockedPDF:
            return "Password-protected PDFs are not supported. Remove the password in another app (for example Preview: File > Export) and open the copy."
        case .unreadableImage:
            return "The file may be damaged. PNG and JPEG images are supported."
        case .unsupportedType:
            return "PDF, PNG, JPEG and Word (.docx) files are supported."
        case .libreOfficeMissing:
            return """
                PDF Writer opens .docx files by converting them to PDF with LibreOffice, a free \
                office suite, which was not found on this Mac.

                Install it from https://www.libreoffice.org/download/ (or, with Homebrew, run \
                “brew install --cask libreoffice” in Terminal), then open the file again.

                Alternatively, open the document in Word or Pages, export it as a PDF, and open \
                that PDF here.
                """
        case .conversionFailed(_, let details):
            return "The Word file may be damaged or password-protected. LibreOffice reported:\n\n\(details)"
        case .pendingRedactions:
            return "Use File > Save to apply the redactions and save."
        case .emptyPDF, .cannotSerialize:
            return nil
        }
    }
}

/// One open document.
///
/// The PDFKit document is the single source of truth: every stroke is a standard PDF "ink"
/// annotation stored on its page. Nothing is kept in a private side format, so a saved file is
/// an ordinary PDF and strokes drawn in an earlier session can still be erased after reopening.
///
/// `@objc(PDFWriterDocument)` fixes the Objective-C class name so Info.plist can refer to it.
@objc(PDFWriterDocument)
final class PDFWriterDocument: NSDocument {
    private(set) var pdfDocument = PDFDocument()

    /// Set when the document was created from an image or a Word file; holds the suggested
    /// name for the PDF.
    private var importedName: String?

    /// Longest side, in PDF points, given to a page created from a large image (the long side
    /// of US Letter). See `makePDF(fromImageData:isJPEG:)`.
    private static let maxImagePageSide: CGFloat = 792

    // Use the explicit save model (Save / Save As / "Edited" marker / prompt on close) instead of
    // macOS's continuous autosave-in-place. Timed autosave arrives as its own setting in Phase 2.
    override class var autosavesInPlace: Bool { false }

    // MARK: New documents

    /// Page size of a new document: US Letter (8.5 × 11 inches), the usual paper in Canada
    /// and the United States.
    static let newPageSize = CGSize(width: 612, height: 792)

    /// File > New: an untitled PDF with one blank page. It has no file until it is saved.
    convenience init(type typeName: String) throws {
        self.init()
        fileType = typeName
        let page = PDFPage()
        // The shape chosen for new pages, if any; otherwise US Letter.
        let size = AppSettings.shared.newPageFormat?.newDocumentSize ?? Self.newPageSize
        page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
        pdfDocument.insert(page, at: 0)
    }

    // MARK: Reading

    /// Word documents take seconds to convert, so they are read on a background thread and the
    /// rest of the app stays responsive. Other types open instantly and stay on the main thread.
    override class func canConcurrentlyReadDocuments(ofType typeName: String) -> Bool {
        DocxConverter.isDocx(typeName)
    }

    override func read(from url: URL, ofType typeName: String) throws {
        guard DocxConverter.isDocx(typeName) else {
            try super.read(from: url, ofType: typeName)
            return
        }

        ConversionProgress.show(fileName: url.lastPathComponent)
        defer { ConversionProgress.hide() }

        let data = try DocxConverter.convert(url)
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.pageCount > 0 else {
            throw DocumentError.conversionFailed(name: url.lastPathComponent,
                                                 details: "The converted file could not be read as a PDF.")
        }
        pdfDocument = pdf
        importedName = "\(url.deletingPathExtension().lastPathComponent) (converted)"
    }

    override func read(from data: Data, ofType typeName: String) throws {
        guard let type = UTType(typeName) else {
            throw DocumentError.unsupportedType(typeName)
        }

        if type.conforms(to: .pdf) {
            // Built from in-memory data rather than the file URL: saving replaces the file on
            // disk, and PDFKit must not be left reading pages from a file that has been swapped.
            guard let pdf = PDFDocument(data: data) else { throw DocumentError.unreadablePDF }
            guard !pdf.isLocked else { throw DocumentError.lockedPDF }
            guard pdf.pageCount > 0 else { throw DocumentError.emptyPDF }
            ImageStamp.upgradeLegacyStamps(in: pdf)
            pdfDocument = pdf
            importedName = nil
        } else if type.conforms(to: .png) || type.conforms(to: .jpeg) {
            pdfDocument = try Self.makePDF(fromImageData: data, isJPEG: type.conforms(to: .jpeg))
            let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "Image"
            importedName = "\(baseName) (annotated)"
        } else {
            throw DocumentError.unsupportedType(typeName)
        }

        // Non-empty only when reverting an already open document.
        if !windowControllers.isEmpty {
            NotificationCenter.default.post(name: .documentDidReload, object: self)
        }
    }

    /// Wraps an image in a one-page PDF. The image keeps its full pixel resolution.
    private static func makePDF(fromImageData data: Data, isJPEG: Bool) throws -> PDFDocument {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let pixelHeight = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              pixelWidth > 0, pixelHeight > 0
        else {
            throw DocumentError.unreadableImage
        }

        // Decode at full size with the EXIF orientation applied, so photos taken with a rotated
        // phone come out upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelWidth, pixelHeight),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw DocumentError.unreadableImage
        }

        // A 4000-pixel photo mapped 1 pixel = 1 point would be a 1.4 m wide page on which a
        // 2-point pen stroke is a hairline. Scale the *page* down (never up) so the preset pen
        // widths look the same as on a normal PDF page. Only the page size changes; the pixels
        // are all kept.
        let longSide = CGFloat(max(image.width, image.height))
        let scale = min(1, maxImagePageSide / longSide)
        let pageSize = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)

        var pageOptions: [PDFPage.ImageInitializationOption: Any] = [
            .mediaBox: CGRect(origin: .zero, size: pageSize),
        ]
        if isJPEG {
            // Keep photos JPEG-compressed inside the PDF. Without this they are stored
            // losslessly and the PDF becomes many times larger than the original photo.
            pageOptions[.compressionQuality] = 0.9
        }
        guard let page = PDFPage(image: NSImage(cgImage: image, size: pageSize), options: pageOptions) else {
            throw DocumentError.unreadableImage
        }

        let pdf = PDFDocument()
        pdf.insert(page, at: 0)
        return pdf
    }

    // MARK: Writing

    override func data(ofType typeName: String) throws -> Data {
        // Only PDF is ever written. Info.plist declares images as view-only, so AppKit never
        // offers to save in an image format.
        guard UTType(typeName)?.conforms(to: .pdf) == true else {
            throw DocumentError.unsupportedType(typeName)
        }
        // Safety net. Every normal save applies redactions first (see `save(to:ofType:for:...)`).
        // If some other route reaches this point with boxes still pending, refuse: writing them
        // out would produce a file that looks redacted but still contains the hidden content.
        guard pendingRedactionCount == 0 else {
            throw DocumentError.pendingRedactions
        }
        guard let data = pdfDocument.dataRepresentation() else {
            throw DocumentError.cannotSerialize
        }
        return data
    }

    // MARK: Redaction

    /// The canvases of this document's windows.
    private var canvases: [CanvasController] {
        windowControllers.compactMap { ($0 as? DocumentWindowController)?.canvas }
    }

    /// Number of redaction boxes drawn but not yet applied.
    var pendingRedactionCount: Int {
        Redactor.markCount(in: pdfDocument)
    }

    /// Every explicit save passes through here. If redaction boxes are pending, warn that
    /// applying them is permanent, and only then redact and write the file.
    override func save(to url: URL,
                       ofType typeName: String,
                       for saveOperation: NSDocument.SaveOperationType,
                       completionHandler: @escaping (Error?) -> Void) {
        // Text still being typed is not yet part of the document. Make it so, or the saved
        // file would be missing it.
        canvases.forEach { $0.commitPendingEdits() }

        let count = pendingRedactionCount
        guard count > 0 else {
            super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
            return
        }

        confirmRedaction(count: count) { confirmed in
            guard confirmed else {
                // "User cancelled" is the one error AppKit does not show an alert for.
                completionHandler(CocoaError(.userCancelled))
                return
            }
            do {
                try self.applyRedactions()
            } catch {
                completionHandler(error)
                return
            }
            super.save(to: url, ofType: typeName, for: saveOperation, completionHandler: completionHandler)
        }
    }

    private func confirmRedaction(count: Int, completion: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = count == 1
            ? "Permanently redact 1 area?"
            : "Permanently redact \(count) areas?"
        alert.informativeText = """
            Saving removes the text and images under each redaction box from the file. This \
            cannot be undone once saved, and this document's Undo history will be cleared.

            Each redacted page is rebuilt as an image, so the rest of its text can no longer be \
            selected or searched. Redaction does not change other pages or the file's metadata \
            (such as its title or author).

            To keep an unredacted original, cancel and use File > Save As to save under a new name.
            """
        alert.addButton(withTitle: "Redact and Save").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")

        if let window = windowForSheet {
            alert.beginSheetModal(for: window) { response in
                completion(response == .alertFirstButtonReturn)
            }
        } else {
            completion(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    /// Removes the content under every redaction box. Not undoable.
    func applyRedactions() throws {
        NotificationCenter.default.post(name: .documentWillReplacePages, object: self)
        defer { NotificationCenter.default.post(name: .documentDidReplacePages, object: self) }

        guard try Redactor.apply(to: pdfDocument) > 0 else { return }
        // Undo steps refer to the pages that were just discarded; running them would bring
        // redacted content back into memory. Drop the history.
        undoManager?.removeAllActions()
        // The in-memory document has changed even if the write that follows were to fail.
        updateChangeCount(.changeDone)
    }

    // MARK: Timed autosave

    private var didReportAutosaveFailure = false

    /// Called by `AutosaveScheduler`. Saves in place, but only when that is safe and unsurprising.
    func performTimedAutosave() {
        guard isDocumentEdited,
              // Only documents that already live in a PDF file. An opened image, or anything
              // else not yet saved, has no file to write to; the user must choose one first.
              let url = fileURL,
              let type = fileType, UTType(type)?.conforms(to: .pdf) == true,
              // Never apply redactions without the user's explicit confirmation.
              pendingRedactionCount == 0,
              // Not in the middle of typing: saving would close the text box under the caret.
              !canvases.contains(where: { $0.isEditingText }),
              // Not while a save panel or alert is open on the window.
              windowForSheet?.attachedSheet == nil
        else { return }

        save(to: url, ofType: type, for: .saveOperation) { [weak self] error in
            guard let self else { return }
            if let error {
                // Report a failing autosave once, not every interval.
                if !self.didReportAutosaveFailure {
                    self.didReportAutosaveFailure = true
                    self.presentError(error)
                }
            } else {
                self.didReportAutosaveFailure = false
            }
        }
    }

    // MARK: Windows

    override func makeWindowControllers() {
        if let name = importedName {
            // Detach the document from the image or Word file: it becomes an unsaved PDF. Save
            // then asks where to put a new PDF, so the original file can never be overwritten.
            fileURL = nil
            fileType = UTType.pdf.identifier
            displayName = name
        }
        addWindowController(DocumentWindowController(document: self))
    }

    // MARK: Editing annotations (undoable)

    /// Adds annotations to their pages. Items with an `index` go back to that stacking position;
    /// items without one are placed on top.
    func insertAnnotations(_ items: [PlacedAnnotation], actionName: String) {
        guard !items.isEmpty else { return }
        // Reverse order mirrors `removeAnnotations`, so each index is valid when it is used.
        for item in items.reversed() {
            Self.insert(item)
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.removeAnnotations(items, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        notifyAnnotationsChanged(on: items.map(\.page))
    }

    /// Removes annotations from their pages.
    func removeAnnotations(_ items: [PlacedAnnotation], actionName: String) {
        guard !items.isEmpty else { return }
        let removed = items.map { Self.remove($0.annotation, from: $0.page) }
        undoManager?.registerUndo(withTarget: self) { document in
            document.insertAnnotations(removed, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        notifyAnnotationsChanged(on: items.map(\.page))
    }

    /// Removes one annotation right away without registering undo. The eraser uses this while it
    /// is being dragged, then calls `registerErase` once so the whole drag is a single undo step.
    func eraseImmediately(_ annotation: PDFAnnotation, on page: PDFPage) -> PlacedAnnotation {
        let removed = Self.remove(annotation, from: page)
        notifyAnnotationsChanged(on: [page])
        return removed
    }

    /// Registers one undo step for annotations already removed with `eraseImmediately`.
    func registerErase(of items: [PlacedAnnotation], actionName: String) {
        registerExchange(removed: items, added: [], actionName: actionName)
    }

    /// Adds one annotation right away without registering undo. The partial eraser uses this
    /// for the pieces left after a cut, then calls `registerExchange` once at the end of the drag.
    func insertImmediately(_ item: PlacedAnnotation) {
        Self.insert(item)
        notifyAnnotationsChanged(on: [item.page])
    }

    /// Registers one undo step for a change already made on the page: `removed` were taken
    /// off and `added` were put on. Undo reverses both; Redo repeats both.
    func registerExchange(removed: [PlacedAnnotation], added: [PlacedAnnotation], actionName: String) {
        guard !removed.isEmpty || !added.isEmpty else { return }
        undoManager?.registerUndo(withTarget: self) { document in
            document.exchange(remove: added, insert: removed, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
    }

    private func exchange(remove: [PlacedAnnotation], insert: [PlacedAnnotation], actionName: String) {
        let taken = remove.map { Self.remove($0.annotation, from: $0.page) }
        for item in insert.reversed() {
            Self.insert(item)
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.exchange(remove: insert, insert: taken, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        notifyAnnotationsChanged(on: (remove + insert).map(\.page))
    }

    /// Swaps one annotation for another in the same stacking position (undoable). Moving or
    /// resizing a stroke is done this way: the stroke is rebuilt at its new place, which keeps
    /// what is stored in the file and what is drawn on screen in step.
    func replaceAnnotation(_ old: PDFAnnotation,
                           on page: PDFPage,
                           with replacement: PDFAnnotation,
                           actionName: String) {
        commitReplacement(of: Self.remove(old, from: page), with: replacement, actionName: actionName)
    }

    /// Swaps several annotations on one page for rebuilt copies, as a single undo step. Moving
    /// or resizing a lasso selection is done this way.
    func replaceAnnotations(_ pairs: [(old: PDFAnnotation, new: PDFAnnotation)], on page: PDFPage, actionName: String) {
        guard !pairs.isEmpty else { return }
        var removed: [PlacedAnnotation] = [], added: [PlacedAnnotation] = []
        for pair in pairs {
            let lifted = Self.remove(pair.old, from: page)
            let placed = PlacedAnnotation(annotation: pair.new, page: page, index: lifted.index)
            Self.insert(placed)
            removed.append(lifted)
            added.append(placed)
        }
        registerExchange(removed: removed, added: added, actionName: actionName)
        notifyAnnotationsChanged(on: [page])
    }

    /// Finishes a swap whose old annotation was already taken off the page with
    /// `eraseImmediately` (the Move tool does this at the start of a drag).
    func commitReplacement(of lifted: PlacedAnnotation, with replacement: PDFAnnotation, actionName: String) {
        let page = lifted.page
        Self.insert(PlacedAnnotation(annotation: replacement, page: page, index: lifted.index))
        undoManager?.registerUndo(withTarget: self) { document in
            document.replaceAnnotation(replacement, on: page, with: lifted.annotation, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        notifyAnnotationsChanged(on: [page])
    }

    /// Puts back an annotation taken off with `eraseImmediately`, as if nothing had happened.
    func restoreLifted(_ item: PlacedAnnotation) {
        Self.insert(item)
        notifyAnnotationsChanged(on: [item.page])
    }

    // MARK: Pages (undoable)

    /// Adds a blank page of the same size straight after `page`. Returns the new page.
    @discardableResult
    func insertBlankPage(after page: PDFPage) -> PDFPage? {
        let index = pdfDocument.index(for: page)
        guard index != NSNotFound else { return nil }

        let blank = PDFPage()
        if let format = AppSettings.shared.newPageFormat {
            // A chosen shape: as wide as the page it follows looks, so pages line up when
            // scrolling, with the height the shape calls for.
            let box = page.bounds(for: .cropBox)
            let width = page.rotation % 180 != 0 ? box.height : box.width
            blank.setBounds(CGRect(x: 0, y: 0, width: width, height: width / format.ratio), for: .mediaBox)
        } else {
            // Copy both boxes and the rotation, so the new page appears the same size and the
            // same way up as the one it follows, including on scans stored rotated or cropped.
            blank.setBounds(page.bounds(for: .mediaBox), for: .mediaBox)
            blank.setBounds(page.bounds(for: .cropBox), for: .cropBox)
            blank.rotation = page.rotation
        }
        insertPage(blank, at: index + 1, actionName: "New Page")
        return blank
    }

    /// Gives every page the same shape by adding blank margin where needed. Nothing is cropped
    /// or stretched, and everything already on a page stays exactly where it was.
    func applyPageFormat(_ format: PageFormat) {
        canvases.forEach { $0.commitPendingEdits() }
        var changes: [PageBoxes] = []
        for index in 0..<pdfDocument.pageCount {
            guard let page = pdfDocument.page(at: index) else { continue }
            let crop = page.bounds(for: .cropBox)
            let target = format.padded(crop, turned: page.rotation % 180 != 0)
            guard abs(target.width - crop.width) > 0.01 || abs(target.height - crop.height) > 0.01 else { continue }
            // The outer box must contain the visible one, so grow it to cover the new shape.
            changes.append(PageBoxes(page: page, media: page.bounds(for: .mediaBox).union(target), crop: target))
        }
        setPageBoxes(changes, actionName: "Change Page Shape")
    }

    /// A page with the two boxes that define its size: the full sheet (media box) and the
    /// part of it that is shown (crop box).
    private struct PageBoxes {
        let page: PDFPage
        let media: CGRect
        let crop: CGRect
    }

    private func setPageBoxes(_ changes: [PageBoxes], actionName: String) {
        guard !changes.isEmpty else { return }
        let previous = changes.map {
            PageBoxes(page: $0.page, media: $0.page.bounds(for: .mediaBox), crop: $0.page.bounds(for: .cropBox))
        }
        NotificationCenter.default.post(name: .documentWillReplacePages, object: self)
        for change in changes {
            change.page.setBounds(change.media, for: .mediaBox)
            change.page.setBounds(change.crop, for: .cropBox)
        }
        undoManager?.registerUndo(withTarget: self) { document in
            document.setPageBoxes(previous, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        NotificationCenter.default.post(name: .documentDidReplacePages, object: self)
    }

    /// Removes a page and everything drawn on it. The last remaining page cannot be removed:
    /// a PDF with no pages is not a valid file.
    func deletePage(_ page: PDFPage) {
        guard pdfDocument.pageCount > 1 else { return }
        canvases.forEach { $0.commitPendingEdits() }
        removePage(page, actionName: "Delete Page")
    }

    /// Moves a page so that it ends up at position `index` (counting from zero).
    func movePage(_ page: PDFPage, to index: Int) {
        let from = pdfDocument.index(for: page)
        let target = min(max(index, 0), pdfDocument.pageCount - 1)
        guard from != NSNotFound, from != target else { return }
        canvases.forEach { $0.commitPendingEdits() }

        NotificationCenter.default.post(name: .documentWillReplacePages, object: self)
        pdfDocument.removePage(at: from)
        pdfDocument.insert(page, at: target)
        undoManager?.registerUndo(withTarget: self) { document in
            document.movePage(page, to: from)
        }
        undoManager?.setActionName("Move Page")
        NotificationCenter.default.post(name: .documentDidReplacePages, object: self,
                                        userInfo: ["showIndex": target])
    }

    /// Removes everything this app can draw from a page (strokes, shapes, text boxes,
    /// highlights and redaction boxes) as one undo step. Links and form fields that came with
    /// the PDF are left alone.
    func clearPage(_ page: PDFPage) {
        let items = page.annotations
            .filter {
                InkStroke.isInk($0) || TextBox.isText($0) || ImageStamp.isImage($0)
                    || TextHighlight.isHighlight($0) || $0 is RedactionMarkAnnotation
            }
            .map { PlacedAnnotation(annotation: $0, page: page, index: nil) }
        removeAnnotations(items, actionName: "Clear Page")
    }

    private func insertPage(_ page: PDFPage, at index: Int, actionName: String) {
        let target = min(max(index, 0), pdfDocument.pageCount)
        NotificationCenter.default.post(name: .documentWillReplacePages, object: self)
        pdfDocument.insert(page, at: target)
        undoManager?.registerUndo(withTarget: self) { document in
            document.removePage(page, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        // Show the page that was just added.
        NotificationCenter.default.post(name: .documentDidReplacePages, object: self,
                                        userInfo: ["showIndex": target])
    }

    private func removePage(_ page: PDFPage, actionName: String) {
        let index = pdfDocument.index(for: page)
        guard index != NSNotFound else { return }
        NotificationCenter.default.post(name: .documentWillReplacePages, object: self)
        pdfDocument.removePage(at: index)
        // The undo step keeps the page object, and with it anything drawn on the page, so
        // Redo brings it all back.
        undoManager?.registerUndo(withTarget: self) { document in
            document.insertPage(page, at: index, actionName: actionName)
        }
        undoManager?.setActionName(actionName)
        // Show the page before the one that was removed.
        NotificationCenter.default.post(name: .documentDidReplacePages, object: self,
                                        userInfo: ["showIndex": max(index - 1, 0)])
    }

    // MARK: Helpers

    private static func remove(_ annotation: PDFAnnotation, from page: PDFPage) -> PlacedAnnotation {
        let index = page.annotations.firstIndex { $0 === annotation }
        page.removeAnnotation(annotation)
        return PlacedAnnotation(annotation: annotation, page: page, index: index)
    }

    private static func insert(_ item: PlacedAnnotation) {
        let page = item.page
        let existing = page.annotations
        guard let index = item.index, index < existing.count else {
            page.addAnnotation(item.annotation)
            return
        }
        // PDFKit can only append. To restore the original stacking order, lift off everything
        // that was above this annotation, add it, then put the rest back.
        let above = Array(existing[index...])
        above.forEach { page.removeAnnotation($0) }
        page.addAnnotation(item.annotation)
        above.forEach { page.addAnnotation($0) }
    }

    private func notifyAnnotationsChanged(on pages: [PDFPage]) {
        NotificationCenter.default.post(name: .documentAnnotationsDidChange,
                                        object: self,
                                        userInfo: ["pages": pages])
    }
}
