import AppKit
import PDFKit

/// The ready-made shapes that can be inserted from the toolbar.
enum ShapeKind: String, CaseIterable, Identifiable {
    case triangle
    case rectangle
    case square
    case circle
    case grid
    case axes

    var id: String { rawValue }

    var title: String {
        switch self {
        case .triangle: return "Triangle"
        case .rectangle: return "Rectangle"
        case .square: return "Square"
        case .circle: return "Circle"
        case .grid: return "Grid Lines"
        case .axes: return "X-Y Plane"
        }
    }

    /// SF Symbols name for the menu icon.
    var symbolName: String {
        switch self {
        case .triangle: return "triangle"
        case .rectangle: return "rectangle"
        case .square: return "square"
        case .circle: return "circle"
        case .grid: return "grid"
        case .axes: return "chart.xyaxis.line"
        }
    }

    /// Size of a newly inserted shape, in PDF points, as seen upright on screen.
    var defaultSize: CGSize {
        switch self {
        case .triangle: return CGSize(width: 140, height: 120)
        case .rectangle: return CGSize(width: 170, height: 110)
        case .square: return CGSize(width: 120, height: 120)
        case .circle: return CGSize(width: 120, height: 120)
        case .grid: return CGSize(width: 144, height: 144)
        case .axes: return CGSize(width: 220, height: 220)
        }
    }
}

/// What a shape annotation remembers about itself, so it can be redrawn crisply at a new size
/// instead of being stretched (stretching would distort the axis labels and arrowheads).
struct ShapeSpec: Equatable {
    let kind: ShapeKind
    /// Quarter turns anticlockwise between the shape's own "up" and the page's. Non-zero only on
    /// pages that are stored rotated, where the shape must still look upright on screen.
    let quarterTurns: Int

    init(kind: ShapeKind, quarterTurns: Int) {
        self.kind = kind
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
    }

    /// Text form stored in the PDF, for example "axes;1".
    var tag: String { "\(kind.rawValue);\(quarterTurns)" }

    init?(tag: String) {
        let parts = tag.split(separator: ";")
        guard parts.count == 2,
              let kind = ShapeKind(rawValue: String(parts[0])),
              let turns = Int(parts[1])
        else { return nil }
        self.init(kind: kind, quarterTurns: turns)
    }
}

/// Builds shapes as PDF ink annotations.
///
/// A shape is stored exactly like a pen stroke (an "ink" annotation holding several lines), so
/// the eraser, Move tool, undo and other PDF apps all treat it the same way as handwriting. One
/// extra private entry in the annotation (`/PDFWriterShape`) records which shape it is; other
/// apps ignore it.
enum ShapeTemplate {
    static let key = PDFAnnotationKey(rawValue: "/PDFWriterShape")

    /// Columns and rows in the grid template.
    static let gridCells = 6

    /// Smallest side a shape can be resized to, in PDF points.
    static let minimumSide: CGFloat = 12

    static func spec(of annotation: PDFAnnotation) -> ShapeSpec? {
        guard let tag = annotation.value(forAnnotationKey: key) as? String else { return nil }
        return ShapeSpec(tag: tag)
    }

    static func tag(_ annotation: PDFAnnotation, with spec: ShapeSpec) {
        annotation.setValue(spec.tag, forAnnotationKey: key)
    }

    static func makeAnnotation(spec: ShapeSpec, in rect: CGRect, color: NSColor, width: CGFloat) -> PDFAnnotation? {
        guard let annotation = InkStroke.makeAnnotation(polylines: polylines(for: spec, in: rect),
                                                        color: color,
                                                        width: width)
        else { return nil }
        tag(annotation, with: spec)
        return annotation
    }

    /// The lines of a shape that exactly fills `rect` (page coordinates).
    static func polylines(for spec: ShapeSpec, in rect: CGRect) -> [[CGPoint]] {
        // Draw the shape upright in its own frame, then turn it into place on the page.
        let turned = spec.quarterTurns % 2 != 0
        let size = turned ? CGSize(width: rect.height, height: rect.width) : rect.size
        return uprightPolylines(for: spec.kind, size: size).map { polyline in
            polyline.map { place($0, turns: spec.quarterTurns, in: rect) }
        }
    }

    /// Turns a point from the shape's upright frame into page coordinates.
    private static func place(_ point: CGPoint, turns: Int, in rect: CGRect) -> CGPoint {
        switch turns {
        case 1: return CGPoint(x: rect.maxX - point.y, y: rect.minY + point.x)
        case 2: return CGPoint(x: rect.maxX - point.x, y: rect.maxY - point.y)
        case 3: return CGPoint(x: rect.minX + point.y, y: rect.maxY - point.x)
        default: return CGPoint(x: rect.minX + point.x, y: rect.minY + point.y)
        }
    }

    // MARK: Shapes, drawn upright with the origin at the bottom-left

