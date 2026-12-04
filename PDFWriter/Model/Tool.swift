import AppKit

/// The annotation tools available in the toolbar. Later phases add more cases.
/// The order here is the order in the toolbar and the Tools menu (⌘1, ⌘2, …).
enum Tool: String, CaseIterable, Identifiable {
    /// Lets PDFKit handle the pointer: scroll, select and copy text.
    case select
    case pen
    /// Types text into an outlined box on the page.
    case text
    case highlighter
    /// Removes every whole stroke, highlight or redaction box it touches.
    case eraser
    /// Marks a rectangle whose content is permanently removed when the document is saved.
    case redact
    /// Selects a stroke or shape so it can be moved, resized or deleted.
    case arrange
    /// Selects several things at once by drawing a loop round them.
    case lasso

    var id: String { rawValue }

    var title: String {
        switch self {
        case .select: return "Select"
        case .pen: return "Pen"
        case .text: return "Text"
        case .highlighter: return "Highlighter"
        case .eraser: return "Eraser"
        case .redact: return "Redact"
        case .arrange: return "Move"
        case .lasso: return "Lasso"
        }
    }

    /// SF Symbols name for the toolbar icon.
    var symbolName: String {
        switch self {
        case .select: return "cursorarrow"
        case .pen: return "pencil.tip"
        case .text: return "textformat"
        case .highlighter: return "highlighter"
        case .eraser: return "eraser"
        case .redact: return "rectangle.fill"
        case .arrange: return "arrow.up.and.down.and.arrow.left.and.right"
        case .lasso: return "lasso"
        }
    }

    var helpText: String {
        let shortcut = "⌘\((Tool.allCases.firstIndex(of: self) ?? 0) + 1)"
        switch self {
        case .select: return "Select: scroll and select text (\(shortcut))"
        case .pen: return "Pen: draw strokes (\(shortcut))"
        case .text: return "Text: click or drag on the page to type in a box; click existing text to edit it (\(shortcut))"
        case .highlighter: return "Highlighter: highlight text or draw freehand (\(shortcut))"
        case .eraser: return "Eraser: remove whole strokes or objects; choose which in the row below (\(shortcut))"
        case .redact: return "Redact: drag a box; its content is permanently removed on save (\(shortcut))"
        case .arrange: return "Move: click a stroke, shape or text box, then drag it, resize it by its handles, or delete it (\(shortcut))"
        case .lasso: return "Lasso: draw a loop round several things, then move, resize, delete, cut or copy them together (\(shortcut))"
        }
    }
}

/// What the eraser is allowed to remove. Separate modes make it possible to rub out
/// handwriting next to a shape or a text box without taking that with it, and the reverse.
enum EraserMode: String, CaseIterable, Identifiable {
    /// Anything it touches.
    case everything
    /// Only the part of a stroke or shape under the eraser; what is left stays as shorter pieces.
    case partial
    /// Handwriting only: pen and freehand-highlighter strokes.
    case strokes
    /// Inserted objects only: shapes, text boxes, text highlights and redaction boxes.
    case objects

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everything: return "Erase everything"
        case .partial: return "Partial eraser"
        case .strokes: return "Stroke eraser"
        case .objects: return "Object eraser"
        }
    }

    var symbolName: String {
        switch self {
        case .everything: return "eraser"
        case .partial: return "eraser.line.dashed"
        case .strokes: return "scribble"
        case .objects: return "square.on.circle"
        }
    }

    var helpText: String {
        switch self {
        case .everything: return "Erase everything the eraser touches"
        case .partial: return "Partial eraser: rub out only the part of a stroke under the eraser"
        case .strokes: return "Stroke eraser: remove handwriting only, leaving shapes and text"
        case .objects: return "Object eraser: remove shapes, text boxes, highlights and redaction boxes, leaving handwriting"
        }
    }

    var hint: String {
        switch self {
        case .everything: return "Drag across strokes, shapes, text, highlights or redaction boxes to remove them."
        case .partial: return "Rub over part of a stroke or shape to remove just that part. Text and highlights are left alone."
        case .strokes: return "Drag across handwriting to remove it. Shapes and text are left alone."
        case .objects: return "Drag across shapes, text boxes, highlights or redaction boxes. Handwriting is left alone."
        }
    }
}

enum HighlighterMode: String, CaseIterable, Identifiable {
    /// Drag across text; the highlight snaps to the text lines.
    case text
    /// Draw a wide semi-transparent stroke anywhere.
    case freehand

    var id: String { rawValue }

    var title: String {
        switch self {
        case .text: return "Text highlight"
        case .freehand: return "Freehand highlight"
        }
    }

    var symbolName: String {
        switch self {
        case .text: return "character.cursor.ibeam"
        case .freehand: return "scribble"
        }
    }

    var helpText: String {
        switch self {
        case .text: return "Text highlight: drag across text; snaps to the lines"
        case .freehand: return "Freehand highlight: draw a semi-transparent stroke"
        }
    }
}

struct ColorPreset: Identifiable, Equatable {
    let id: String
    let name: String
    let red: CGFloat
    let green: CGFloat
    let blue: CGFloat

    /// Fixed sRGB values (not system colours), so a saved PDF looks the same in light and dark mode.
    var color: NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}

enum PenPresets {
    static let colors: [ColorPreset] = [
        ColorPreset(id: "black", name: "Black", red: 0.00, green: 0.00, blue: 0.00),
        ColorPreset(id: "blue", name: "Blue", red: 0.00, green: 0.33, blue: 0.85),
        ColorPreset(id: "red", name: "Red", red: 0.84, green: 0.10, blue: 0.10),
        ColorPreset(id: "green", name: "Green", red: 0.00, green: 0.55, blue: 0.25),
        ColorPreset(id: "orange", name: "Orange", red: 0.95, green: 0.50, blue: 0.00),
        ColorPreset(id: "purple", name: "Purple", red: 0.50, green: 0.20, blue: 0.75),
    ]

    /// Stroke widths in PDF points (1 point = 1/72 inch on the page).
    static let widths: [CGFloat] = [1, 2, 3.5, 6]

    static let defaultColorID = "black"
    static let defaultWidth: CGFloat = 2

    /// Eraser radius in screen points, so the eraser feels the same size at any zoom level.
    static let eraserRadius: CGFloat = 9
}

enum HighlighterPresets {
    static let colors: [ColorPreset] = [
        ColorPreset(id: "yellow", name: "Yellow", red: 1.00, green: 0.90, blue: 0.20),
        ColorPreset(id: "green", name: "Green", red: 0.50, green: 0.90, blue: 0.40),
        ColorPreset(id: "pink", name: "Pink", red: 1.00, green: 0.55, blue: 0.75),
        ColorPreset(id: "blue", name: "Blue", red: 0.45, green: 0.78, blue: 1.00),
        ColorPreset(id: "orange", name: "Orange", red: 1.00, green: 0.68, blue: 0.25),
    ]

    /// Freehand highlighter widths in PDF points.
    static let widths: [CGFloat] = [8, 14, 22]

    static let defaultColorID = "yellow"
    static let defaultWidth: CGFloat = 14

    /// Opacity of a freehand highlighter stroke (0 = invisible, 1 = solid).
    static let freehandOpacity: CGFloat = 0.4
}
