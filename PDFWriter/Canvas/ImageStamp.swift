import AppKit
import PDFKit

/// A picture placed on a page, such as a pasted screenshot.
///
/// It is stored as a standard PDF "free text" annotation with no text. This app draws the
/// picture, PDFKit saves that drawing in the file as the annotation's appearance, and other
/// PDF apps display it. One private entry (`/PDFWriterImage`) marks it as a picture placed by
/// this app.
///
/// The more obvious type for a picture is "stamp", and that is what was used at first. But
/// PDFKit does not repaint the page when a stamp is taken off it: the old picture stayed on
/// screen after a move, looking like a copy left behind. Free-text annotations repaint
/// correctly, so pictures use that type instead.
final class ImageStampAnnotation: PDFAnnotation {
    var image: CGImage?

    override func draw(with box: PDFDisplayBox, in context: CGContext) {
        guard let image else { return }
        context.saveGState()
        context.interpolationQuality = .high
        context.draw(image, in: bounds)
        context.restoreGState()
    }
}

enum ImageStamp {
    static let key = PDFAnnotationKey(rawValue: "/PDFWriterImage")

    static func isImage(_ annotation: PDFAnnotation) -> Bool {
        annotation is ImageStampAnnotation || annotation.value(forAnnotationKey: key) != nil
    }

    static func makeAnnotation(image: CGImage, bounds: CGRect) -> PDFAnnotation {
        let annotation = ImageStampAnnotation(bounds: bounds, forType: .freeText, withProperties: nil)
        annotation.image = image
        annotation.setValue("1", forAnnotationKey: key)
        // No text, background or border: the picture is all there is.
        annotation.contents = ""
        annotation.color = .clear
        let border = PDFBorder()
        border.lineWidth = 0
        annotation.border = border
        return annotation
    }

    /// True for a picture saved by the first version of this feature, as a stamp.
    static func isLegacyStamp(_ annotation: PDFAnnotation) -> Bool {
        !(annotation is ImageStampAnnotation)
            && annotation.value(forAnnotationKey: key) != nil
            && annotation.type?.caseInsensitiveCompare("Stamp") == .orderedSame
    }

    /// Replaces pictures saved as stamps with the current kind, in place. Done when a file is
    /// opened, before anything is shown, so the repaint fault never has a chance to appear.
    static func upgradeLegacyStamps(in document: PDFDocument) {
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let all = page.annotations
            guard all.contains(where: isLegacyStamp) else { continue }
            // Rebuild the page's list in order, so the pictures keep their stacking position.
            all.forEach { page.removeAnnotation($0) }
            for annotation in all {
                if isLegacyStamp(annotation), let picture = image(of: annotation) {
                    page.addAnnotation(makeAnnotation(image: picture, bounds: annotation.bounds))
                } else {
                    page.addAnnotation(annotation)
                }
            }
        }
    }

    /// The picture inside an image annotation. For one loaded from a file the original pixels
    /// are not directly available, so its saved appearance is drawn into a new picture at
    /// three times its size on the page, which keeps it sharp.
    static func image(of annotation: PDFAnnotation) -> CGImage? {
        if let own = (annotation as? ImageStampAnnotation)?.image { return own }
        let bounds = annotation.bounds
        let scale: CGFloat = 3
        let width = Int((bounds.width * scale).rounded(.up)), height = Int((bounds.height * scale).rounded(.up))
        guard width > 0, height > 0, width <= 12000, height <= 12000,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -bounds.minX, y: -bounds.minY)
        annotation.draw(with: .mediaBox, in: context)
        return context.makeImage()
    }

    /// The size, in PDF points, a pasted picture should have: its natural size, shrunk if
    /// necessary to fit within `limit`, and never enlarged.
    static func fittedSize(for natural: CGSize, within limit: CGSize) -> CGSize {
        guard natural.width > 0, natural.height > 0 else { return .zero }
        let scale = min(1, limit.width / natural.width, limit.height / natural.height)
        return CGSize(width: natural.width * scale, height: natural.height * scale)
    }
}
