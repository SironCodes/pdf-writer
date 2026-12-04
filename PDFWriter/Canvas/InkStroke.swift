import AppKit
import PDFKit

/// Converts between drawn points and PDF ink annotations.
enum InkStroke {
    /// PDFKit reports an ink annotation's type as "Ink".
    static func isInk(_ annotation: PDFAnnotation) -> Bool {
        annotation.type?.caseInsensitiveCompare("Ink") == .orderedSame
    }

    /// Builds an ink annotation from one stroke's points, given in page coordinates.
    /// The width comes only from the tool setting; pen pressure is never used.
    static func makeAnnotation(points: [CGPoint], color: NSColor, width: CGFloat) -> PDFAnnotation? {
        makeAnnotation(polylines: [points], color: color, width: width)
    }

    /// Builds one ink annotation holding several separate lines (a shape, for example).
    static func makeAnnotation(polylines: [[CGPoint]], color: NSColor, width: CGFloat) -> PDFAnnotation? {
        let lines = polylines.filter { !$0.isEmpty }
        guard let extents = Geometry.extents(of: lines) else { return nil }

        // Pad by half the line width (plus a little) so thick strokes are not clipped at the edges.
        let padding = width / 2 + 1
        let bounds = extents.insetBy(dx: -padding, dy: -padding)

        // PDFKit expects an ink annotation's path relative to the annotation's own origin,
        // not to the page.
        func local(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x - bounds.minX, y: point.y - bounds.minY)
        }

        let annotation = PDFAnnotation(bounds: bounds, forType: .ink, withProperties: nil)
        for line in lines {
            let path = NSBezierPath()
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.move(to: local(line[0]))
            if line.count == 1 {
                // A tap: a near-zero-length line, which round line caps render as a dot.
                path.line(to: local(CGPoint(x: line[0].x + 0.01, y: line[0].y)))
            } else {
                for point in line.dropFirst() {
                    path.line(to: local(point))
                }
            }
            annotation.add(path)
        }
        annotation.color = color
        let border = PDFBorder()
        border.lineWidth = width
        annotation.border = border
        return annotation
    }

    /// The annotation's colour. Read this way because an annotation loaded from a file may
    /// have no colour at all, and PDFKit's own `color` property crashes in Swift when it is
    /// missing.
    static func color(of annotation: PDFAnnotation) -> NSColor {
        (annotation.value(forKey: "color") as? NSColor) ?? .black
    }

    /// The line width of an ink annotation, in PDF points.
    static func width(of annotation: PDFAnnotation) -> CGFloat {
        annotation.border?.lineWidth ?? 1
    }

    /// The rectangle that just contains the annotation's lines, ignoring their thickness.
    /// This is the frame the Move tool shows and resizes.
    static func frame(of annotation: PDFAnnotation) -> CGRect {
        Geometry.extents(of: pagePolylines(of: annotation)) ?? annotation.bounds
    }

    /// The annotation's strokes as lists of straight segments in page coordinates.
    /// Curves (from other apps, or from smoothing in a later phase) are flattened first.
    static func pagePolylines(of annotation: PDFAnnotation) -> [[CGPoint]] {
        guard let paths = annotation.paths else { return [] }
        let origin = annotation.bounds.origin
        var polylines: [[CGPoint]] = []

        for path in paths {
            let flat = path.flattened
            var current: [CGPoint] = []
            var points = [NSPoint](repeating: .zero, count: 3)

            for index in 0..<flat.elementCount {
                switch flat.element(at: index, associatedPoints: &points) {
                case .moveTo:
                    if !current.isEmpty { polylines.append(current) }
                    current = [CGPoint(x: points[0].x + origin.x, y: points[0].y + origin.y)]
                case .lineTo:
                    current.append(CGPoint(x: points[0].x + origin.x, y: points[0].y + origin.y))
                case .closePath:
                    if let start = current.first { current.append(start) }
                default:
                    // Flattened paths contain no curve elements.
                    break
                }
            }
            if !current.isEmpty { polylines.append(current) }
        }
        return polylines
    }
}
