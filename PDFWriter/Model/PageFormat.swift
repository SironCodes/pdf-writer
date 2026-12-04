import AppKit

/// A page shape, described by its aspect ratio: width compared with height. "16:9" is a wide
/// page; "8.5:11" is US Letter upright.
struct PageFormat: Codable, Identifiable, Equatable {
    var name: String
    var width: Double
    var height: Double

    var id: String { "\(width):\(height)" }

    /// Width divided by height.
    var ratio: CGFloat { CGFloat(width / height) }

    /// For the menus, for example "Widescreen (16:9)".
    var title: String { name.isEmpty ? ratioText : "\(name) (\(ratioText))" }

    var ratioText: String { "\(Self.trim(width)):\(Self.trim(height))" }

    private static func trim(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
    }

    /// Longest side given to the first page of a brand-new document, in PDF points (the long
    /// side of US Letter).
    static let newDocumentLongSide: CGFloat = 792

    /// The size of the first page of a new document in this shape.
    var newDocumentSize: CGSize {
        ratio >= 1
            ? CGSize(width: Self.newDocumentLongSide, height: Self.newDocumentLongSide / ratio)
            : CGSize(width: Self.newDocumentLongSide * ratio, height: Self.newDocumentLongSide)
    }

    /// The suggested shapes. Paper sizes come upright and sideways; screen shapes are for
    /// slides and for notes read on a display.
    static let suggested: [PageFormat] = [
        PageFormat(name: "US Letter", width: 8.5, height: 11),
        PageFormat(name: "US Letter sideways", width: 11, height: 8.5),
        PageFormat(name: "A4", width: 210, height: 297),
        PageFormat(name: "A4 sideways", width: 297, height: 210),
        PageFormat(name: "US Legal", width: 8.5, height: 14),
        PageFormat(name: "Square", width: 1, height: 1),
        PageFormat(name: "Classic screen", width: 4, height: 3),
        PageFormat(name: "Widescreen", width: 16, height: 9),
        PageFormat(name: "Laptop screen", width: 16, height: 10),
        PageFormat(name: "Tall phone", width: 9, height: 16),
    ]

    /// The smallest rectangle of this shape that contains `box` and is centred on it. Used to
    /// change an existing page's shape by adding blank margin, never by cropping or stretching.
    /// `turned` is true for a page stored on its side, whose box is the other way round from
    /// how it looks.
    func padded(_ box: CGRect, turned: Bool) -> CGRect {
        let target = turned ? 1 / ratio : ratio
        guard box.width > 0, box.height > 0, target > 0 else { return box }
        if box.width / box.height < target {
            let width = box.height * target
            return CGRect(x: box.midX - width / 2, y: box.minY, width: width, height: box.height)
        }
        let height = box.width / target
        return CGRect(x: box.minX, y: box.midY - height / 2, width: box.width, height: height)
    }
}
