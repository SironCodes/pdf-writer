import AppKit
import PDFKit

/// Text boxes: typed text stored as standard PDF "free text" annotations.
///
/// The words themselves are saved as plain text, so other PDF apps can read, search and edit
/// them. How they look is drawn by this app (see `TextBoxAnnotation`), and PDFKit saves that
/// drawing in the file as the annotation's "appearance", which is what other apps display.
enum TextBox {
    struct Style: Equatable {
        var fontSize: CGFloat
        var color: NSColor
    }

    /// Helvetica is one of the fonts every PDF reader is required to have.
    static let fontName = "Helvetica"
    static let sizes: [CGFloat] = [10, 12, 14, 18, 24]
    static let defaultSize: CGFloat = 14

    /// Space between the box's outline and its text, in PDF points.
    static let inset: CGFloat = 3
    /// Width of a box made by clicking rather than dragging.
    static let defaultWidth: CGFloat = 260
    static let minimumWidth: CGFloat = 40

    /// PDFKit reports a text box annotation's type as "FreeText".
    static func isText(_ annotation: PDFAnnotation) -> Bool {
        // Pictures are stored as free-text annotations too (see `ImageStamp`); they carry a
        // marker that tells the two apart.
        annotation.type?.caseInsensitiveCompare("FreeText") == .orderedSame && !ImageStamp.isImage(annotation)
    }

    static func font(size: CGFloat) -> NSFont {
        NSFont(name: fontName, size: size) ?? NSFont.systemFont(ofSize: size)
    }

    static func text(of annotation: PDFAnnotation) -> String {
        annotation.contents ?? ""
    }

    /// The size and colour a text box was saved with. The family is always shown as Helvetica.
    static func style(of annotation: PDFAnnotation) -> Style {
        Style(fontSize: max(annotation.font?.pointSize ?? defaultSize, 4),
              color: annotation.fontColor ?? .black)
    }

    static func makeAnnotation(text: String, style: Style, bounds: CGRect) -> PDFAnnotation {
        let annotation = TextBoxAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.contents = text
        annotation.font = font(size: style.fontSize)
        annotation.fontColor = style.color
        annotation.alignment = .left
        // No background and no border box.
        annotation.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    // MARK: Layout

    /// Gives a whole piece of text its font and colour, and gives each list item a "hanging
    /// indent": when an item wraps, its later lines start under its first word, not under the
    /// bullet or number.
    static func applyStyle(_ style: Style, to storage: NSTextStorage) {
        let font = self.font(size: style.fontSize)
        let whole = NSRange(location: 0, length: storage.length)
        let string = storage.string as NSString

        storage.beginEditing()
        storage.setAttributes([.font: font, .foregroundColor: style.color], range: whole)
        string.enumerateSubstrings(in: whole, options: .byParagraphs) { line, _, enclosingRange, _ in
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byWordWrapping
            if let line, let prefix = ListFormatter.prefix(of: line) {
                paragraph.headIndent = (prefix.text as NSString).size(withAttributes: [.font: font]).width
            }
            storage.addAttribute(.paragraphStyle, value: paragraph, range: enclosingRange)
        }
        storage.endEditing()
    }

    /// The three connected objects AppKit uses to lay out text: the text itself, the object
    /// that breaks it into lines, and the area the lines must fit in. The editor and the saved
    /// annotation both use this same set-up, so text wraps identically while typing and after.
    struct Layout {
        let storage: NSTextStorage
        let manager: NSLayoutManager
        let container: NSTextContainer

        /// `width` is the full width of the box, including its insets.
        init(boxWidth: CGFloat) {
            storage = NSTextStorage()
            manager = NSLayoutManager()
            container = NSTextContainer(size: CGSize(width: max(boxWidth - 2 * TextBox.inset, 1),
                                                     height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
        }

        /// Height of the laid-out text plus the insets above and below it.
        var boxHeight: CGFloat {
            manager.ensureLayout(for: container)
            return ceil(manager.usedRect(for: container).height) + 2 * TextBox.inset
        }
    }

    private static func layout(text: String, style: Style, boxWidth: CGFloat) -> Layout {
        let layout = Layout(boxWidth: boxWidth)
        layout.storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: text)
        applyStyle(style, to: layout.storage)
        return layout
    }

    /// How tall a box of the given width must be to show all of `text`.
    static func height(of text: String, style: Style, boxWidth: CGFloat) -> CGFloat {
        layout(text: text, style: style, boxWidth: boxWidth).boxHeight
    }

    /// Draws `text` into `rect` (page coordinates), starting at the top-left.
    static func draw(text: String, style: Style, in rect: CGRect, context: CGContext) {
        let layout = self.layout(text: text, style: style, boxWidth: rect.width)
        let glyphs = layout.manager.glyphRange(for: layout.container)

        context.saveGState()
        context.clip(to: rect)
        // AppKit lays text out downwards from the top; a PDF page counts upwards from the
        // bottom. Move to the box's top-left corner and flip the vertical direction.
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layout.manager.drawGlyphs(forGlyphRange: glyphs, at: CGPoint(x: inset, y: inset))
        NSGraphicsContext.current = previous
        context.restoreGState()
    }
}

/// A text box drawn by this app rather than by PDFKit's default, so that list items get their
/// hanging indent and the text wraps exactly as it did while it was being typed.
final class TextBoxAnnotation: PDFAnnotation {
    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        TextBox.draw(text: TextBox.text(of: self), style: TextBox.style(of: self), in: bounds, context: context)
    }
}
