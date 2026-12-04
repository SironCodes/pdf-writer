import AppKit
import PDFKit

/// Applies redaction marks by rebuilding each marked page as an image.
///
/// PDFKit cannot delete individual pieces of text or images from a page. Simply drawing a black
/// box on top would leave the content in the file, where it can still be copied or extracted.
/// So each page that carries a mark is replaced by a picture of itself with the marked areas
/// painted black. The original page, with its text and images, is dropped from the document
/// and does not appear in the saved file.
///
/// The cost: remaining text on a redacted page can no longer be selected or searched.
enum Redactor {
    /// Resolution of the rebuilt page. 200 dots per inch keeps small print readable.
    private static let dotsPerInch: CGFloat = 200
    /// Upper limit on the image's longest side, to bound memory use on very large pages.
    private static let maxPixelSide: CGFloat = 6000

    struct RenderFailure: LocalizedError {
        let pageNumber: Int
        var errorDescription: String? { "Page \(pageNumber) could not be redacted." }
        var recoverySuggestion: String? {
            "Nothing was changed or saved. Remove the redaction boxes on that page with the eraser or Undo, then try again."
        }
    }

    private struct Replacement {
        let index: Int
        let oldPage: PDFPage
        let newPage: PDFPage
        /// Annotations that do not touch a redacted area; they move to the new page unchanged.
        let kept: [PDFAnnotation]
        let offset: CGPoint
    }

    static func markCount(in pdf: PDFDocument) -> Int {
        var count = 0
        for index in 0..<pdf.pageCount {
            count += pdf.page(at: index)?.annotations.filter { $0 is RedactionMarkAnnotation }.count ?? 0
        }
        return count
    }

    /// Applies every redaction mark in the document. Returns the number of pages rebuilt.
    /// If any page fails, the document is left exactly as it was.
    @discardableResult
    static func apply(to pdf: PDFDocument) throws -> Int {
        // Step 1: build every replacement page. The document is not modified in this step, so a
        // failure part-way through leaves nothing half-done.
        var replacements: [Replacement] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index) else { continue }
            if let replacement = try makeReplacement(for: page, at: index) {
                replacements.append(replacement)
            }
        }

        // Step 2: swap the pages in.
        for replacement in replacements {
            for annotation in replacement.kept {
                replacement.oldPage.removeAnnotation(annotation)
                annotation.bounds = annotation.bounds.offsetBy(dx: -replacement.offset.x, dy: -replacement.offset.y)
                replacement.newPage.addAnnotation(annotation)
            }
            pdf.insert(replacement.newPage, at: replacement.index)
            pdf.removePage(at: replacement.index + 1)
        }
        return replacements.count
    }

    private static func makeReplacement(for page: PDFPage, at index: Int) throws -> Replacement? {
        let original = page.annotations
        let marks = original.filter { $0 is RedactionMarkAnnotation }
        guard !marks.isEmpty else { return nil }
        let redactedRects = marks.map(\.bounds)

        // Anything that overlaps a redacted area (a pen stroke, a note) is flattened into the
        // image, so nothing recoverable is left underneath a box. Everything else stays a
        // normal, editable annotation.
        let flattened = original.filter { annotation in
            !(annotation is RedactionMarkAnnotation)
                && redactedRects.contains { $0.intersects(annotation.bounds) }
        }
        // A flattened note's pop-up window is a separate annotation; drop it with its note.
        let orphanPopups = flattened.compactMap(\.popup)
        let kept = original.filter { annotation in
            !(annotation is RedactionMarkAnnotation)
                && !flattened.contains { $0 === annotation }
                && !orphanPopups.contains { $0 === annotation }
        }

        let mediaBox = page.bounds(for: .mediaBox)
        let cropBox = page.bounds(for: .cropBox)
        let rotation = page.rotation
        guard mediaBox.width > 0, mediaBox.height > 0 else {
            throw RenderFailure(pageNumber: index + 1)
        }

        // Temporarily reduce the page to exactly what belongs in the picture: its own content
        // plus the annotations being flattened, unrotated. It is put back before returning.
        original.filter { annotation in !flattened.contains { $0 === annotation } }
            .forEach { page.removeAnnotation($0) }
        page.rotation = 0
        defer {
            page.annotations.forEach { page.removeAnnotation($0) }
            original.forEach { page.addAnnotation($0) }
            page.rotation = rotation
        }

        let scale = min(dotsPerInch / 72, maxPixelSide / max(mediaBox.width, mediaBox.height))
        let pixelWidth = Int((mediaBox.width * scale).rounded(.up))
        let pixelHeight = Int((mediaBox.height * scale).rounded(.up))
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil,
                                      width: pixelWidth,
                                      height: pixelHeight,
                                      bitsPerComponent: 8,
                                      bytesPerRow: 0,
                                      space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else {
            throw RenderFailure(pageNumber: index + 1)
        }

        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.scaleBy(x: scale, y: scale)
        // PDFKit draws with the media box's corner at (0, 0).
        page.draw(with: .mediaBox, to: context)

        // Paint the redacted areas solid black, slightly oversized so no edge pixels survive.
        context.setFillColor(.black)
        for rect in redactedRects {
            context.fill(rect.offsetBy(dx: -mediaBox.minX, dy: -mediaBox.minY).insetBy(dx: -0.5, dy: -0.5))
        }

        let pageSize = mediaBox.size
        guard let image = context.makeImage(),
              let newPage = PDFPage(image: NSImage(cgImage: image, size: pageSize),
                                    options: [.mediaBox: CGRect(origin: .zero, size: pageSize),
                                              .compressionQuality: 0.9])
        else {
            throw RenderFailure(pageNumber: index + 1)
        }

        // The new page starts at (0, 0). If the old page's media box did not, shift everything
        // that refers to page coordinates by the same amount.
        let offset = mediaBox.origin
        if cropBox != mediaBox {
            newPage.setBounds(cropBox.offsetBy(dx: -offset.x, dy: -offset.y), for: .cropBox)
        }
        newPage.rotation = rotation

        return Replacement(index: index, oldPage: page, newPage: newPage, kept: kept, offset: offset)
    }
}
