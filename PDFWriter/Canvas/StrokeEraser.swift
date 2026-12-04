import AppKit
import PDFKit

/// Hit-testing for the stroke eraser: finds the annotations touched by an eraser movement.
/// It erases pen and freehand-highlighter strokes, shapes, text boxes, text highlights and
/// unsaved redaction boxes.
enum StrokeEraser {
    /// Annotations on `page` that come within `radius` of the eraser's path from `start` to
    /// `end` (page coordinates). Testing the whole movement, rather than only its end point,
    /// means a fast swipe cannot jump over a stroke.
    static func hits(on page: PDFPage,
                     from start: CGPoint,
                     to end: CGPoint,
                     radius: CGFloat,
                     mode: EraserMode = .everything) -> [PDFAnnotation] {
        let sweep = CGRect(x: min(start.x, end.x),
                           y: min(start.y, end.y),
                           width: abs(end.x - start.x),
                           height: abs(end.y - start.y))

        return page.annotations.filter { annotation in
            guard allows(annotation, in: mode) else { return false }
            if InkStroke.isInk(annotation) {
                return inkIsHit(annotation, sweep: sweep, start: start, end: end, radius: radius)
            }
            if annotation is RedactionMarkAnnotation || TextBox.isText(annotation) || ImageStamp.isImage(annotation) {
                return segment(start, end, touches: annotation.bounds.insetBy(dx: -radius, dy: -radius))
            }
            if TextHighlight.isHighlight(annotation) {
                return TextHighlight.rects(of: annotation).contains { rect in
                    segment(start, end, touches: rect.insetBy(dx: -radius, dy: -radius))
                }
            }
            return false
        }
    }

    /// Whether the eraser, in the given mode, may remove this annotation at all.
    static func allows(_ annotation: PDFAnnotation, in mode: EraserMode) -> Bool {
        // Handwriting is ink that is not one of the shape templates.
        let isHandwriting = InkStroke.isInk(annotation) && ShapeTemplate.spec(of: annotation) == nil
        switch mode {
        case .everything: return true
        case .partial: return InkStroke.isInk(annotation)
        case .strokes: return isHandwriting
        case .objects: return !isHandwriting
        }
    }

    // MARK: Partial erasing

    /// What is left of an ink annotation after the eraser moves from `start` to `end`: its
    /// lines with the stretches within `radius` of that movement cut out. Each returned line is
    /// one surviving piece. Returns nil when the eraser did not touch the annotation.
    ///
    /// Ink is stored as points joined by straight segments. A segment far from the eraser is
    /// kept whole. One near it is examined in short steps, and the steps the eraser covers are
    /// dropped; the points either side become the ends of two separate pieces.
    static func cut(_ annotation: PDFAnnotation, from start: CGPoint, to end: CGPoint, radius: CGFloat) -> [[CGPoint]]? {
        let reach = radius + InkStroke.width(of: annotation) / 2
        let sweep = CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
                           width: abs(end.x - start.x), height: abs(end.y - start.y))
        guard annotation.bounds.insetBy(dx: -reach, dy: -reach).intersects(sweep) else { return nil }

        // Short enough steps that the cut edge follows the eraser's round shape.
        let stepLength = max(reach / 4, 0.25)
        var pieces: [[CGPoint]] = []
        var changed = false

        for polyline in InkStroke.pagePolylines(of: annotation) {
            if polyline.count == 1 {
                if distance(from: polyline[0], toSegment: start, end) <= reach {
                    changed = true          // a dot under the eraser simply goes
                } else {
                    pieces.append(polyline)
                }
                continue
            }

            var piece: [CGPoint] = []
            func add(_ point: CGPoint) {
                if piece.last != point { piece.append(point) }
            }
            func endPiece() {
                // A single leftover point is a speck, not a stroke: drop it.
                if piece.count >= 2 { pieces.append(piece) }
                piece = []
            }

            for index in 1..<polyline.count {
                let a = polyline[index - 1], b = polyline[index]
                if segmentDistance(start, end, a, b) > reach {
                    add(a)
                    add(b)
                    continue
                }
                let length = hypot(b.x - a.x, b.y - a.y)
                let steps = max(1, Int((length / stepLength).rounded(.up)))
                for step in 0...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let point = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
                    if distance(from: point, toSegment: start, end) <= reach {
                        changed = true
                        endPiece()
                    } else {
                        add(point)
                    }
                }
            }
            endPiece()
        }
        return changed ? pieces : nil
    }

    private static func inkIsHit(_ annotation: PDFAnnotation,
                                 sweep: CGRect,
                                 start: CGPoint,
                                 end: CGPoint,
                                 radius: CGFloat) -> Bool {
        let reach = radius + (annotation.border?.lineWidth ?? 1) / 2

        // Cheap rejection first: most strokes are nowhere near the eraser.
        guard annotation.bounds.insetBy(dx: -reach, dy: -reach).intersects(sweep) else { return false }

        for polyline in InkStroke.pagePolylines(of: annotation) {
            if polyline.count == 1 {
                if distance(from: polyline[0], toSegment: start, end) <= reach { return true }
                continue
            }
            for index in 1..<polyline.count
            where segmentDistance(start, end, polyline[index - 1], polyline[index]) <= reach {
                return true
            }
        }
        return false
    }

    // MARK: Geometry

    /// True when segment a–b lies inside or crosses `rect`.
    private static func segment(_ a: CGPoint, _ b: CGPoint, touches rect: CGRect) -> Bool {
        if rect.contains(a) || rect.contains(b) { return true }
        let corners = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                       CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)]
        for index in 0..<4 where segmentsIntersect(a, b, corners[index], corners[(index + 1) % 4]) {
            return true
        }
        return false
    }

    /// Shortest distance between segments a–b and c–d.
    private static func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> CGFloat {
        if segmentsIntersect(a, b, c, d) { return 0 }
        return min(distance(from: a, toSegment: c, d),
                   distance(from: b, toSegment: c, d),
                   distance(from: c, toSegment: a, b),
                   distance(from: d, toSegment: a, b))
    }

    private static func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        // Position of the closest point along the segment, clamped to its ends.
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// True when the segments properly cross. Touching and collinear cases are caught by the
    /// endpoint checks in the callers.
    private static func segmentsIntersect(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint) -> Bool {
        func cross(_ o: CGPoint, _ p: CGPoint, _ q: CGPoint) -> CGFloat {
            (p.x - o.x) * (q.y - o.y) - (p.y - o.y) * (q.x - o.x)
        }
        let d1 = cross(c, d, a), d2 = cross(c, d, b)
        let d3 = cross(a, b, c), d4 = cross(a, b, d)
        return ((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0))
            && ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))
    }
}
