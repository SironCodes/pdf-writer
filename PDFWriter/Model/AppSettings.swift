import Combine
import Foundation

/// App-wide preferences, shown in the Settings window and as toolbar shortcuts.
/// Values are stored in UserDefaults, so they persist between launches.
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private enum Keys {
        static let smoothWriting = "smoothWriting"
        static let autosaveEnabled = "autosaveEnabled"
        static let autosaveInterval = "autosaveInterval"
        static let straightLineMode = "straightLineMode"
        static let customPageFormats = "customPageFormats"
        static let newPageFormatID = "newPageFormatID"
    }

    /// Choices offered for the autosave interval, in seconds.
    static let autosaveIntervals: [TimeInterval] = [30, 60, 120, 300, 600]
    static let defaultAutosaveInterval: TimeInterval = 60

    /// Smooths hand jitter out of pen and freehand-highlighter strokes.
    @Published var smoothWriting: Bool {
        didSet { UserDefaults.standard.set(smoothWriting, forKey: Keys.smoothWriting) }
    }

    /// When on, a pen or freehand-highlighter drag draws one straight line from where the pen
    /// went down to where it is now, instead of following the pen.
    @Published var straightLineMode: Bool {
        didSet { UserDefaults.standard.set(straightLineMode, forKey: Keys.straightLineMode) }
    }

    /// Saves edited documents automatically. Off by default because it overwrites the open PDF
    /// without asking.
    @Published var autosaveEnabled: Bool {
        didSet { UserDefaults.standard.set(autosaveEnabled, forKey: Keys.autosaveEnabled) }
    }

    /// Seconds between automatic saves.
    @Published var autosaveInterval: TimeInterval {
        didSet { UserDefaults.standard.set(autosaveInterval, forKey: Keys.autosaveInterval) }
    }

    /// Page shapes the user has added.
    @Published private(set) var customPageFormats: [PageFormat] {
        didSet {
            UserDefaults.standard.set(try? JSONEncoder().encode(customPageFormats), forKey: Keys.customPageFormats)
        }
    }

    /// The shape given to new pages and new documents. Empty means "the same as the page it
    /// follows" for a new page, and US Letter for a new document.
    @Published var newPageFormatID: String {
        didSet { UserDefaults.standard.set(newPageFormatID, forKey: Keys.newPageFormatID) }
    }

    var pageFormats: [PageFormat] { PageFormat.suggested + customPageFormats }

    var newPageFormat: PageFormat? {
        pageFormats.first { $0.id == newPageFormatID }
    }

    /// Adds a custom shape (or finds the existing one with the same ratio) and returns it.
    @discardableResult
    func addCustomPageFormat(width: Double, height: Double) -> PageFormat? {
        guard width > 0, height > 0, width.isFinite, height.isFinite,
              // Beyond 10:1 a page is a ribbon; treat it as a typing mistake.
              width / height <= 10, height / width <= 10
        else { return nil }
        let format = PageFormat(name: "", width: width, height: height)
        if let existing = pageFormats.first(where: { $0.id == format.id }) { return existing }
        customPageFormats.append(format)
        return format
    }

    func removeCustomPageFormat(_ format: PageFormat) {
        customPageFormats.removeAll { $0.id == format.id }
        if newPageFormatID == format.id { newPageFormatID = "" }
    }

    private init() {
        let defaults = UserDefaults.standard
        customPageFormats = defaults.data(forKey: Keys.customPageFormats)
            .flatMap { try? JSONDecoder().decode([PageFormat].self, from: $0) } ?? []
        newPageFormatID = defaults.string(forKey: Keys.newPageFormatID) ?? ""
        // `object(forKey:)` is nil when nothing was ever stored, which lets the default be `true`.
        smoothWriting = defaults.object(forKey: Keys.smoothWriting) as? Bool ?? true
        straightLineMode = defaults.bool(forKey: Keys.straightLineMode)
        autosaveEnabled = defaults.bool(forKey: Keys.autosaveEnabled)
        let storedInterval = defaults.double(forKey: Keys.autosaveInterval)
        autosaveInterval = Self.autosaveIntervals.contains(storedInterval)
            ? storedInterval
            : Self.defaultAutosaveInterval
    }

    static func describe(interval: TimeInterval) -> String {
        if interval < 60 {
            return "\(Int(interval)) seconds"
        }
        let minutes = Int(interval / 60)
        return minutes == 1 ? "1 minute" : "\(minutes) minutes"
    }
}
