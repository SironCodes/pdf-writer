import AppKit
import PDFKit

/// The live text box: an outlined area on the page with a blinking caret, shown while text is
/// being typed. When editing ends, the overlay turns its text into an annotation.
///
/// The box's top-left corner and width are fixed; its height follows the text.
final class TextEditorController: NSObject, NSTextViewDelegate {
    let page: PDFPage
    /// The annotation being re-edited, already taken off the page; nil for a new box.
    let original: PlacedAnnotation?
    private(set) var style: TextBox.Style
    /// The box right now, in page coordinates.
    private(set) var rect: CGRect

    let textView: NSTextView
    private let layoutStack: TextBox.Layout
    private let outline = CAShapeLayer()
    private let pageBounds: CGRect
    private let left: CGFloat
    private let top: CGFloat
    private let width: CGFloat
    /// The height the user dragged out; the box never looks smaller than this while editing.
    private let minimumHeight: CGFloat
    /// Typing has its own undo history, separate from the document's, so that ⌘Z while typing
    /// undoes typing and never reaches back into earlier strokes.
    private let typingUndoManager = UndoManager()
    private var isAdjustingText = false

    private weak var overlay: DrawingOverlayView?
    /// Called when Esc is pressed.
    var onFinish: (() -> Void)?
    /// Called the first time the text changes.
    var onFirstChange: (() -> Void)?
    private(set) var hasChanged = false

    init(page: PDFPage,
         pageBounds: CGRect,
         left: CGFloat,
         top: CGFloat,
         width: CGFloat,
         minimumHeight: CGFloat,
         text: String,
         style: TextBox.Style,
         original: PlacedAnnotation?,
         overlay: DrawingOverlayView) {
        self.page = page
        self.pageBounds = pageBounds
        self.left = left
        self.top = top
        self.width = width
        self.minimumHeight = minimumHeight
        self.style = style
        self.original = original
        self.overlay = overlay
        rect = CGRect(x: left, y: top, width: width, height: 0)

        layoutStack = TextBox.Layout(boxWidth: width)
        textView = NSTextView(frame: .zero, textContainer: layoutStack.container)
        super.init()

        textView.delegate = self
        textView.textContainerInset = NSSize(width: TextBox.inset, height: TextBox.inset)
        textView.drawsBackground = false
        // Plain text only: pasted text takes the box's own font and colour.
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = false
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = []
        // Leave what is typed exactly as typed: "smart" quotes and dashes would silently
        // change characters in notes that may contain code or mathematics.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false

        textView.string = text
        restyle()

        outline.fillColor = nil
        outline.strokeColor = NSColor.controlAccentColor.cgColor
        outline.lineWidth = 1.5
        outline.lineDashPattern = [5, 3]
        outline.actions = ["path": NSNull()]
        outline.zPosition = 7

        overlay.addSubview(textView)
        overlay.layer?.addSublayer(outline)
        refit()
    }

    /// Removes the editor from the screen.
    func tearDown() {
        textView.delegate = nil
        textView.removeFromSuperview()
        outline.removeFromSuperlayer()
    }

    var text: String { textView.string }

    func setStyle(_ newStyle: TextBox.Style) {
        guard newStyle != style else { return }
        style = newStyle
        restyle()
        refit()
        noteChange()
    }

    // MARK: Layout

    /// Puts the text view and its outline where the box is on screen. Called again whenever
    /// the page scrolls or zooms.
    func layout() {
        guard let overlay else { return }
        let viewRect = rect.applying(overlay.pageToViewTransform(for: page))
        textView.frame = viewRect
        // The view's inside is measured in page units, so the text is laid out at its true
        // size and simply magnified by the zoom. That is what makes the line breaks here
        // identical to the ones in the saved annotation.
        textView.setBoundsSize(rect.size)
        textView.setBoundsOrigin(.zero)
        outline.path = CGPath(rect: viewRect.insetBy(dx: -2, dy: -2), transform: nil)
    }

    /// Grows or shrinks the box to fit its text, keeping it on the page.
    private func refit() {
        var height = max(layoutStack.boxHeight, minimumHeight)
        var boxTop = top
        if boxTop - height < pageBounds.minY {
            // No room below: push the box up instead of letting it run off the page.
            height = min(height, pageBounds.height)
            boxTop = min(pageBounds.maxY, pageBounds.minY + height)
        }
        rect = CGRect(x: left, y: boxTop - height, width: width, height: height)
        layout()
    }

