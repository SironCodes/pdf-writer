import AppKit
import PDFKit

/// A transparent view laid over the PDF view. While a drawing tool is active it receives the
/// pointer events; in Select mode it steps aside so PDFKit gets them.
///
/// Whatever is being drawn (a stroke, a text highlight, a redaction box) is shown with a
/// lightweight shape layer for low latency. Only when the pen lifts is it turned into a real
/// annotation on the page.
///
/// The overlay also shows two things that are not part of the document: the ruler, and the
/// frame with handles around the stroke or shape picked with the Move tool.
final class DrawingOverlayView: NSView {
    weak var canvas: CanvasController?

    /// How the points of the stroke being drawn are decided.
    private enum StrokeShape {
        /// Follows the pen.
        case freehand
        /// Straight-line mode: one line from where the pen went down (page coordinates).
        case straight(start: CGPoint)
        /// Running along an edge of the ruler; `uMin`…`uMax` is how far along it the pen has been.
        case ruled(ruler: RulerGeometry, side: CGFloat, uMin: CGFloat, uMax: CGFloat)
    }

    private struct ActiveStroke {
        let page: PDFPage
        let pageBounds: CGRect
        let color: NSColor
        let width: CGFloat
        let actionName: String
        /// Semi-transparent strokes fade their preview out instead of overlapping it.
        let isTranslucent: Bool
        let layer: CAShapeLayer
        /// Maps page coordinates to this view's coordinates.
        let pageToView: CGAffineTransform
        var builder: StrokeBuilder
        var lastViewPoint: CGPoint
        var shape: StrokeShape = .freehand
        /// Where the pen went down (page coordinates).
        var startPoint: CGPoint = .zero
        /// The line so far, for the two straight kinds of stroke (page coordinates).
        var line: (start: CGPoint, end: CGPoint)?
    }

    private struct ActiveErase {
        var page: PDFPage?
        var lastPagePoint: CGPoint?
        var removed: [PlacedAnnotation] = []
        /// Pieces left on the page by the partial eraser during this drag.
        var added: [PlacedAnnotation] = []
    }

    private struct ActiveTextHighlight {
        let startPage: PDFPage
        let startPoint: CGPoint
        let color: NSColor
        let layer: CAShapeLayer
        var groups: [(page: PDFPage, rects: [CGRect])] = []
    }

    private struct ActiveRedaction {
        let page: PDFPage
        let pageBounds: CGRect
        let startPoint: CGPoint
        let layer: CAShapeLayer
        let pageToView: CGAffineTransform
        var rect: CGRect = .zero
    }

    /// A stroke or shape picked with the Move tool.
    struct Selection {
        let annotation: PDFAnnotation
        let page: PDFPage
    }

    /// A new text box being dragged out.
    private struct ActiveTextDrag {
        let page: PDFPage
        let pageBounds: CGRect
        let startPoint: CGPoint
        let layer: CAShapeLayer
        let pageToView: CGAffineTransform
        var rect: CGRect = .zero
    }

    /// A move or resize in progress.
    private struct ActiveArrange {
        let page: PDFPage
        let pageBounds: CGRect
        let original: PDFAnnotation
        /// Text boxes are moved by their outline and stay on the page until the pen lifts;
        /// strokes and shapes are lifted off and previewed.
        let isText: Bool
        var didDrag = false
        /// Set when the annotation is one of the shape templates.
        let spec: ShapeSpec?
        /// The annotation's lines and frame before the drag (page coordinates).
        let polylines: [[CGPoint]]
        let frame: CGRect
        /// The handle being dragged, or nil when the whole thing is being moved.
        let handle: ResizeHandle?
        let startPagePoint: CGPoint
        let startViewPoint: CGPoint
        let pageToView: CGAffineTransform
        /// The original annotation once it has been taken off the page for the drag.
        var lifted: PlacedAnnotation?
        var layer: CAShapeLayer?
        var current: [[CGPoint]]
        var currentFrame: CGRect
    }

    private enum RulerDrag {
        /// Offset from the pointer to the ruler's centre.
        case move(offset: CGPoint)
        /// Difference between the ruler's angle and the pointer's direction from its centre.
        case rotate(offset: CGFloat)
    }

    private var activeStroke: ActiveStroke?
    private var activeErase: ActiveErase?
    private var activeTextHighlight: ActiveTextHighlight?
    private var activeRedaction: ActiveRedaction?
    private var activeArrange: ActiveArrange?
    private var activeRulerDrag: RulerDrag?
    private var activeTextDrag: ActiveTextDrag?

    /// Several things picked together with the lasso (or one picture picked with the Move tool).
    struct GroupSelection {
        let page: PDFPage
        let annotations: [PDFAnnotation]
    }

    /// A lasso loop being drawn (points in page coordinates).
    private struct ActiveLasso {
        let page: PDFPage
        let pageBounds: CGRect
        let layer: CAShapeLayer
        let pageToView: CGAffineTransform
        let startViewPoint: CGPoint
        var points: [CGPoint]
        var travelled: CGFloat = 0
    }

    /// A group being moved or resized. Only an outline moves during the drag; the real
    /// annotations are rebuilt in their new places when the pen lifts.
    private struct ActiveGroupDrag {
        let page: PDFPage
        let pageBounds: CGRect
        let annotations: [PDFAnnotation]
        let frame: CGRect
        let handle: ResizeHandle?
        let startPagePoint: CGPoint
        let startViewPoint: CGPoint
        let pageToView: CGAffineTransform
        /// The members' lines, and the boxes of text and pictures, for the moving outline.
        let ghostLines: [[CGPoint]]
        let ghostBoxes: [CGRect]
        let ghostPictures: [(layer: CALayer, box: CGRect)]
        let ghost: CAShapeLayer
        var didDrag = false
        var currentFrame: CGRect
    }

    private var activeLasso: ActiveLasso?
    private var activeGroupDrag: ActiveGroupDrag?
    private(set) var group: GroupSelection? {
        didSet {
            refreshSelectionFrame()
            canvas?.selectionDidChange()
        }
    }
    /// Whether ⌘ was down at the latest pointer event. Holding it draws a straight line.
    private var isCommandHeld = false

    /// The text box being typed in, if any.
    private(set) var textEditor: TextEditorController?
    /// True once this editing session has marked the document as changed.
    private var textEditMarkedDocument = false
    /// The Text tool's size and colour when last looked at, to notice when the user changes them.
    private var lastTextToolStyle = ToolState.shared.textStyle

    private(set) var selection: Selection? {
        didSet {
            refreshSelectionFrame()
            canvas?.selectionDidChange()
        }
    }

    private var ruler = RulerGeometry(center: .zero, angle: 0)
    private var hasPlacedRuler = false
    private var rulerLayer: RulerLayer?
    private var selectionOutline: CAShapeLayer?
    private var selectionHandles: CAShapeLayer?

    /// Pointer movements smaller than this (in screen points) are ignored. A tablet reports
    /// many near-identical points; dropping them keeps saved files small.
    private static let minimumPointSpacing: CGFloat = 0.5

    /// How long a preview stays after its annotation is committed. PDFKit redraws the page a
    /// moment after an annotation is added; without this overlap the mark would flicker.
    private static let previewLinger: TimeInterval = 0.15

    /// Redaction boxes smaller than this (in PDF points) are treated as accidental taps.
    private static let minimumRedactionSide: CGFloat = 3

