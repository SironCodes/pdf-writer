import AppKit
import QuartzCore

/// Where the on-screen ruler is, and the arithmetic for snapping strokes to its edges.
///
/// The ruler lives in the window (overlay view coordinates), not on the page: like a real
/// straightedge laid on top, it stays put while the page scrolls and zooms beneath it.
struct RulerGeometry {
    /// Centre of the ruler.
    var center: CGPoint
    /// Rotation in radians, anticlockwise. Zero is horizontal.
    var angle: CGFloat

    static let length: CGFloat = 560
    static let thickness: CGFloat = 54
    /// Dragging within this distance of either end rotates the ruler; elsewhere it moves it.
    static let rotateZone: CGFloat = 70
    /// A stroke that starts within this distance outside a long edge is drawn along that edge.
    static let snapDistance: CGFloat = 16
    /// A stroke that starts this little way inside an edge still counts as on the edge, so a pen
    /// placed right on the edge draws a line rather than grabbing the ruler.
    static let edgeGrace: CGFloat = 4

    enum Region {
        case move
        case rotate
    }

    /// A point in the ruler's own frame: `x` runs along its length from the centre, `y` across it.
    func local(_ point: CGPoint) -> CGPoint {
        let dx: CGFloat = point.x - center.x
        let dy: CGFloat = point.y - center.y
        let c: CGFloat = cos(angle), s: CGFloat = sin(angle)
        return CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
    }

    /// The reverse of `local`: a point given along (`u`) and across (`v`) the ruler.
    func point(u: CGFloat, v: CGFloat) -> CGPoint {
        let c: CGFloat = cos(angle), s: CGFloat = sin(angle)
        return CGPoint(x: center.x + u * c - v * s, y: center.y + u * s + v * c)
    }

    /// Which part of the ruler's body is under `point`, or nil when the point is off the body.
    func region(at point: CGPoint) -> Region? {
        let p = local(point)
        guard abs(p.x) <= Self.length / 2, abs(p.y) < Self.thickness / 2 - Self.edgeGrace else { return nil }
        return abs(p.x) > Self.length / 2 - Self.rotateZone ? .rotate : .move
    }

    /// If `point` is on or just outside one of the two long edges, which one: +1 or −1.
    func snapSide(at point: CGPoint) -> CGFloat? {
        let p = local(point)
        let half = Self.thickness / 2
        guard abs(p.x) <= Self.length / 2,
              abs(p.y) >= half - Self.edgeGrace,
              abs(p.y) <= half + Self.snapDistance
        else { return nil }
        return p.y >= 0 ? 1 : -1
    }

    /// The straight line a pen makes when run along an edge between `uMin` and `uMax`. The line
    /// sits half an ink width outside the edge, so the ink touches the ruler without going under it.
    func edgeLine(side: CGFloat, uMin: CGFloat, uMax: CGFloat, inkWidth: CGFloat) -> (start: CGPoint, end: CGPoint) {
        let v = side * (Self.thickness / 2 + inkWidth / 2)
        return (point(u: uMin, v: v), point(u: uMax, v: v))
    }

    /// Rounds an angle to the nearest 45° when it is within 3° of it, which makes exactly
    /// horizontal, vertical and diagonal easy to hit.
    static func snappedAngle(_ angle: CGFloat) -> CGFloat {
        let step = CGFloat.pi / 4
        let nearest = (angle / step).rounded() * step
        return abs(angle - nearest) <= 3 * .pi / 180 ? nearest : angle
    }

    /// The angle shown on the ruler, 0–179 degrees (a ruler looks the same turned half way round).
    var displayDegrees: Int {
        let degrees = Int((angle * 180 / .pi).rounded())
        return ((degrees % 180) + 180) % 180
    }
}

/// Draws the ruler: a see-through body, centimetre marks along both edges, a grip ring at each
/// end (drag there to rotate) and the current angle.
final class RulerLayer: CALayer {
    private let body = CAShapeLayer()
    private let ticks = CAShapeLayer()
    private let grips = CAShapeLayer()
    private let label = CATextLayer()
    private var drawnSpacing: CGFloat = -1

