import AppKit
import PDFKit

/// A box marking an area to be redacted. It exists only in memory, while the document is open:
/// it is never written to a file. When the document is saved, `Redactor` removes the content
/// under every mark and the marks themselves disappear.
///
/// It is drawn see-through with a red outline on purpose, so that an unsaved mark cannot be
/// mistaken for a finished redaction.
final class RedactionMarkAnnotation: PDFAnnotation {
    convenience init(rect: CGRect) {
        self.init(bounds: rect, forType: .square, withProperties: nil)
    }

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: 0.6))
        context.fill(bounds)
        context.setStrokeColor(CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1))
        context.setLineWidth(1)
        context.stroke(bounds.insetBy(dx: 0.5, dy: 0.5))
        context.restoreGState()
    }
}
