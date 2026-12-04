import CoreGraphics

/// One of the eight small squares around a selected stroke or shape.
///
/// `dx` and `dy` say which side it sits on: −1 is the low side, +1 the high side, 0 the middle.
/// Corner handles (both non-zero) resize in proportion; edge handles stretch one direction only.
/// That gives both behaviours without a modifier key, which matters when the other hand is not
/// on the keyboard.
struct ResizeHandle: Equatable {
    let dx: Int
    let dy: Int

    /// A width or height below this is treated as zero (a perfectly horizontal line has no
    /// height to scale).
    static let flat: CGFloat = 0.5

    static let all: [ResizeHandle] = [
        ResizeHandle(dx: -1, dy: -1), ResizeHandle(dx: 0, dy: -1), ResizeHandle(dx: 1, dy: -1),
        ResizeHandle(dx: -1, dy: 0), ResizeHandle(dx: 1, dy: 0),
        ResizeHandle(dx: -1, dy: 1), ResizeHandle(dx: 0, dy: 1), ResizeHandle(dx: 1, dy: 1),
    ]

    /// The handles that make sense for a frame: none for a dot, two for a flat line.
    static func available(for frame: CGRect) -> [ResizeHandle] {
        let flatWidth = frame.width < flat, flatHeight = frame.height < flat
        if flatWidth && flatHeight { return [] }
        if flatHeight { return [ResizeHandle(dx: -1, dy: 0), ResizeHandle(dx: 1, dy: 0)] }
        if flatWidth { return [ResizeHandle(dx: 0, dy: -1), ResizeHandle(dx: 0, dy: 1)] }
        return all
    }

    /// Where this handle sits on a frame.
    func point(on frame: CGRect) -> CGPoint {
        CGPoint(x: dx < 0 ? frame.minX : (dx > 0 ? frame.maxX : frame.midX),
                y: dy < 0 ? frame.minY : (dy > 0 ? frame.maxY : frame.midY))
    }

    /// The frame after dragging this handle to `point`. The opposite side stays where it is, the
    /// result never leaves `limits` (the page) and never gets smaller than `minimumSide`.
    func resized(_ frame: CGRect, toward point: CGPoint, within limits: CGRect, minimumSide: CGFloat) -> CGRect {
        let flatWidth = frame.width < Self.flat, flatHeight = frame.height < Self.flat

        if dx != 0 && dy != 0 {
            // Corner: one scale factor for both directions, measured from the opposite corner.
            let anchor = CGPoint(x: dx > 0 ? frame.minX : frame.maxX,
                                 y: dy > 0 ? frame.minY : frame.maxY)
            let reachX: CGFloat = max((point.x - anchor.x) * CGFloat(dx), 0)
            let reachY: CGFloat = max((point.y - anchor.y) * CGFloat(dy), 0)
            let roomX: CGFloat = max(dx > 0 ? limits.maxX - anchor.x : anchor.x - limits.minX, 0)
            let roomY: CGFloat = max(dy > 0 ? limits.maxY - anchor.y : anchor.y - limits.minY, 0)

            var scale: CGFloat = 0
            var largest = CGFloat.greatestFiniteMagnitude
            if !flatWidth {
                scale = max(scale, reachX / frame.width)
                largest = min(largest, roomX / frame.width)
            }
            if !flatHeight {
                scale = max(scale, reachY / frame.height)
                largest = min(largest, roomY / frame.height)
            }
            let smallest: CGFloat = minimumSide / max(frame.width, frame.height)
            scale = min(max(scale, smallest), largest)

            let width: CGFloat = flatWidth ? frame.width : frame.width * scale
            let height: CGFloat = flatHeight ? frame.height : frame.height * scale
            return CGRect(x: dx > 0 ? anchor.x : anchor.x - width,
                          y: dy > 0 ? anchor.y : anchor.y - height,
                          width: width,
                          height: height)
        }

        // Edge: move one side only.
        var minX = frame.minX, maxX = frame.maxX, minY = frame.minY, maxY = frame.maxY
        if !flatWidth {
            if dx > 0 { maxX = min(max(point.x, minX + minimumSide), max(limits.maxX, minX + minimumSide)) }
            if dx < 0 { minX = max(min(point.x, maxX - minimumSide), min(limits.minX, maxX - minimumSide)) }
        }
        if !flatHeight {
            if dy > 0 { maxY = min(max(point.y, minY + minimumSide), max(limits.maxY, minY + minimumSide)) }
            if dy < 0 { minY = max(min(point.y, maxY - minimumSide), min(limits.minY, maxY - minimumSide)) }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Stretches points from one frame to another. A flat direction is moved, never scaled.
    static func scale(_ polylines: [[CGPoint]], from old: CGRect, to new: CGRect) -> [[CGPoint]] {
        let scaleX: CGFloat = old.width < flat ? 1 : new.width / old.width
        let scaleY: CGFloat = old.height < flat ? 1 : new.height / old.height
        return polylines.map { polyline in
            polyline.map { point in
                CGPoint(x: new.minX + (point.x - old.minX) * scaleX,
                        y: new.minY + (point.y - old.minY) * scaleY)
            }
        }
    }
}