    private func restyle() {
        // While an input method is composing a character (Chinese, Japanese, accents…),
        // changing attributes would cancel the composition.
        guard !textView.hasMarkedText() else { return }
        TextBox.applyStyle(style, to: layoutStack.storage)
        textView.typingAttributes = [.font: TextBox.font(size: style.fontSize),
                                     .foregroundColor: style.color]
        textView.insertionPointColor = style.color
    }

    private func noteChange() {
        if !hasChanged {
            hasChanged = true
            onFirstChange?()
        }
    }

    // MARK: Undo

    func undoManager(for view: NSTextView) -> UndoManager? { typingUndoManager }
    func undo() { if typingUndoManager.canUndo { typingUndoManager.undo() } }
    func redo() { if typingUndoManager.canRedo { typingUndoManager.redo() } }

    // MARK: Typing

    func textDidChange(_ notification: Notification) {
        guard !isAdjustingText else { return }
        noteChange()
        if !textView.hasMarkedText() {
            renumberLists()
        }
        restyle()
        refit()
    }

    /// Keeps numbered lists counting 1, 2, 3… after a line is added or removed.
    private func renumberLists() {
        let edits = ListFormatter.renumberEdits(in: textView.string)
        guard !edits.isEmpty else { return }
        var selection = textView.selectedRange()
        isAdjustingText = true
        for edit in edits.reversed() {
            guard textView.shouldChangeText(in: edit.range, replacementString: edit.replacement) else { continue }
            layoutStack.storage.replaceCharacters(in: edit.range, with: edit.replacement)
            textView.didChangeText()
            // Keep the caret on the same character when a number before it changes length.
            if edit.range.location < selection.location {
                selection.location += (edit.replacement as NSString).length - edit.range.length
            }
        }
        isAdjustingText = false
        let length = layoutStack.storage.length
        textView.setSelectedRange(NSRange(location: min(max(selection.location, 0), length), length: 0))
    }

    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            onFinish?()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            return continueList()
        }
        return false
    }

    /// Return inside a list item starts the next item; Return on an empty item ends the list.
    /// Returns false to let the text view insert an ordinary new line.
    private func continueList() -> Bool {
        let string = textView.string as NSString
        let selection = textView.selectedRange()
        let lineRange = string.lineRange(for: NSRange(location: selection.location, length: 0))
        var line = string.substring(with: lineRange)
        if line.hasSuffix("\n") { line.removeLast() }

        guard let prefix = ListFormatter.prefix(of: line) else { return false }
        let prefixLength = (prefix.text as NSString).length
        // With the caret inside the marker itself, behave like ordinary text.
        guard selection.location >= lineRange.location + prefixLength else { return false }

        if ListFormatter.strip(line).trimmingCharacters(in: .whitespaces).isEmpty {
            textView.insertText("", replacementRange: NSRange(location: lineRange.location, length: prefixLength))
        } else {
            textView.insertText("\n" + ListFormatter.nextPrefix(after: prefix), replacementRange: selection)
        }
        return true
    }

    /// Turns bullets or numbers on or off for the lines that hold the selection.
    func toggleList(_ listStyle: ListStyle) {
        let string = textView.string as NSString
        let paragraphs = string.paragraphRange(for: textView.selectedRange())
        var block = string.substring(with: paragraphs)
        let endsWithNewline = block.hasSuffix("\n")
        if endsWithNewline { block.removeLast() }

        var previousLine: String?
        if paragraphs.location > 0 {
            let above = string.lineRange(for: NSRange(location: paragraphs.location - 1, length: 0))
            previousLine = string.substring(with: above).trimmingCharacters(in: .newlines)
        }

        let lines = ListFormatter.toggle(listStyle, lines: block.components(separatedBy: "\n"), previousLine: previousLine)
        let replacement = lines.joined(separator: "\n")
        textView.insertText(replacement + (endsWithNewline ? "\n" : ""), replacementRange: paragraphs)
        // Leave the caret at the end of the last line changed, ready to type.
        textView.setSelectedRange(NSRange(location: paragraphs.location + (replacement as NSString).length, length: 0))
    }
}
