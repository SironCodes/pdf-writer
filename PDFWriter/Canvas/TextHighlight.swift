import AppKit
import PDFKit

/// Text highlights: standard PDF "Highlight" annotations that follow lines of text.
enum TextHighlight {
    /// PDFKit reports a highlight annotation's type as "Highlight".
    static func isHighlight(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.caseInsensitiveCompare("Highlight") == .orderedSame
    }

    /// One rectangle per line of selected text, grouped by page (a selection can span pages).
    static func lineRects(for selection: PDFSelection) -> [(page: PDFPage, rects: [CGRect])] {
        var groups: [(page: PDFPage, rects: [CGRect])] = []
        for line in selection.selectionsByLine() {
            for page in line.pages {
                let rect = line.bounds(for: page)
                guard !rect.isNull, rect.width > 0.5, rect.height > 0.5 else { continue }
                if let index = groups.firstIndex(where: { $0.page === page }) {
                    groups[index].rects.append(rect)
                } else {
                    groups.append((page, [rect]))
                }
            }
        }
        return groups
    }

    /// One highlight annotation covering all the given line rectangles (page coordinates).
    /// Keeping a multi-line highlight as a single annotation means it is erased and undone as
    /// one unit.
    static func makeAnnotation(rects: [CGRect], color: NSColor) -> PDFAnnotation? {
        guard !rects.isEmpty else { return nil }
        let bounds = rects.reduce(CGRect.null) { $0.union($1) }
        let annotation = PDFAnnotation(bounds: bounds, forType: .highlight, withProperties: nil)
        annotation.color = color

        // A highlight is described by "quadrilateral points": four corners per line, in the
        // order top-left, top-right, bottom-left, bottom-right, relative to the annotation's
        // own origin.
        annotation.quadrilateralPoints = rects.flatMap { rect in
            [CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY),
             CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY)]
                .map { NSValue(point: NSPoint(x: $0.x - bounds.minX, y: $0.y - bounds.minY)) }
        }
        return annotation
    }

    /// The highlighted line rectangles of an annotation, in page coordinates.
    static func rects(of annotation: PDFAnnotation) -> [CGRect] {
        let origin = annotation.bounds.origin
        let points = (annotation.quadrilateralPoints ?? []).map { $0.pointValue }
        guard points.count >= 4 else { return [annotation.bounds] }

        var rects: [CGRect] = []
        for start in stride(from: 0, to: points.count - 3, by: 4) {
            let quad = points[start..<start + 4]
            let xs = quad.map(\.x), ys = quad.map(\.y)
            rects.append(CGRect(x: xs.min()! + origin.x,
                                y: ys.min()! + origin.y,
                                width: xs.max()! - xs.min()!,
                                height: ys.max()! - ys.min()!))
        }
        return rects
    }
}