    override init() {
        super.init()
        let size = CGSize(width: RulerGeometry.length, height: RulerGeometry.thickness)
        bounds = CGRect(origin: .zero, size: size)

        let ink = NSColor(white: 0.15, alpha: 0.8).cgColor

        body.path = CGPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), cornerWidth: 6, cornerHeight: 6, transform: nil)
        // See-through, so the page stays readable underneath.
        body.fillColor = NSColor(srgbRed: 0.55, green: 0.62, blue: 0.72, alpha: 0.32).cgColor
        body.strokeColor = ink
        body.lineWidth = 1

        ticks.fillColor = nil
        ticks.strokeColor = ink
        ticks.lineWidth = 1

        let gripPath = CGMutablePath()
        for x in [RulerGeometry.rotateZone / 2, size.width - RulerGeometry.rotateZone / 2] {
            gripPath.addEllipse(in: CGRect(x: x - 7, y: size.height / 2 - 7, width: 14, height: 14))
        }
        grips.path = gripPath
        grips.fillColor = NSColor(white: 1, alpha: 0.6).cgColor
        grips.strokeColor = ink
        grips.lineWidth = 1.5

        label.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        label.fontSize = 12
        label.alignmentMode = .center
        label.foregroundColor = NSColor(white: 0.1, alpha: 1).cgColor
        label.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        label.frame = CGRect(x: size.width / 2 - 40, y: size.height / 2 - 8, width: 80, height: 16)

        for layer in [body, ticks, grips, label] as [CALayer] {
            layer.frame = layer === label ? label.frame : bounds
            addSublayer(layer)
        }
    }

    /// Core Animation makes copies of layers with this initialiser while animating.
    override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RulerLayer is created in code.")
    }

    /// Moves and turns the ruler, and redraws its marks if the zoom has changed.
    /// `centimetreSpacing` is the on-screen length of one centimetre on the page.
    func update(geometry: RulerGeometry, centimetreSpacing: CGFloat) {
        // Without this, Core Animation would glide the ruler to its new place instead of
        // keeping it under the pen.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        position = geometry.center
        // A ruler looks the same turned half way round, so draw it within a quarter turn of
        // level: that keeps the angle readout the right way up.
        var upright = geometry.angle.truncatingRemainder(dividingBy: .pi)
        if upright > .pi / 2 { upright -= .pi } else if upright <= -.pi / 2 { upright += .pi }
        setAffineTransform(CGAffineTransform(rotationAngle: upright))
        label.string = "\(geometry.displayDegrees)°"
        if abs(centimetreSpacing - drawnSpacing) > 0.01 {
            drawnSpacing = centimetreSpacing
            ticks.path = Self.tickPath(centimetreSpacing: centimetreSpacing)
        }
        CATransaction.commit()
    }

    /// Marks at every centimetre, plus half-centimetres and millimetres when zoomed in far
    /// enough for them to be told apart. They measure distance on the page at the current zoom.
    private static func tickPath(centimetreSpacing: CGFloat) -> CGPath {
        let path = CGMutablePath()
        guard centimetreSpacing >= 5 else { return path }   // too zoomed out to show any marks

        let height = RulerGeometry.thickness
        let showHalves = centimetreSpacing >= 14
        let showMillimetres = centimetreSpacing >= 40
        let step = showMillimetres ? centimetreSpacing / 10 : (showHalves ? centimetreSpacing / 2 : centimetreSpacing)
        let stepsPerCentimetre = showMillimetres ? 10 : (showHalves ? 2 : 1)

        var index = 0
        while CGFloat(index) * step <= RulerGeometry.length, index < 4000 {
            let x = CGFloat(index) * step
            let tickLength: CGFloat
            if index % stepsPerCentimetre == 0 {
                tickLength = 10
            } else if showMillimetres && index % 5 == 0 {
                tickLength = 7
            } else {
                tickLength = showMillimetres ? 4 : 6
            }
            path.move(to: CGPoint(x: x, y: 0))
            path.addLine(to: CGPoint(x: x, y: tickLength))
            path.move(to: CGPoint(x: x, y: height))
            path.addLine(to: CGPoint(x: x, y: height - tickLength))
            index += 1
        }
        return path
    }
}
