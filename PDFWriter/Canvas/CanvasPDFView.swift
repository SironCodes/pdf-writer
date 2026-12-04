import AppKit
import PDFKit

/// A PDFView that can be told to show a drawing cursor.
///
/// PDFKit normally changes the cursor as the pointer moves (for example to an I-beam over
/// text). While a drawing tool is active that would fight with the tool's own cursor, so these
/// overrides substitute `drawingCursor` whenever it is set.
final class CanvasPDFView: PDFView {
    var drawingCursor: NSCursor?

    /// Offered every key press first; returns true when it has dealt with the key.
    /// (The PDF view holds keyboard focus, so this is where Delete and Esc arrive.)
    var keyHandler: ((NSEvent) -> Bool)?

    override func keyDown(with event: NSEvent) {
        if keyHandler?(event) == true { return }
        super.keyDown(with: event)
    }

    override func setCursorFor(_ area: PDFAreaOfInterest) {
        if let drawingCursor {
            drawingCursor.set()
        } else {
            super.setCursorFor(area)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        if let drawingCursor {
            drawingCursor.set()
        } else {
            super.mouseMoved(with: event)
        }
    }
}