    private static func uprightPolylines(for kind: ShapeKind, size: CGSize) -> [[CGPoint]] {
        let w = size.width, h = size.height
        switch kind {
        case .triangle:
            return [[CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w / 2, y: h), CGPoint(x: 0, y: 0)]]

        case .rectangle, .square:
            return [[CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h),
                     CGPoint(x: 0, y: h), CGPoint(x: 0, y: 0)]]

        case .circle:
            return [ellipse(width: w, height: h)]

        case .grid:
            var lines: [[CGPoint]] = []
            for index in 0...gridCells {
                let fraction = CGFloat(index) / CGFloat(gridCells)
                lines.append([CGPoint(x: w * fraction, y: 0), CGPoint(x: w * fraction, y: h)])
                lines.append([CGPoint(x: 0, y: h * fraction), CGPoint(x: w, y: h * fraction)])
            }
            return lines

        case .axes:
            return axes(width: w, height: h)
        }
    }

    /// An ellipse as short straight segments (ink annotations store points, not curves).
    private static func ellipse(width: CGFloat, height: CGFloat) -> [CGPoint] {
        // More segments for larger shapes, so the outline never looks faceted.
        // A multiple of four puts a point exactly at the top, bottom, left and right, so the
        // outline touches all four sides of its frame.
        let segments = max(48, min(240, Int(max(width, height)))) / 4 * 4
        var points: [CGPoint] = []
        for index in 0..<segments {
            let angle = 2 * CGFloat.pi * CGFloat(index) / CGFloat(segments)
            points.append(CGPoint(x: width / 2 + width / 2 * cos(angle),
                                  y: height / 2 + height / 2 * sin(angle)))
        }
        points.append(points[0])
        return points
    }

    /// Two axes crossing at the centre, with arrowheads, evenly spaced tick marks and the
    /// letters x and y. Everything stays inside the frame so the frame is the shape's true size.
    private static func axes(width w: CGFloat, height h: CGFloat) -> [[CGPoint]] {
        let cx = w / 2, cy = h / 2
        let short = min(w, h)
        func scaled(_ fraction: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            min(max(short * fraction, low), high)
        }
        let arrow = scaled(0.045, 4, 9)        // arrowhead length
        let barb = arrow * 0.45                // arrowhead half-width
        let tick = scaled(0.015, 2, 4)         // tick half-length
        let letterHeight = scaled(0.05, 5, 9)
        let letterWidth = letterHeight * 0.8

        var lines: [[CGPoint]] = [
            [CGPoint(x: 0, y: cy), CGPoint(x: w, y: cy)],
            [CGPoint(x: cx, y: 0), CGPoint(x: cx, y: h)],
            [CGPoint(x: w - arrow, y: cy + barb), CGPoint(x: w, y: cy), CGPoint(x: w - arrow, y: cy - barb)],
            [CGPoint(x: cx - barb, y: h - arrow), CGPoint(x: cx, y: h), CGPoint(x: cx + barb, y: h - arrow)],
        ]

        // One unit is the same length on both axes: five units fit on the shorter half-axis,
        // and the longer one gets as many as fit.
        let roomX = cx - arrow * 1.8, roomY = cy - arrow * 1.8
        let unit = min(roomX, roomY) / 5
        if unit >= 3 {
            let countX = min(60, Int((roomX / unit + 0.001).rounded(.down)))
            let countY = min(60, Int((roomY / unit + 0.001).rounded(.down)))
            for step in 1...max(countX, 1) where step <= countX {
                for x in [cx + CGFloat(step) * unit, cx - CGFloat(step) * unit] {
                    lines.append([CGPoint(x: x, y: cy - tick), CGPoint(x: x, y: cy + tick)])
                }
            }
            for step in 1...max(countY, 1) where step <= countY {
                for y in [cy + CGFloat(step) * unit, cy - CGFloat(step) * unit] {
                    lines.append([CGPoint(x: cx - tick, y: y), CGPoint(x: cx + tick, y: y)])
                }
            }
        }

        // The letter "x": two crossing strokes, just below the arrow of the horizontal axis.
        // (Letters are left out of a shape too small to hold them.)
        let xLeft = w - letterWidth, xBottom = cy - barb - 2.5 - letterHeight
        if xBottom >= 0 {
            lines.append([CGPoint(x: xLeft, y: xBottom), CGPoint(x: xLeft + letterWidth, y: xBottom + letterHeight)])
            lines.append([CGPoint(x: xLeft, y: xBottom + letterHeight), CGPoint(x: xLeft + letterWidth, y: xBottom)])
        }

        // The letter "y": a long stroke with a tail, and a short stroke meeting it, just left of
        // the arrow of the vertical axis.
        let yLeft = cx - barb - 3 - letterWidth, yTop = h
        let yBase = yTop - letterHeight
        if yLeft >= 0 {
            lines.append([CGPoint(x: yLeft + letterWidth, y: yTop),
                          CGPoint(x: yLeft + letterWidth * 0.25, y: yBase - letterHeight * 0.45)])
            lines.append([CGPoint(x: yLeft, y: yTop),
                          CGPoint(x: yLeft + letterWidth * 0.586, y: yBase + letterHeight * 0.2)])
        }
        return lines
    }
}
