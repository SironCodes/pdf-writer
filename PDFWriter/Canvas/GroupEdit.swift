import AppKit
import PDFKit

/// Working with several strokes, shapes, text boxes and pictures at once: choosing them with
/// the lasso, moving and resizing them together, and copying them to and from the clipboard.
enum GroupEdit {
    /// What the lasso can pick up. Text highlights and redaction boxes are tied to the text
    /// beneath them, so they stay where they are.
    static func isSelectable(_ annotation: PDFAnnotation) -> Bool {
        InkStroke.isInk(annotation) || TextBox.isText(annotation) || ImageStamp.isImage(annotation)
    }

    static func frame(of annotation: PDFAnnotation) -> CGRect {
        InkStroke.isInk(annotation) ? InkStroke.frame(of: annotation) : annotation.bounds
    }

    /// The rectangle round all the given annotations.
    static func frame(of annotations: [PDFAnnotation]) -> CGRect {
        annotations.reduce(CGRect.null) { $0.union(frame(of: $1)) }
    }

    // MARK: Lasso

    /// True when `point` is inside the closed outline through `polygon` (the "ray casting"
    /// test: count how many edges a line drawn from the point crosses; odd means inside).
    static func contains(_ point: CGPoint, in polygon: [CGPoint]) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var previous = polygon[polygon.count - 1]
        for current in polygon {
            if (current.y > point.y) != (previous.y > point.y) {
                let crossing = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
                if point.x < crossing { inside.toggle() }
            }
            previous = current
        }
        return inside
    }

    /// The annotations on `page` caught by a lasso loop. A stroke or shape counts when at
    /// least half of it lies inside the loop, so a loop drawn loosely round handwriting does
    /// not also grab a long stroke that merely passes through. A text box or picture counts
    /// when its centre is inside.
    static func annotations(on page: PDFPage, inside polygon: [CGPoint]) -> [PDFAnnotation] {
        page.annotations.filter { annotation in
            guard isSelectable(annotation) else { return false }
            if InkStroke.isInk(annotation) {
                let points = InkStroke.pagePolylines(of: annotation).flatMap { $0 }
                guard !points.isEmpty else { return false }
                let inside = points.filter { contains($0, in: polygon) }.count
                return inside * 2 >= points.count
            }
            return contains(CGPoint(x: annotation.bounds.midX, y: annotation.bounds.midY), in: polygon)
        }
    }

    // MARK: Moving and resizing together

    /// Where a point ends up when the group's frame goes from `old` to `new`. Groups resize in
    /// proportion, so one scale factor serves both directions.
    struct Mapping {
        let old: CGRect
        let new: CGRect

        var scale: CGFloat {
            if old.width >= ResizeHandle.flat { return new.width / old.width }
            if old.height >= ResizeHandle.flat { return new.height / old.height }
            return 1
        }

        func apply(_ point: CGPoint) -> CGPoint {
            CGPoint(x: new.minX + (point.x - old.minX) * scale, y: new.minY + (point.y - old.minY) * scale)
        }

        func apply(_ rect: CGRect) -> CGRect {
            let origin = apply(rect.origin)
            return CGRect(x: origin.x, y: origin.y, width: rect.width * scale, height: rect.height * scale)
        }
    }

    /// A copy of `annotation` as it should be after the group's frame changes.
    static func transformed(_ annotation: PDFAnnotation, by mapping: Mapping) -> PDFAnnotation? {
        if InkStroke.isInk(annotation) {
            let polylines = InkStroke.pagePolylines(of: annotation).map { $0.map(mapping.apply) }
            // Line thickness is left alone: enlarging handwriting should not make it bolder.
            guard let copy = InkStroke.makeAnnotation(polylines: polylines,
                                                      color: InkStroke.color(of: annotation),
                                                      width: InkStroke.width(of: annotation))
            else { return nil }
            if let spec = ShapeTemplate.spec(of: annotation) { ShapeTemplate.tag(copy, with: spec) }
            return copy
        }
        if TextBox.isText(annotation) {
            // Text scales with the group: the box gets wider and the letters larger.
            var style = TextBox.style(of: annotation)
            style.fontSize = max(style.fontSize * mapping.scale, 4)
            let text = TextBox.text(of: annotation)
            let box = mapping.apply(annotation.bounds)
            let width = max(box.width, TextBox.minimumWidth)
            let height = TextBox.height(of: text, style: style, boxWidth: width)
            return TextBox.makeAnnotation(text: text, style: style,
                                          bounds: CGRect(x: box.minX, y: box.maxY - height, width: width, height: height))
        }
        if ImageStamp.isImage(annotation), let image = ImageStamp.image(of: annotation) {
            return ImageStamp.makeAnnotation(image: image, bounds: mapping.apply(annotation.bounds))
        }
        return nil
    }

    // MARK: Clipboard

    /// The app's own clipboard format. Other apps ignore it.
    static let pasteboardType = NSPasteboard.PasteboardType("local.PDFWriter.annotations")

    /// One copied item, in a form that can be written to the clipboard as JSON.
    private struct Item: Codable {
        var kind: String
        var polylines: [[[Double]]]?
        var color: [Double]?
        var width: Double?
        var shape: String?
        var text: String?
        var fontSize: Double?
        var bounds: [Double]?
        var image: Data?
    }

    private static func components(_ color: NSColor) -> [Double] {
        let rgb = color.usingColorSpace(.sRGB) ?? .black
        return [Double(rgb.redComponent), Double(rgb.greenComponent), Double(rgb.blueComponent), Double(rgb.alphaComponent)]
    }

    private static func color(_ values: [Double]?) -> NSColor {
        guard let values, values.count == 4 else { return .black }
        return NSColor(srgbRed: CGFloat(values[0]), green: CGFloat(values[1]), blue: CGFloat(values[2]), alpha: CGFloat(values[3]))
    }

    private static func values(_ rect: CGRect) -> [Double] {
        [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
    }

    static func encode(_ annotations: [PDFAnnotation]) -> Data? {
        let items = annotations.compactMap { annotation -> Item? in
            if InkStroke.isInk(annotation) {
                return Item(kind: "ink",
                            polylines: InkStroke.pagePolylines(of: annotation).map { $0.map { [Double($0.x), Double($0.y)] } },
                            color: components(InkStroke.color(of: annotation)),
                            width: Double(InkStroke.width(of: annotation)),
                            shape: ShapeTemplate.spec(of: annotation)?.tag)
            }
            if TextBox.isText(annotation) {
                let style = TextBox.style(of: annotation)
                return Item(kind: "text", color: components(style.color), text: TextBox.text(of: annotation),
                            fontSize: Double(style.fontSize), bounds: values(annotation.bounds))
            }
            if ImageStamp.isImage(annotation), let image = ImageStamp.image(of: annotation),
               let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                return Item(kind: "image", bounds: values(annotation.bounds), image: png)
            }
            return nil
        }
        return items.isEmpty ? nil : try? JSONEncoder().encode(items)
    }

    /// Rebuilds copied items as new annotations, shifted by `offset`.
    static func decode(_ data: Data, offset: CGPoint) -> [PDFAnnotation] {
        guard let items = try? JSONDecoder().decode([Item].self, from: data) else { return [] }
        func rect(_ values: [Double]?) -> CGRect? {
            guard let values, values.count == 4 else { return nil }
            return CGRect(x: values[0] + Double(offset.x), y: values[1] + Double(offset.y), width: values[2], height: values[3])
        }
        return items.compactMap { item -> PDFAnnotation? in
            switch item.kind {
            case "ink":
                let polylines = (item.polylines ?? []).map { line in
                    line.compactMap { $0.count == 2 ? CGPoint(x: $0[0] + Double(offset.x), y: $0[1] + Double(offset.y)) : nil }
                }
                guard let annotation = InkStroke.makeAnnotation(polylines: polylines, color: color(item.color),
                                                                width: CGFloat(item.width ?? 2))
                else { return nil }
                if let tag = item.shape, let spec = ShapeSpec(tag: tag) { ShapeTemplate.tag(annotation, with: spec) }
                return annotation
            case "text":
                guard let bounds = rect(item.bounds), let text = item.text else { return nil }
                return TextBox.makeAnnotation(text: text,
                                              style: TextBox.Style(fontSize: CGFloat(item.fontSize ?? 14), color: color(item.color)),
                                              bounds: bounds)
            case "image":
                guard let bounds = rect(item.bounds), let data = item.image,
                      let image = NSBitmapImageRep(data: data)?.cgImage
                else { return nil }
                return ImageStamp.makeAnnotation(image: image, bounds: bounds)
            default:
                return nil
            }
        }
    }
}
