import CoreGraphics

/// Collects the points of a stroke while it is being drawn and, when smoothing is on, turns
/// them into a smooth curve. All coordinates are in page space.
///
/// Smoothing has two parts:
/// 1. A light low-pass filter: each new point is moved only part of the way from the previous
///    smoothed point towards the pen. That removes hand and sensor jitter.
/// 2. Curves instead of corners: the path runs through the midpoints between successive
///    points, using each real point as the "control point" that bends the curve.
///
/// The same geometry is used for the live preview and for the saved stroke, so what is drawn is
/// exactly what is kept.
struct StrokeBuilder {
    let smoothing: Bool

    /// How far a smoothed point moves towards the pen (0–1). Higher follows the pen more
    /// closely; lower is smoother but lags further behind.
    private static let filterStrength: CGFloat = 0.55

    /// Largest allowed gap, in points, between a curve and the straight segments that replace
    /// it when the stroke is saved. Far below what is visible.
    private static let flattenTolerance: CGFloat = 0.05

    /// Latest real pen position.
    private var lastRaw: CGPoint
    /// Points the curve is built from: the raw points, or the filtered ones when smoothing.
    private var points: [CGPoint]
    /// The part of the path that will no longer change.
    private let committed = CGMutablePath()

    init(start: CGPoint, smoothing: Bool) {
        self.smoothing = smoothing
        lastRaw = start
        points = [start]
        committed.move(to: start)
    }

    mutating func add(_ point: CGPoint) {
        lastRaw = point
        guard smoothing else {
            points.append(point)
            committed.addLine(to: point)
            return
        }

        let previous = points[points.count - 1]
        let filtered = CGPoint(x: previous.x + (point.x - previous.x) * Self.filterStrength,
                               y: previous.y + (point.y - previous.y) * Self.filterStrength)
        points.append(filtered)

        let midpoint = CGPoint(x: (previous.x + filtered.x) / 2, y: (previous.y + filtered.y) / 2)
        if points.count == 2 {
            committed.addLine(to: midpoint)
        } else {
            committed.addQuadCurve(to: midpoint, control: previous)
        }
    }

    /// The stroke so far, including the short tail up to the pen's real position so the ink
    /// never appears to trail behind the pen.
    var path: CGPath {
        let result = committed.mutableCopy() ?? CGMutablePath()
        if smoothing, points.count > 1 {
            result.addLine(to: points[points.count - 1])
        }
        if points.count == 1 || smoothing {
            // For a single point this zero-length line is what makes round caps draw a dot.
            result.addLine(to: lastRaw)
        }
        return result
    }

    /// The finished stroke as straight segments, ready to store in a PDF ink annotation.
    /// (PDF ink annotations store points, not curves, so curves are sampled finely here.)
    func polyline() -> [CGPoint] {
        guard points.count > 1 else { return [points[0]] }
        return Self.flatten(path, tolerance: Self.flattenTolerance)
    }

    // MARK: Flattening

    static func flatten(_ path: CGPath, tolerance: CGFloat) -> [CGPoint] {
        var result: [CGPoint] = []
        var current = CGPoint.zero

        func append(_ point: CGPoint) {
            if let last = result.last, last == point { return }
            result.append(point)
        }

        path.applyWithBlock { elementPointer in
            let element = elementPointer.pointee
            switch element.type {
            case .moveToPoint, .addLineToPoint:
                current = element.points[0]
                append(current)

            case .addQuadCurveToPoint:
                let start = current
                let control: CGPoint = element.points[0]
                let end: CGPoint = element.points[1]
                for point in sampleQuad(from: start, control: control, to: end, tolerance: tolerance) {
                    append(point)
                }
                current = end

            case .addCurveToPoint:
                // Not produced by this builder; sampled at a fixed rate for completeness.
                let start = current
                let control1: CGPoint = element.points[0]
                let control2: CGPoint = element.points[1]
                let end: CGPoint = element.points[2]
                for point in sampleCubic(from: start, control1: control1, control2: control2, to: end) {
                    append(point)
                }
                current = end

            case .closeSubpath:
                break

            @unknown default:
                break
            }
        }
        return result
    }

    private static func sampleQuad(from start: CGPoint,
                                   control: CGPoint,
                                   to end: CGPoint,
                                   tolerance: CGFloat) -> [CGPoint] {
        // For a quadratic curve split into n equal steps, the largest gap between the curve and
        // its chords is |start − 2·control + end| / (4·n²). Solve for n.
        let bendX: CGFloat = start.x - 2 * control.x + end.x
        let bendY: CGFloat = start.y - 2 * control.y + end.y
        let bend: CGFloat = hypot(bendX, bendY)
        let needed: CGFloat = (bend / (4 * tolerance)).squareRoot().rounded(.up)
        let steps: Int = max(1, min(64, Int(needed)))

        var points: [CGPoint] = []
        for step in 1...steps {
            let t: CGFloat = CGFloat(step) / CGFloat(steps)
            let u: CGFloat = 1 - t
            let x: CGFloat = u * u * start.x + 2 * u * t * control.x + t * t * end.x
            let y: CGFloat = u * u * start.y + 2 * u * t * control.y + t * t * end.y
            points.append(CGPoint(x: x, y: y))
        }
        return points
    }

    private static func sampleCubic(from start: CGPoint,
                                    control1: CGPoint,
                                    control2: CGPoint,
                                    to end: CGPoint) -> [CGPoint] {
        let steps = 24
        var points: [CGPoint] = []
        for step in 1...steps {
            let t: CGFloat = CGFloat(step) / CGFloat(steps)
            let u: CGFloat = 1 - t
            let a: CGFloat = u * u * u
            let b: CGFloat = 3 * u * u * t
            let c: CGFloat = 3 * u * t * t
            let d: CGFloat = t * t * t
            let x: CGFloat = a * start.x + b * control1.x + c * control2.x + d * end.x
            let y: CGFloat = a * start.y + b * control1.y + c * control2.y + d * end.y
            points.append(CGPoint(x: x, y: y))
        }
        return points
    }
}