    /// How close (in screen points) a press must be to a stroke for the Move tool to pick it.
    private static let selectionReach: CGFloat = 8
    /// How close (in screen points) a press must be to a handle to grab it.
    private static let handleReach: CGFloat = 11
    /// A press must travel this far (in screen points) before it counts as a drag, so a tap
    /// that only selects cannot nudge the thing it selects.
    private static let dragThreshold: CGFloat = 2.5
    private static let handleSide: CGFloat = 8
    /// A text-tool drag narrower than this (in PDF points) counts as a click.
    private static let minimumTextDrag: CGFloat = 24

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("DrawingOverlayView is created in code, not from a storyboard or XIB.")
    }

    // Keyboard focus stays with the PDF view so arrow keys and Page Up/Down keep working.
    override var acceptsFirstResponder: Bool { false }

    // MARK: Routing

    override func hitTest(_ point: NSPoint) -> NSView? {
        let tools = ToolState.shared
        if tools.activeTool == .select {
            // Returning nil makes this view invisible to the pointer, so PDFKit handles it.
            // The ruler is the exception: it can be moved whichever tool is chosen.
            let local = superview.map { convert(point, from: $0) } ?? point
            guard tools.isRulerVisible, ruler.region(at: local) != nil else { return nil }
        }
        return super.hitTest(point)
    }

    override func layout() {
        super.layout()
        // The window was resized: pages have moved, and the ruler must stay on screen.
        canvas?.viewDidLayout()
        viewGeometryDidChange()
    }

    override func resetCursorRects() {
        if let cursor = canvas?.pdfView.drawingCursor {
            addCursorRect(bounds, cursor: cursor)
        }
    }

    // MARK: Pointer events

    override func mouseDown(with event: NSEvent) {
        guard let canvas else { return }
        let pdfView = canvas.pdfView
        let viewPoint = pdfView.convert(event.locationInWindow, from: nil)
        let tools = ToolState.shared

        isCommandHeld = event.modifierFlags.contains(.command)

        // A press outside the box being typed in finishes it, and does nothing else.
        if textEditor != nil {
            commitTextEditing()
            return
        }

        // Clicking in the page sidebar moves keyboard focus there. Working on the page brings
        // it back, so Delete, Esc and the arrow keys act on the page again.
        if let window, window.firstResponder !== pdfView {
            window.makeFirstResponder(pdfView)
        }

        // A press on the ruler's body moves or turns the ruler and never draws.
        if tools.isRulerVisible {
            let point = convert(event.locationInWindow, from: nil)
            if let region = ruler.region(at: point) {
                beginRulerDrag(region, at: point)
                return
            }
        }

        switch tools.activeTool {
        case .pen:
            // Strokes must start on a page; a press in the grey margin does nothing.
            guard let page = pdfView.page(for: viewPoint, nearest: false) else { return }
            beginStroke(on: page, at: viewPoint,
                        color: tools.penColor, width: tools.penWidth,
                        actionName: "Pen Stroke", isTranslucent: false)
        case .highlighter:
            switch tools.highlighterMode {
            case .freehand:
                guard let page = pdfView.page(for: viewPoint, nearest: false) else { return }
                beginStroke(on: page, at: viewPoint,
                            color: tools.freehandHighlighterColor, width: tools.highlighterWidth,
                            actionName: "Highlighter Stroke", isTranslucent: true)
            case .text:
                guard let page = pdfView.page(for: viewPoint, nearest: true) else { return }
                beginTextHighlight(on: page, at: viewPoint)
            }
        case .eraser:
            activeErase = ActiveErase()
            erase(at: viewPoint)
        case .redact:
            guard let page = pdfView.page(for: viewPoint, nearest: false) else { return }
            beginRedaction(on: page, at: viewPoint)
        case .arrange:
            beginArrange(at: viewPoint)
        case .text:
            beginTextBox(at: viewPoint)
        case .lasso:
            if !beginGroupDrag(at: viewPoint) {
                beginLasso(at: viewPoint)
            }
        case .select:
            break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let canvas else { return }
        isCommandHeld = event.modifierFlags.contains(.command)
        let viewPoint = canvas.pdfView.convert(event.locationInWindow, from: nil)
        if activeStroke != nil {
            continueStroke(to: viewPoint)
        } else if activeErase != nil {
            erase(at: viewPoint)
        } else if activeTextHighlight != nil {
            continueTextHighlight(to: viewPoint)
        } else if activeRedaction != nil {
            continueRedaction(to: viewPoint)
        } else if activeArrange != nil {
            continueArrange(to: viewPoint)
        } else if activeTextDrag != nil {
            continueTextDrag(to: viewPoint)
        } else if activeLasso != nil {
            continueLasso(to: viewPoint)
        } else if activeGroupDrag != nil {
            continueGroupDrag(to: viewPoint)
        } else if activeRulerDrag != nil {
            continueRulerDrag(to: convert(event.locationInWindow, from: nil))
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let canvas else { return }
        let viewPoint = canvas.pdfView.convert(event.locationInWindow, from: nil)
        if activeStroke != nil {
            continueStroke(to: viewPoint)
            finishStroke()
        } else if activeErase != nil {
            erase(at: viewPoint)
            finishErase()
        } else if activeTextHighlight != nil {
            continueTextHighlight(to: viewPoint)
            finishTextHighlight()
        } else if activeRedaction != nil {
            continueRedaction(to: viewPoint)
            finishRedaction()
        } else if activeArrange != nil {
            continueArrange(to: viewPoint)
            finishArrange()
        } else if activeTextDrag != nil {
            continueTextDrag(to: viewPoint)
            finishTextDrag()
        } else if activeLasso != nil {
            continueLasso(to: viewPoint)
            finishLasso()
        } else if activeGroupDrag != nil {
            continueGroupDrag(to: viewPoint)
            finishGroupDrag()
        } else if activeRulerDrag != nil {
            continueRulerDrag(to: convert(event.locationInWindow, from: nil))
            activeRulerDrag = nil
        }
    }

    // The overlay sits in front of the PDF view, so scrolling and pinch-zoom arrive here and
    // must be passed on. They are ignored during a gesture so the page cannot move under the pen.
    override func scrollWheel(with event: NSEvent) {
        guard !isGestureActive else { return }
        pdfTarget(for: event)?.scrollWheel(with: event)
    }

    override func magnify(with event: NSEvent) {
        guard !isGestureActive else { return }
        pdfTarget(for: event)?.magnify(with: event)
    }

    override func smartMagnify(with event: NSEvent) {
        guard !isGestureActive else { return }
        pdfTarget(for: event)?.smartMagnify(with: event)
    }

    private var isGestureActive: Bool {
        activeStroke != nil || activeErase != nil || activeTextHighlight != nil || activeRedaction != nil
            || activeArrange != nil || activeRulerDrag != nil || activeTextDrag != nil
            || activeLasso != nil || activeGroupDrag != nil
    }

    /// The view inside the PDF view that sits under the pointer.
    private func pdfTarget(for event: NSEvent) -> NSView? {
        guard let pdfView = canvas?.pdfView, let container = pdfView.superview else { return nil }
        return pdfView.hitTest(container.convert(event.locationInWindow, from: nil))
    }

    // MARK: Shared helpers

    /// The transform from a page's coordinates to this view's coordinates, found by mapping
    /// three reference points. Valid until the view scrolls or zooms, which cannot happen
    /// during a gesture.
    func pageToViewTransform(for page: PDFPage) -> CGAffineTransform {
        guard let pdfView = canvas?.pdfView else { return .identity }
        func map(_ point: CGPoint) -> CGPoint {
            convert(pdfView.convert(point, from: page), from: pdfView)
        }
        let origin = map(.zero), unitX = map(CGPoint(x: 1, y: 0)), unitY = map(CGPoint(x: 0, y: 1))
        return CGAffineTransform(a: unitX.x - origin.x, b: unitX.y - origin.y,
                                 c: unitY.x - origin.x, d: unitY.y - origin.y,
                                 tx: origin.x, ty: origin.y)
    }

    private func makePreviewLayer() -> CAShapeLayer {
        let layer = CAShapeLayer()
        layer.fillColor = nil
        layer.strokeColor = nil
        // No implicit animation: the preview must follow the pen immediately.
        layer.actions = ["path": NSNull()]
        self.layer?.addSublayer(layer)
        return layer
    }

    /// Removes a preview layer once PDFKit has had time to draw the real annotation.
    /// Each gesture has its own layer, so quick successive strokes (handwriting) do not disturb
    /// one another while earlier previews are still lingering.
    private func retire(_ layer: CAShapeLayer, fading: Bool) {
        if fading {
            // A see-through preview sitting on top of the same see-through annotation would look
            // darker for a moment; fading it out avoids both that and a flicker.
            CATransaction.begin()
            CATransaction.setAnimationDuration(Self.previewLinger)
            CATransaction.setCompletionBlock { layer.removeFromSuperlayer() }
            layer.opacity = 0
            CATransaction.commit()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.previewLinger) {
                layer.removeFromSuperlayer()
            }
        }
    }

    private static func clamp(_ point: CGPoint, to rect: CGRect) -> CGPoint {
        Geometry.clamp(point, to: rect)
    }

    /// A path through the given lines (page coordinates), mapped onto the screen.
    private static func path(for polylines: [[CGPoint]], transform: CGAffineTransform) -> CGPath {
        let path = CGMutablePath()
        for polyline in polylines {
            guard let first = polyline.first else { continue }
            path.move(to: first, transform: transform)
            if polyline.count == 1 {
                // A zero-length line, which round line caps draw as a dot.
                path.addLine(to: first, transform: transform)
            }
            for point in polyline.dropFirst() {
                path.addLine(to: point, transform: transform)
            }
        }
        return path
    }

    // MARK: Pen and freehand highlighter

    private func beginStroke(on page: PDFPage,
                             at viewPoint: CGPoint,
                             color: NSColor,
                             width: CGFloat,
                             actionName: String,
                             isTranslucent: Bool) {
        guard let pdfView = canvas?.pdfView else { return }

        let layer = makePreviewLayer()
        layer.strokeColor = color.cgColor
        layer.lineWidth = width * pdfView.scaleFactor
        layer.lineCap = .round
        layer.lineJoin = .round

        let pageBounds = page.bounds(for: pdfView.displayBox)
        let pagePoint = Self.clamp(pdfView.convert(viewPoint, to: page), to: pageBounds)

        var stroke = ActiveStroke(page: page,
                                  pageBounds: pageBounds,
                                  color: color,
                                  width: width,
                                  actionName: actionName,
                                  isTranslucent: isTranslucent,
                                  layer: layer,
                                  pageToView: pageToViewTransform(for: page),
                                  builder: StrokeBuilder(start: pagePoint,
                                                         smoothing: AppSettings.shared.smoothWriting),
                                  lastViewPoint: viewPoint)

        stroke.startPoint = pagePoint

        // Decide once, at the start, what kind of stroke this is. The ruler wins over
        // straight-line mode: a stroke begun against its edge follows that edge.
        let overlayPoint = convert(viewPoint, from: pdfView)
        if ToolState.shared.isRulerVisible, let side = ruler.snapSide(at: overlayPoint) {
            let u = ruler.local(overlayPoint).x
            stroke.shape = .ruled(ruler: ruler, side: side, uMin: u, uMax: u)
            stroke.line = ruledLine(for: stroke)
        } else if AppSettings.shared.straightLineMode || isCommandHeld {
            stroke.shape = .straight(start: pagePoint)
            stroke.line = (pagePoint, pagePoint)
        }

        layer.path = previewPath(for: stroke)
        activeStroke = stroke
    }

    private func continueStroke(to viewPoint: CGPoint) {
        guard var stroke = activeStroke, let pdfView = canvas?.pdfView else { return }
        let moved = hypot(viewPoint.x - stroke.lastViewPoint.x, viewPoint.y - stroke.lastViewPoint.y)
        guard moved >= Self.minimumPointSpacing else { return }
        stroke.lastViewPoint = viewPoint

        let pagePoint = pdfView.convert(viewPoint, to: stroke.page)
        // Pressing ⌘ part-way through a freehand stroke straightens it from where it began.
        if case .freehand = stroke.shape, isCommandHeld {
            stroke.shape = .straight(start: stroke.startPoint)
        }
        switch stroke.shape {
        case .freehand:
            // Keep the stroke on the page it started on; clamp anything that strays off its edge.
            stroke.builder.add(Self.clamp(pagePoint, to: stroke.pageBounds))
        case .straight(let start):
            // Trim the line where it leaves the page rather than bending it at the edge.
            stroke.line = Geometry.clip(from: start, to: pagePoint, in: stroke.pageBounds) ?? (start, start)
        case .ruled(let ruler, let side, let uMin, let uMax):
            let u = ruler.local(convert(viewPoint, from: pdfView)).x
            stroke.shape = .ruled(ruler: ruler, side: side, uMin: min(uMin, u), uMax: max(uMax, u))
            stroke.line = ruledLine(for: stroke)
        }

        // The preview uses the same geometry that will be saved, so the two always match.
        stroke.layer.path = previewPath(for: stroke)
        activeStroke = stroke
    }

    /// The line along the ruler's edge for a ruled stroke, in page coordinates, trimmed to the
    /// page. Nil when none of it is on the page.
    private func ruledLine(for stroke: ActiveStroke) -> (start: CGPoint, end: CGPoint)? {
        guard case .ruled(let ruler, let side, let uMin, let uMax) = stroke.shape,
              let scale = canvas?.pdfView.scaleFactor
        else { return nil }
        // The ruler is measured on screen, the stroke width on the page: convert the width.
        let line = ruler.edgeLine(side: side, uMin: uMin, uMax: uMax, inkWidth: stroke.width * scale)
        let viewToPage = stroke.pageToView.inverted()
        let start = line.start.applying(viewToPage), end = line.end.applying(viewToPage)
        if uMin == uMax {
            return stroke.pageBounds.contains(start) ? (start, start) : nil
        }
        return Geometry.clip(from: start, to: end, in: stroke.pageBounds)
    }

    private func previewPath(for stroke: ActiveStroke) -> CGPath? {
        var transform = stroke.pageToView
        switch stroke.shape {
        case .freehand:
            return stroke.builder.path.copy(using: &transform)
        case .straight, .ruled:
            guard let line = stroke.line else { return nil }
            return Self.path(for: [[line.start, line.end]], transform: transform)
        }
    }

    private func finishStroke() {
        guard let stroke = activeStroke else { return }
        activeStroke = nil

        let points: [CGPoint]
        switch stroke.shape {
        case .freehand:
            points = stroke.builder.polyline()
        case .straight, .ruled:
            if let line = stroke.line {
                points = line.start == line.end ? [line.start] : [line.start, line.end]
            } else {
                points = []
            }
        }

        if let document = canvas?.document,
           let annotation = InkStroke.makeAnnotation(points: points, color: stroke.color, width: stroke.width) {
            document.insertAnnotations([PlacedAnnotation(annotation: annotation, page: stroke.page, index: nil)],
                                       actionName: stroke.actionName)
        }
        retire(stroke.layer, fading: stroke.isTranslucent)
    }

    // MARK: Text highlighter

    private func beginTextHighlight(on page: PDFPage, at viewPoint: CGPoint) {
        guard let pdfView = canvas?.pdfView else { return }
        let color = ToolState.shared.highlighterColor
        let layer = makePreviewLayer()
        layer.fillColor = color.withAlphaComponent(HighlighterPresets.freehandOpacity).cgColor
        activeTextHighlight = ActiveTextHighlight(startPage: page,
                                                  startPoint: pdfView.convert(viewPoint, to: page),
                                                  color: color,
                                                  layer: layer)
    }

    private func continueTextHighlight(to viewPoint: CGPoint) {
        guard var highlight = activeTextHighlight,
              let pdfView = canvas?.pdfView,
              let pdf = pdfView.document,
              let endPage = pdfView.page(for: viewPoint, nearest: true)
        else { return }

        // Ask PDFKit which text lies between the two points, exactly as its own text selection
        // would, then show one rectangle per line.
        let selection = pdf.selection(from: highlight.startPage, at: highlight.startPoint,
                                      to: endPage, at: pdfView.convert(viewPoint, to: endPage))
        highlight.groups = selection.map(TextHighlight.lineRects(for:)) ?? []

        let preview = CGMutablePath()
        for group in highlight.groups {
            let transform = pageToViewTransform(for: group.page)
            for rect in group.rects {
                preview.addRect(rect.applying(transform))
            }
        }
        highlight.layer.path = preview
        activeTextHighlight = highlight
    }

    private func finishTextHighlight() {
        guard let highlight = activeTextHighlight else { return }
        activeTextHighlight = nil

        let items = highlight.groups.compactMap { group -> PlacedAnnotation? in
            guard let annotation = TextHighlight.makeAnnotation(rects: group.rects, color: highlight.color) else {
                return nil
            }
            return PlacedAnnotation(annotation: annotation, page: group.page, index: nil)
        }
        canvas?.document?.insertAnnotations(items, actionName: "Highlight")
        retire(highlight.layer, fading: true)
    }

    // MARK: Redaction boxes

    private func beginRedaction(on page: PDFPage, at viewPoint: CGPoint) {
        guard let pdfView = canvas?.pdfView else { return }
        let layer = makePreviewLayer()
        layer.fillColor = CGColor(gray: 0, alpha: 0.6)
        layer.strokeColor = CGColor(srgbRed: 0.85, green: 0.1, blue: 0.1, alpha: 1)
        layer.lineWidth = 1

        let pageBounds = page.bounds(for: pdfView.displayBox)
        activeRedaction = ActiveRedaction(page: page,
                                          pageBounds: pageBounds,
                                          startPoint: Self.clamp(pdfView.convert(viewPoint, to: page), to: pageBounds),
                                          layer: layer,
                                          pageToView: pageToViewTransform(for: page))
    }

    private func continueRedaction(to viewPoint: CGPoint) {
        guard var redaction = activeRedaction, let pdfView = canvas?.pdfView else { return }
        let point = Self.clamp(pdfView.convert(viewPoint, to: redaction.page), to: redaction.pageBounds)
        redaction.rect = CGRect(x: min(redaction.startPoint.x, point.x),
                                y: min(redaction.startPoint.y, point.y),
                                width: abs(point.x - redaction.startPoint.x),
                                height: abs(point.y - redaction.startPoint.y))
        var transform = redaction.pageToView
        redaction.layer.path = CGPath(rect: redaction.rect, transform: &transform)
        activeRedaction = redaction
    }

    private func finishRedaction() {
        guard let redaction = activeRedaction else { return }
        activeRedaction = nil

        if redaction.rect.width >= Self.minimumRedactionSide, redaction.rect.height >= Self.minimumRedactionSide {
            let mark = RedactionMarkAnnotation(rect: redaction.rect)
            canvas?.document?.insertAnnotations([PlacedAnnotation(annotation: mark, page: redaction.page, index: nil)],
                                                actionName: "Redaction Box")
        }
        retire(redaction.layer, fading: true)
    }

    // MARK: Stroke eraser

    private func erase(at viewPoint: CGPoint) {
        guard var erase = activeErase,
              let canvas,
              let document = canvas.document,
              let page = canvas.pdfView.page(for: viewPoint, nearest: true)
        else { return }
        let pdfView = canvas.pdfView

        let pagePoint = pdfView.convert(viewPoint, to: page)
        // Sweep from the previous position, unless the eraser has just moved onto another page.
        let start = (erase.page === page ? erase.lastPagePoint : nil) ?? pagePoint
        // The eraser has a fixed size on screen, so convert its radius to page units.
        let radius = PenPresets.eraserRadius / max(pdfView.scaleFactor, 0.01)

        let mode = ToolState.shared.eraserMode
        if mode == .partial {
            for annotation in page.annotations where InkStroke.isInk(annotation) {
                guard let pieces = StrokeEraser.cut(annotation, from: start, to: pagePoint, radius: radius) else { continue }
                let color = InkStroke.color(of: annotation), width = InkStroke.width(of: annotation)
                let lifted = document.eraseImmediately(annotation, on: page)
                // A piece made earlier in this same drag never existed before it, so undo has
                // nothing to restore for it; anything else is an original to bring back.
                if let index = erase.added.firstIndex(where: { $0.annotation === annotation }) {
                    erase.added.remove(at: index)
                } else {
                    erase.removed.append(lifted)
                }
                // Each surviving piece becomes a stroke of its own, in the old one's place.
                for piece in pieces.reversed() {
                    guard let replacement = InkStroke.makeAnnotation(points: piece, color: color, width: width) else { continue }
                    let placed = PlacedAnnotation(annotation: replacement, page: page, index: lifted.index)
                    document.insertImmediately(placed)
                    erase.added.append(placed)
                }
            }
        } else {
            for annotation in StrokeEraser.hits(on: page, from: start, to: pagePoint, radius: radius, mode: mode) {
                erase.removed.append(document.eraseImmediately(annotation, on: page))
            }
        }
        erase.page = page
        erase.lastPagePoint = pagePoint
        activeErase = erase
    }

    private func finishErase() {
        guard let erase = activeErase else { return }
        activeErase = nil
        // One undo step for everything this drag erased.
        canvas?.document?.registerExchange(removed: erase.removed, added: erase.added, actionName: "Erase")
    }

    // MARK: Ruler

    /// Shows, hides or redraws the ruler to match the current settings and zoom.
    func refreshRuler() {
        guard ToolState.shared.isRulerVisible else {
            rulerLayer?.isHidden = true
            return
        }
        guard bounds.width > 0, bounds.height > 0 else { return }

        let layer: RulerLayer
        if let existing = rulerLayer {
            layer = existing
        } else {
            layer = RulerLayer()
            layer.zPosition = 10   // above stroke previews and the selection frame
            self.layer?.addSublayer(layer)
            rulerLayer = layer
        }
        if !hasPlacedRuler {
            ruler.center = CGPoint(x: bounds.midX, y: bounds.midY)
            hasPlacedRuler = true
        }
        // Keep at least the ruler's centre on screen, so it can always be reached.
        ruler.center = Geometry.clamp(ruler.center, to: bounds)

        let scale = canvas?.pdfView.scaleFactor ?? 1
        layer.isHidden = false
        layer.update(geometry: ruler, centimetreSpacing: 72 / 2.54 * scale)
    }

    private func beginRulerDrag(_ region: RulerGeometry.Region, at point: CGPoint) {
        switch region {
        case .move:
            activeRulerDrag = .move(offset: CGPoint(x: ruler.center.x - point.x, y: ruler.center.y - point.y))
        case .rotate:
            let direction = atan2(point.y - ruler.center.y, point.x - ruler.center.x)
            activeRulerDrag = .rotate(offset: ruler.angle - direction)
        }
    }

    private func continueRulerDrag(to point: CGPoint) {
        switch activeRulerDrag {
        case .move(let offset):
            ruler.center = CGPoint(x: point.x + offset.x, y: point.y + offset.y)
        case .rotate(let offset):
            let direction = atan2(point.y - ruler.center.y, point.x - ruler.center.x)
            ruler.angle = RulerGeometry.snappedAngle(direction + offset)
        case nil:
            return
        }
        refreshRuler()
    }

    // MARK: Move tool: selecting

    /// Called when the page has scrolled, zoomed or been laid out again: everything drawn in
    /// screen coordinates has to be put back in the right place.
    func viewGeometryDidChange() {
        refreshRuler()
        refreshSelectionFrame()
        textEditor?.layout()
    }

    /// Called when the tool or a tool setting changes.
    func toolStateDidChange() {
        let tools = ToolState.shared
        if tools.activeTool != .arrange, activeArrange == nil, selection != nil {
            selection = nil
        }
        if tools.activeTool != .lasso, tools.activeTool != .arrange, activeGroupDrag == nil, group != nil {
            group = nil
        }
        // Judged by the tool chosen in the toolbar, not the pen's eraser end: bringing the
        // pen's other end near the tablet must not end a text box that is being typed.
        if tools.selectedTool != .text {
            commitTextEditing()
        } else if tools.textStyle != lastTextToolStyle {
            // The size or colour was changed in the toolbar: apply it to the box being typed.
            textEditor?.setStyle(tools.textStyle)
        }
        lastTextToolStyle = tools.textStyle
        refreshRuler()
    }

    /// Drops the selection if its annotation is no longer on its page (erased, undone, or the
    /// page itself was replaced).
    func validateSelection() {
        if activeGroupDrag == nil, let current = group {
            // Keep only the members that are still on the page (some may have been erased).
            let onPage = current.page.document == nil ? [] : current.annotations.filter { member in
                current.page.annotations.contains { $0 === member }
            }
            if onPage.count != current.annotations.count {
                group = onPage.isEmpty ? nil : GroupSelection(page: current.page, annotations: onPage)
            } else {
                refreshSelectionFrame()
            }
        }
        // During a drag the annotation is deliberately off the page.
        guard activeArrange == nil, let current = selection else { return }
        let isOnPage = current.page.annotations.contains { $0 === current.annotation }
        let isInDocument = current.page.document != nil
        if isOnPage && isInDocument {
            refreshSelectionFrame()
        } else {
            selection = nil
        }
    }

    func select(_ annotation: PDFAnnotation, on page: PDFPage) {
        if group != nil { group = nil }
        selection = Selection(annotation: annotation, page: page)
    }

    func selectGroup(_ annotations: [PDFAnnotation], on page: PDFPage) {
        if selection != nil { selection = nil }
        group = annotations.isEmpty ? nil : GroupSelection(page: page, annotations: annotations)
    }

    func clearSelection() {
        if selection != nil { selection = nil }
        if group != nil { group = nil }
    }

    /// Whatever is selected, by either tool, with the page it is on.
    var selectedAnnotations: (page: PDFPage, annotations: [PDFAnnotation])? {
        if let group { return (group.page, group.annotations) }
        if let selection { return (selection.page, [selection.annotation]) }
        return nil
    }

    /// Removes the selected stroke or shape from the document (undoable).
    func deleteSelection() {
        if activeGroupDrag == nil, let current = group {
            group = nil
            canvas?.document?.removeAnnotations(current.annotations.map {
                PlacedAnnotation(annotation: $0, page: current.page, index: nil)
            }, actionName: "Delete")
            return
        }
        guard activeArrange == nil, let current = selection else { return }
        selection = nil
        canvas?.document?.removeAnnotations([PlacedAnnotation(annotation: current.annotation,
                                                              page: current.page,
                                                              index: nil)],
                                            actionName: "Delete")
    }

    /// Draws the dashed frame and its handles around the selection.
    private func refreshSelectionFrame() {
        if let current = group {
            drawSelectionFrame(activeGroupDrag?.currentFrame ?? GroupEdit.frame(of: current.annotations),
                               on: current.page,
                               handles: Self.groupHandles)
            return
        }
        guard let current = selection else {
            selectionOutline?.isHidden = true
            selectionHandles?.isHidden = true
            return
        }

        let frame = activeArrange?.currentFrame ?? Self.frame(of: current.annotation)
        drawSelectionFrame(frame, on: current.page, handles: Self.handles(for: current.annotation, frame: frame))
    }

    /// A group resizes in proportion from its corners only, so its members keep their shapes.
    private static let groupHandles = [ResizeHandle(dx: -1, dy: -1), ResizeHandle(dx: 1, dy: -1),
                                       ResizeHandle(dx: -1, dy: 1), ResizeHandle(dx: 1, dy: 1)]

    private func drawSelectionFrame(_ frame: CGRect, on page: PDFPage, handles shown: [ResizeHandle]) {
        let outline: CAShapeLayer, handles: CAShapeLayer
        if let existingOutline = selectionOutline, let existingHandles = selectionHandles {
            outline = existingOutline
            handles = existingHandles
        } else {
            outline = makePreviewLayer()
            outline.strokeColor = NSColor.controlAccentColor.cgColor
            outline.lineWidth = 1
            outline.lineDashPattern = [4, 3]
            outline.zPosition = 5
            handles = makePreviewLayer()
            handles.fillColor = NSColor.white.cgColor
            handles.strokeColor = NSColor.controlAccentColor.cgColor
            handles.lineWidth = 1.5
            handles.zPosition = 6
            selectionOutline = outline
            selectionHandles = handles
        }

        var transform = pageToViewTransform(for: page)
        // A little breathing room, so the frame does not sit on top of the ink.
        let margin = 3 / max(canvas?.pdfView.scaleFactor ?? 1, 0.01)
        outline.path = CGPath(rect: frame.insetBy(dx: -margin, dy: -margin), transform: &transform)

        let handlePath = CGMutablePath()
        let side = Self.handleSide
        for handle in shown {
            let center = handle.point(on: frame).applying(transform)
            handlePath.addRect(CGRect(x: center.x - side / 2, y: center.y - side / 2, width: side, height: side))
        }
        handles.path = handlePath
        outline.isHidden = false
        handles.isHidden = false
    }

    /// The rectangle the Move tool shows around an annotation.
    private static func frame(of annotation: PDFAnnotation) -> CGRect {
        TextBox.isText(annotation) ? annotation.bounds : InkStroke.frame(of: annotation)
    }

    /// A text box has side handles only: its width is chosen, and its height follows its text.
    private static func handles(for annotation: PDFAnnotation, frame: CGRect) -> [ResizeHandle] {
        TextBox.isText(annotation)
            ? [ResizeHandle(dx: -1, dy: 0), ResizeHandle(dx: 1, dy: 0)]
            : ResizeHandle.available(for: frame)
    }

    private static func isArrangeable(_ annotation: PDFAnnotation) -> Bool {
        InkStroke.isInk(annotation) || TextBox.isText(annotation)
    }

    // MARK: Move tool: dragging

    private func beginArrange(at viewPoint: CGPoint) {
        guard let pdfView = canvas?.pdfView else { return }
        // A group (or a picture) already selected is moved and resized as a group.
        if beginGroupDrag(at: viewPoint) { return }
        guard let page = pdfView.page(for: viewPoint, nearest: false) else {
            clearSelection()
            return
        }
        let pagePoint = pdfView.convert(viewPoint, to: page)
        let transform = pageToViewTransform(for: page)
        let overlayPoint = convert(viewPoint, from: pdfView)
        let reach = Self.selectionReach / max(pdfView.scaleFactor, 0.01)

        var handle: ResizeHandle?
        var target: PDFAnnotation?

        // 1. A handle of the current selection.
        if let current = selection, current.page === page {
            let frame = Self.frame(of: current.annotation)
            var nearest = Self.handleReach
            for candidate in Self.handles(for: current.annotation, frame: frame) {
                let center = candidate.point(on: frame).applying(transform)
                let distance = hypot(center.x - overlayPoint.x, center.y - overlayPoint.y)
                if distance <= nearest {
                    nearest = distance
                    handle = candidate
                }
            }
            if handle != nil { target = current.annotation }
        }
        // 2. The topmost stroke, shape or text box under the pointer.
        if target == nil {
            target = StrokeEraser.hits(on: page, from: pagePoint, to: pagePoint, radius: reach)
                .last { Self.isArrangeable($0) || ImageStamp.isImage($0) }
        }
        // A picture is handled as a group of one: it moves, and resizes from its corners.
        if let picture = target, ImageStamp.isImage(picture) {
            selectGroup([picture], on: page)
            _ = beginGroupDrag(at: viewPoint)
            return
        }
        // 3. Anywhere inside the frame of what is already selected.
        if target == nil, let current = selection, current.page === page,
           Self.frame(of: current.annotation).insetBy(dx: -reach, dy: -reach).contains(pagePoint) {
            target = current.annotation
        }
        // 4. The inside of a shape (its ink is only an outline, which is a small target).
        if target == nil {
            target = page.annotations.last { annotation in
                InkStroke.isInk(annotation)
                    && ShapeTemplate.spec(of: annotation) != nil
                    && InkStroke.frame(of: annotation).contains(pagePoint)
            }
        }

        guard let annotation = target else {
            clearSelection()
            return
        }
        if selection?.annotation !== annotation {
            selection = Selection(annotation: annotation, page: page)
        }

        let isText = TextBox.isText(annotation)
        let polylines = isText ? [] : InkStroke.pagePolylines(of: annotation)
        let frame = isText ? annotation.bounds : (Geometry.extents(of: polylines) ?? annotation.bounds)
        activeArrange = ActiveArrange(page: page,
                                      pageBounds: page.bounds(for: pdfView.displayBox),
                                      original: annotation,
                                      isText: isText,
                                      spec: ShapeTemplate.spec(of: annotation),
                                      polylines: polylines,
                                      frame: frame,
                                      handle: handle,
                                      startPagePoint: pagePoint,
                                      startViewPoint: viewPoint,
                                      pageToView: transform,
                                      current: polylines,
                                      currentFrame: frame)
    }

    private func continueArrange(to viewPoint: CGPoint) {
        guard var arrange = activeArrange,
              let canvas,
              let document = canvas.document
        else { return }
        let pdfView = canvas.pdfView

        if !arrange.didDrag {
            let travelled = hypot(viewPoint.x - arrange.startViewPoint.x, viewPoint.y - arrange.startViewPoint.y)
            guard travelled >= Self.dragThreshold else { return }
            arrange.didDrag = true
        }
        if arrange.isText {
            continueTextArrange(&arrange, to: pdfView.convert(viewPoint, to: arrange.page))
            activeArrange = arrange
            refreshSelectionFrame()
            return
        }
        if arrange.lifted == nil {
            // Take the annotation off the page for the duration of the drag and show a preview
            // in its place. It goes back, in its new position, when the pen lifts.
            arrange.lifted = document.eraseImmediately(arrange.original, on: arrange.page)
            let layer = makePreviewLayer()
            layer.strokeColor = InkStroke.color(of: arrange.original).cgColor
            layer.lineWidth = InkStroke.width(of: arrange.original) * pdfView.scaleFactor
            layer.lineCap = .round
            layer.lineJoin = .round
            arrange.layer = layer
        }

        let pagePoint = pdfView.convert(viewPoint, to: arrange.page)
        if let handle = arrange.handle {
            let frame = handle.resized(arrange.frame,
                                       toward: pagePoint,
                                       within: arrange.pageBounds,
                                       minimumSide: ShapeTemplate.minimumSide)
            arrange.currentFrame = frame
            if let spec = arrange.spec {
                // A template shape is redrawn at the new size, so its details stay crisp.
                arrange.current = ShapeTemplate.polylines(for: spec, in: frame)
            } else {
                arrange.current = ResizeHandle.scale(arrange.polylines, from: arrange.frame, to: frame)
            }
        } else {
            var dx = pagePoint.x - arrange.startPagePoint.x
            var dy = pagePoint.y - arrange.startPagePoint.y
            // Keep the whole thing on its page.
            let bounds = arrange.pageBounds, frame = arrange.frame
            let lowX = bounds.minX - frame.minX, highX = bounds.maxX - frame.maxX
            let lowY = bounds.minY - frame.minY, highY = bounds.maxY - frame.maxY
            dx = lowX <= highX ? min(max(dx, lowX), highX) : 0
            dy = lowY <= highY ? min(max(dy, lowY), highY) : 0
            arrange.currentFrame = frame.offsetBy(dx: dx, dy: dy)
            arrange.current = arrange.polylines.map { $0.map { CGPoint(x: $0.x + dx, y: $0.y + dy) } }
        }

        arrange.layer?.path = Self.path(for: arrange.current, transform: arrange.pageToView)
        activeArrange = arrange
        refreshSelectionFrame()
    }

    private func finishArrange() {
        guard let arrange = activeArrange else { return }
        activeArrange = nil

        if arrange.isText {
            finishTextArrange(arrange)
            return
        }

        // A press without a drag only selects.
        guard let lifted = arrange.lifted, let document = canvas?.document else {
            refreshSelectionFrame()
            return
        }

        let color = InkStroke.color(of: arrange.original)
        if let replacement = InkStroke.makeAnnotation(polylines: arrange.current,
                                                      color: color,
                                                      width: InkStroke.width(of: arrange.original)) {
            if let spec = arrange.spec {
                ShapeTemplate.tag(replacement, with: spec)
            }
            document.commitReplacement(of: lifted,
                                       with: replacement,
                                       actionName: arrange.handle == nil ? "Move" : "Resize")
            selection = Selection(annotation: replacement, page: arrange.page)
        } else {
            document.restoreLifted(lifted)
            refreshSelectionFrame()
        }
        if let layer = arrange.layer {
            retire(layer, fading: color.alphaComponent < 1)
        }
    }

    /// Moving or widening a text box. Only its outline moves during the drag.
    private func continueTextArrange(_ arrange: inout ActiveArrange, to pagePoint: CGPoint) {
        let bounds = arrange.pageBounds, frame = arrange.frame
        if let handle = arrange.handle {
            // A side handle changes the width; the text then wraps again and sets the height.
            let widened = handle.resized(frame, toward: pagePoint, within: bounds, minimumSide: TextBox.minimumWidth)
            let height = min(TextBox.height(of: TextBox.text(of: arrange.original),
                                            style: TextBox.style(of: arrange.original),
                                            boxWidth: widened.width),
                             bounds.height)
            // Keep the top edge where it is unless that would push the box off the page.
            let top = max(frame.maxY, bounds.minY + height)
            arrange.currentFrame = CGRect(x: widened.minX, y: top - height, width: widened.width, height: height)
        } else {
            var dx = pagePoint.x - arrange.startPagePoint.x
            var dy = pagePoint.y - arrange.startPagePoint.y
            let lowX = bounds.minX - frame.minX, highX = bounds.maxX - frame.maxX
            let lowY = bounds.minY - frame.minY, highY = bounds.maxY - frame.maxY
            dx = lowX <= highX ? min(max(dx, lowX), highX) : 0
            dy = lowY <= highY ? min(max(dy, lowY), highY) : 0
            arrange.currentFrame = frame.offsetBy(dx: dx, dy: dy)
        }
    }

    private func finishTextArrange(_ arrange: ActiveArrange) {
        guard arrange.didDrag, arrange.currentFrame != arrange.frame, let document = canvas?.document else {
            refreshSelectionFrame()
            return
        }
        let replacement = TextBox.makeAnnotation(text: TextBox.text(of: arrange.original),
                                                 style: TextBox.style(of: arrange.original),
                                                 bounds: arrange.currentFrame)
        document.replaceAnnotation(arrange.original, on: arrange.page, with: replacement,
                                   actionName: arrange.handle == nil ? "Move" : "Resize")
        selection = Selection(annotation: replacement, page: arrange.page)
    }

    // MARK: Text tool

    var isEditingText: Bool { textEditor != nil }

    private func beginTextBox(at viewPoint: CGPoint) {
        guard let canvas else { return }
        let pdfView = canvas.pdfView
        guard let page = pdfView.page(for: viewPoint, nearest: false) else { return }
        // On a page that is stored turned (many scans are), typed text would come out turned
        // as well. Say so rather than produce sideways text.
        guard page.rotation % 360 == 0 else {
            canvas.reportTextUnavailableOnRotatedPage()
            return
        }
        let pagePoint = pdfView.convert(viewPoint, to: page)

        // Clicking text that is already there opens it for editing.
        if let existing = page.annotations.last(where: { TextBox.isText($0) && $0.bounds.contains(pagePoint) }) {
            beginEditing(existing, on: page)
            return
        }

        let layer = makePreviewLayer()
        layer.strokeColor = NSColor.controlAccentColor.cgColor
        layer.lineWidth = 1.5
        layer.lineDashPattern = [5, 3]
        let pageBounds = page.bounds(for: pdfView.displayBox)
        activeTextDrag = ActiveTextDrag(page: page,
                                        pageBounds: pageBounds,
                                        startPoint: Self.clamp(pagePoint, to: pageBounds),
                                        layer: layer,
                                        pageToView: pageToViewTransform(for: page))
    }

    private func continueTextDrag(to viewPoint: CGPoint) {
        guard var drag = activeTextDrag, let pdfView = canvas?.pdfView else { return }
        let point = Self.clamp(pdfView.convert(viewPoint, to: drag.page), to: drag.pageBounds)
        drag.rect = CGRect(x: min(drag.startPoint.x, point.x),
                           y: min(drag.startPoint.y, point.y),
                           width: abs(point.x - drag.startPoint.x),
                           height: abs(point.y - drag.startPoint.y))
        var transform = drag.pageToView
        drag.layer.path = CGPath(rect: drag.rect, transform: &transform)
        activeTextDrag = drag
    }

    private func finishTextDrag() {
        guard let drag = activeTextDrag else { return }
        activeTextDrag = nil
        drag.layer.removeFromSuperlayer()

        let style = ToolState.shared.textStyle
        let bounds = drag.pageBounds
        let left: CGFloat, top: CGFloat, width: CGFloat, minimumHeight: CGFloat
        if drag.rect.width >= Self.minimumTextDrag {
            // Dragged: the box is as wide as the drag, and at least as tall while typing.
            left = drag.rect.minX
            top = drag.rect.maxY
            width = drag.rect.width
            minimumHeight = drag.rect.height
        } else {
            // Clicked: a box of the standard width whose first line sits where the click was.
            let oneLine = TextBox.height(of: "X", style: style, boxWidth: TextBox.defaultWidth)
            width = min(TextBox.defaultWidth, max(bounds.width - 12, TextBox.minimumWidth))
            left = min(max(drag.startPoint.x, bounds.minX), bounds.maxX - width)
            top = min(drag.startPoint.y + oneLine / 2, bounds.maxY)
            minimumHeight = 0
        }
        startEditor(on: drag.page, pageBounds: bounds, left: left, top: top, width: width,
                    minimumHeight: minimumHeight, text: "", style: style, original: nil)
    }

    private func beginEditing(_ annotation: PDFAnnotation, on page: PDFPage) {
        guard let canvas, let document = canvas.document else { return }
        let bounds = annotation.bounds
        let text = TextBox.text(of: annotation), style = TextBox.style(of: annotation)
        // The annotation comes off the page while its text is in the editor, so the two are
        // not drawn on top of each other. It goes back, or is replaced, when editing ends.
        let lifted = document.eraseImmediately(annotation, on: page)
        startEditor(on: page, pageBounds: page.bounds(for: canvas.pdfView.displayBox),
                    left: bounds.minX, top: bounds.maxY, width: bounds.width,
                    minimumHeight: 0, text: text, style: style, original: lifted)
    }

    private func startEditor(on page: PDFPage,
                             pageBounds: CGRect,
                             left: CGFloat,
                             top: CGFloat,
                             width: CGFloat,
                             minimumHeight: CGFloat,
                             text: String,
                             style: TextBox.Style,
                             original: PlacedAnnotation?) {
        let editor = TextEditorController(page: page, pageBounds: pageBounds, left: left, top: top,
                                          width: width, minimumHeight: minimumHeight, text: text,
                                          style: style, original: original, overlay: self)
        editor.onFinish = { [weak self] in self?.commitTextEditing() }
        editor.onFirstChange = { [weak self] in
            // Mark the document as changed as soon as something is typed. If the window is
            // closed mid-sentence, macOS then offers to save, and saving keeps the text.
            guard let self, !self.textEditMarkedDocument else { return }
            self.textEditMarkedDocument = true
            self.canvas?.document?.updateChangeCount(.changeDone)
        }
        textEditor = editor
        lastTextToolStyle = ToolState.shared.textStyle
        window?.makeFirstResponder(editor.textView)
        if !text.isEmpty {
            editor.textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        canvas?.textEditingDidChange()
    }

    /// Takes the editor off screen and returns it, undoing the "changed" mark it made.
    private func endTextEditor() -> TextEditorController? {
        guard let editor = textEditor else { return nil }
        textEditor = nil
        editor.tearDown()
        if textEditMarkedDocument {
            textEditMarkedDocument = false
            canvas?.document?.updateChangeCount(.changeUndone)
        }
        if let pdfView = canvas?.pdfView, window?.firstResponder === editor.textView || window?.firstResponder === window {
            window?.makeFirstResponder(pdfView)
        }
        canvas?.textEditingDidChange()
        return editor
    }

    /// Finishes typing: the box's text becomes an annotation on the page (undoable).
    func commitTextEditing() {
        guard let editor = endTextEditor(), let document = canvas?.document else { return }

        // Blank lines and spaces at the end are dropped; an empty box leaves nothing behind.
        var text = editor.text
        while let last = text.last, last.isWhitespace { text.removeLast() }

        let box = editor.rect
        let height = min(TextBox.height(of: text, style: editor.style, boxWidth: box.width), box.height)
        let bounds = CGRect(x: box.minX, y: box.maxY - height, width: box.width, height: height)

        if let original = editor.original {
            let unchanged = text == TextBox.text(of: original.annotation)
                && editor.style == TextBox.style(of: original.annotation)
            if text.isEmpty {
                document.registerErase(of: [original], actionName: "Delete Text")
            } else if unchanged {
                document.restoreLifted(original)
            } else {
                document.commitReplacement(of: original,
                                           with: TextBox.makeAnnotation(text: text, style: editor.style, bounds: bounds),
                                           actionName: "Edit Text")
            }
        } else if !text.isEmpty {
            let annotation = TextBox.makeAnnotation(text: text, style: editor.style, bounds: bounds)
            document.insertAnnotations([PlacedAnnotation(annotation: annotation, page: editor.page, index: nil)],
                                       actionName: "Text")
        }
    }

    /// Abandons typing: nothing is added, and text that was being re-edited goes back as it was.
    func cancelTextEditing() {
        guard let editor = endTextEditor() else { return }
        if let original = editor.original, original.page.document != nil {
            canvas?.document?.restoreLifted(original)
        }
    }

    func toggleList(_ style: ListStyle) {
        textEditor?.toggleList(style)
    }

    // MARK: Lasso

    private func beginLasso(at viewPoint: CGPoint) {
        guard let pdfView = canvas?.pdfView,
              let page = pdfView.page(for: viewPoint, nearest: false)
        else {
            clearSelection()
            return
        }
        clearSelection()
        let layer = makePreviewLayer()
        layer.strokeColor = NSColor.controlAccentColor.cgColor
        layer.fillColor = NSColor.controlAccentColor.withAlphaComponent(0.08).cgColor
        layer.lineWidth = 1.5
        layer.lineDashPattern = [5, 4]
        let bounds = page.bounds(for: pdfView.displayBox)
        activeLasso = ActiveLasso(page: page, pageBounds: bounds, layer: layer,
                                  pageToView: pageToViewTransform(for: page),
                                  startViewPoint: viewPoint,
                                  points: [Self.clamp(pdfView.convert(viewPoint, to: page), to: bounds)])
    }

    private func continueLasso(to viewPoint: CGPoint) {
        guard var lasso = activeLasso, let pdfView = canvas?.pdfView else { return }
        let point = Self.clamp(pdfView.convert(viewPoint, to: lasso.page), to: lasso.pageBounds)
        guard point != lasso.points.last else { return }
        lasso.points.append(point)
        lasso.travelled = max(lasso.travelled,
                              hypot(viewPoint.x - lasso.startViewPoint.x, viewPoint.y - lasso.startViewPoint.y))
        let path = CGMutablePath()
        path.addLines(between: lasso.points, transform: lasso.pageToView)
        path.closeSubpath()
        lasso.layer.path = path
        activeLasso = lasso
    }

    private func finishLasso() {
        guard let lasso = activeLasso, let pdfView = canvas?.pdfView else { return }
        activeLasso = nil
        lasso.layer.removeFromSuperlayer()

        let found: [PDFAnnotation]
        if lasso.travelled < 6 {
            // A tap rather than a loop: pick the one thing under the pen.
            let reach = Self.selectionReach / max(pdfView.scaleFactor, 0.01)
            let point = lasso.points[0]
            found = StrokeEraser.hits(on: lasso.page, from: point, to: point, radius: reach)
                .last { GroupEdit.isSelectable($0) }.map { [$0] } ?? []
        } else {
            found = GroupEdit.annotations(on: lasso.page, inside: lasso.points)
        }
        selectGroup(found, on: lasso.page)
    }

    // MARK: Moving and resizing a group

    /// Starts moving or resizing the current group if the press is on it. Returns false when
    /// there is no group or the press is elsewhere.
    private func beginGroupDrag(at viewPoint: CGPoint) -> Bool {
        guard let current = group, let pdfView = canvas?.pdfView else { return false }
        // Measured against the selection's own page, wherever the press is. A corner handle
        // of something that reaches the page edge sits on or just beyond that edge, where
        // asking "which page is under the pointer" answers "none".
        let page = current.page
        guard page.document != nil else { return false }

        let pagePoint = pdfView.convert(viewPoint, to: page)
        let transform = pageToViewTransform(for: page)
        let overlayPoint = convert(viewPoint, from: pdfView)
        let frame = GroupEdit.frame(of: current.annotations)
        let reach = Self.selectionReach / max(pdfView.scaleFactor, 0.01)

        var handle: ResizeHandle?
        var nearest = Self.handleReach
        for candidate in Self.groupHandles {
            let center = candidate.point(on: frame).applying(transform)
            let distance = hypot(center.x - overlayPoint.x, center.y - overlayPoint.y)
            if distance <= nearest {
                nearest = distance
                handle = candidate
            }
        }
        guard handle != nil || frame.insetBy(dx: -reach, dy: -reach).contains(pagePoint) else { return false }

        let ghost = makePreviewLayer()
        ghost.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.7).cgColor
        ghost.lineWidth = 1
        // Pictures are shown moving as see-through copies of themselves, so it is obvious
        // what is being dragged.
        var pictures: [(layer: CALayer, box: CGRect)] = []
        for annotation in current.annotations where ImageStamp.isImage(annotation) {
            guard let image = ImageStamp.image(of: annotation) else { continue }
            let layer = CALayer()
            layer.contents = image
            layer.opacity = 0.65
            layer.actions = ["position": NSNull(), "bounds": NSNull(), "frame": NSNull()]
            layer.frame = annotation.bounds.applying(transform)
            ghost.addSublayer(layer)
            pictures.append((layer, annotation.bounds))
        }
        activeGroupDrag = ActiveGroupDrag(
            page: page,
            pageBounds: page.bounds(for: pdfView.displayBox),
            annotations: current.annotations,
            frame: frame,
            handle: handle,
            startPagePoint: pagePoint,
            startViewPoint: viewPoint,
            pageToView: transform,
            ghostLines: current.annotations.filter { InkStroke.isInk($0) }.flatMap { InkStroke.pagePolylines(of: $0) },
            ghostBoxes: current.annotations.filter { !InkStroke.isInk($0) }.map(\.bounds),
            ghostPictures: pictures,
            ghost: ghost,
            currentFrame: frame)
        return true
    }

    private func continueGroupDrag(to viewPoint: CGPoint) {
        guard var drag = activeGroupDrag, let pdfView = canvas?.pdfView else { return }
        if !drag.didDrag {
            let travelled = hypot(viewPoint.x - drag.startViewPoint.x, viewPoint.y - drag.startViewPoint.y)
            guard travelled >= Self.dragThreshold else { return }
            drag.didDrag = true
        }
        let pagePoint = pdfView.convert(viewPoint, to: drag.page)
        let bounds = drag.pageBounds, frame = drag.frame
        if let handle = drag.handle {
            // No page-edge limit on size: a large picture may be made larger than the page
            // (the part beyond the edge is simply not shown).
            let roomy = bounds.insetBy(dx: -20000, dy: -20000)
            drag.currentFrame = handle.resized(frame, toward: pagePoint, within: roomy,
                                               minimumSide: ShapeTemplate.minimumSide)
        } else {
            // A group may hang over the page edge, but its centre must stay on the page, so
            // it can never be dragged out of sight and lost. (Requiring the whole group to
            // stay on the page would leave a page-wide picture unable to move at all.)
            var dx = pagePoint.x - drag.startPagePoint.x
            var dy = pagePoint.y - drag.startPagePoint.y
            dx = min(max(dx, bounds.minX - frame.midX), bounds.maxX - frame.midX)
            dy = min(max(dy, bounds.minY - frame.midY), bounds.maxY - frame.midY)
            drag.currentFrame = frame.offsetBy(dx: dx, dy: dy)
        }

        // A light outline of every member shows where the group will land.
        let mapping = GroupEdit.Mapping(old: frame, new: drag.currentFrame)
        let path = CGMutablePath()
        for line in drag.ghostLines where !line.isEmpty {
            path.addLines(between: line.map(mapping.apply), transform: drag.pageToView)
        }
        for box in drag.ghostBoxes {
            path.addRect(mapping.apply(box), transform: drag.pageToView)
        }
        drag.ghost.path = path
        for picture in drag.ghostPictures {
            picture.layer.frame = mapping.apply(picture.box).applying(drag.pageToView)
        }
        activeGroupDrag = drag
        refreshSelectionFrame()
    }

    private func finishGroupDrag() {
        guard let drag = activeGroupDrag else { return }
        activeGroupDrag = nil
        drag.ghost.removeFromSuperlayer()
        guard drag.didDrag, drag.currentFrame != drag.frame, let document = canvas?.document else {
            refreshSelectionFrame()
            return
        }
        let mapping = GroupEdit.Mapping(old: drag.frame, new: drag.currentFrame)
        let pairs = drag.annotations.compactMap { old -> (old: PDFAnnotation, new: PDFAnnotation)? in
            GroupEdit.transformed(old, by: mapping).map { (old, $0) }
        }
        document.replaceAnnotations(pairs, on: drag.page, actionName: drag.handle == nil ? "Move" : "Resize")
        selectGroup(pairs.map(\.new), on: drag.page)
    }
}
