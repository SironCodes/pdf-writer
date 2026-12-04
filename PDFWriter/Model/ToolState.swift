import AppKit
import Combine

/// The current tool and its settings. One shared instance for the whole app, so every open
/// window shows the same tool, as in most drawing apps.
final class ToolState: ObservableObject {
    static let shared = ToolState()

    private enum Keys {
        static let penColorID = "penColorID"
        static let penWidth = "penWidth"
        static let highlighterMode = "highlighterMode"
        static let highlighterColorID = "highlighterColorID"
        static let highlighterWidth = "highlighterWidth"
        static let eraserMode = "eraserMode"
        static let textColorID = "textColorID"
        static let textSize = "textSize"
    }

    /// The tool chosen in the toolbar.
    @Published var selectedTool: Tool = .pen

    @Published var penColorID: String {
        didSet { UserDefaults.standard.set(penColorID, forKey: Keys.penColorID) }
    }

    /// Pen width in PDF points.
    @Published var penWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(penWidth), forKey: Keys.penWidth) }
    }

    @Published var highlighterMode: HighlighterMode {
        didSet { UserDefaults.standard.set(highlighterMode.rawValue, forKey: Keys.highlighterMode) }
    }

    @Published var highlighterColorID: String {
        didSet { UserDefaults.standard.set(highlighterColorID, forKey: Keys.highlighterColorID) }
    }

    /// Freehand highlighter width in PDF points.
    @Published var highlighterWidth: CGFloat {
        didSet { UserDefaults.standard.set(Double(highlighterWidth), forKey: Keys.highlighterWidth) }
    }

    @Published var eraserMode: EraserMode {
        didSet { UserDefaults.standard.set(eraserMode.rawValue, forKey: Keys.eraserMode) }
    }

    /// Colour of typed text; one of the pen colour presets.
    @Published var textColorID: String {
        didSet { UserDefaults.standard.set(textColorID, forKey: Keys.textColorID) }
    }

    /// Size of typed text in PDF points.
    @Published var textSize: CGFloat {
        didSet { UserDefaults.standard.set(Double(textSize), forKey: Keys.textSize) }
    }

    /// Whether the on-screen ruler is shown. Not remembered between launches.
    @Published var isRulerVisible = false

    /// True while the eraser end of a tablet pen is near the tablet.
    @Published private(set) var isPenEraserEndActive = false

    /// The tool that pointer input should use right now. The pen's eraser end overrides the
    /// toolbar choice for as long as it is in use, then the toolbar choice applies again.
    var activeTool: Tool {
        isPenEraserEndActive ? .eraser : selectedTool
    }

    var penColor: NSColor {
        (PenPresets.colors.first { $0.id == penColorID } ?? PenPresets.colors[0]).color
    }

    var textStyle: TextBox.Style {
        TextBox.Style(fontSize: textSize,
                      color: (PenPresets.colors.first { $0.id == textColorID } ?? PenPresets.colors[0]).color)
    }

    /// Solid highlighter colour, used for text highlights (PDF viewers blend these with the text).
    var highlighterColor: NSColor {
        (HighlighterPresets.colors.first { $0.id == highlighterColorID } ?? HighlighterPresets.colors[0]).color
    }

    /// Semi-transparent highlighter colour, used for freehand strokes.
    var freehandHighlighterColor: NSColor {
        highlighterColor.withAlphaComponent(HighlighterPresets.freehandOpacity)
    }

    private init() {
        let defaults = UserDefaults.standard

        let storedPenColor = defaults.string(forKey: Keys.penColorID)
        penColorID = PenPresets.colors.contains { $0.id == storedPenColor }
            ? storedPenColor!
            : PenPresets.defaultColorID

        let storedPenWidth = CGFloat(defaults.double(forKey: Keys.penWidth))
        penWidth = PenPresets.widths.contains(storedPenWidth) ? storedPenWidth : PenPresets.defaultWidth

        highlighterMode = HighlighterMode(rawValue: defaults.string(forKey: Keys.highlighterMode) ?? "") ?? .text

        let storedHighlightColor = defaults.string(forKey: Keys.highlighterColorID)
        highlighterColorID = HighlighterPresets.colors.contains { $0.id == storedHighlightColor }
            ? storedHighlightColor!
            : HighlighterPresets.defaultColorID

        eraserMode = EraserMode(rawValue: defaults.string(forKey: Keys.eraserMode) ?? "") ?? .everything

        let storedTextColor = defaults.string(forKey: Keys.textColorID)
        textColorID = PenPresets.colors.contains { $0.id == storedTextColor }
            ? storedTextColor!
            : PenPresets.defaultColorID

        let storedTextSize = CGFloat(defaults.double(forKey: Keys.textSize))
        textSize = TextBox.sizes.contains(storedTextSize) ? storedTextSize : TextBox.defaultSize

        let storedHighlightWidth = CGFloat(defaults.double(forKey: Keys.highlighterWidth))
        highlighterWidth = HighlighterPresets.widths.contains(storedHighlightWidth)
            ? storedHighlightWidth
            : HighlighterPresets.defaultWidth
    }

    func setPenEraserEndActive(_ active: Bool) {
        // Only publish real changes: every publish redraws the toolbar.
        if isPenEraserEndActive != active {
            isPenEraserEndActive = active
        }
    }
}
