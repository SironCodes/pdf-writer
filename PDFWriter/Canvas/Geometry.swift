import CoreGraphics

/// Small geometry helpers shared by the drawing tools.
enum Geometry {
    static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        CGPoint(x: min(max(point.x, rect.minX), rect.maxX),
                y: min(max(point.y, rect.minY), rect.maxY))
    }

    /// The part of the straight segment a–b that lies inside `rect`, or nil when none of it does.
    ///
    /// Clamping each end separately would bend the line; this trims it along its own direction
    /// (the Liang–Barsky method: for each of the four sides, work out how far along the segment
    /// the crossing is, and keep the stretch that is inside all four).
    static func clip(from a: CGPoint, to b: CGPoint, in rect: CGRect) -> (start: CGPoint, end: CGPoint)? {
        let dx: CGFloat = b.x - a.x
        let dy: CGFloat = b.y - a.y
        var enter: CGFloat = 0
        var leave: CGFloat = 1

        let sides: [(direction: CGFloat, room: CGFloat)] = [
            (-dx, a.x - rect.minX),
            (dx, rect.maxX - a.x),
            (-dy, a.y - rect.minY),
            (dy, rect.maxY - a.y),
        ]
        for side in sides {
            if side.direction == 0 {
                // Parallel to this side: either always inside it or never.
                if side.room < 0 { return nil }
                continue
            }
            let crossing: CGFloat = side.room / side.direction
            if side.direction < 0 {
                if crossing > leave { return nil }
                enter = max(enter, crossing)
            } else {
                if crossing < enter { return nil }
                leave = min(leave, crossing)
            }
        }
        return (CGPoint(x: a.x + enter * dx, y: a.y + enter * dy),
                CGPoint(x: a.x + leave * dx, y: a.y + leave * dy))
    }

    /// The smallest rectangle containing every point, or nil when there are none.
    static func extents(of polylines: [[CGPoint]]) -> CGRect? {
        var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
        var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
        var found = false
        for polyline in polylines {
            for point in polyline {
                found = true
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
        }
        return found ? CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY) : nil
    }
}
