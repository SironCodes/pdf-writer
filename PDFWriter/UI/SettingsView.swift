import AppKit
import SwiftUI

/// The content of the Settings window (app menu > Settings…, ⌘,).
struct SettingsView: View {
    @ObservedObject var settings: AppSettings

    var body: some View {
        Form {
            Section("Writing") {
                Toggle("Smooth writing", isOn: $settings.smoothWriting)
                Text("Evens out small hand tremors in pen and freehand highlighter strokes. Turn it off to keep strokes exactly as drawn.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Toggle("Straight-line mode", isOn: $settings.straightLineMode)
                Text("Pen and freehand highlighter strokes become one straight line from where you press to where you lift. The same switch is in the toolbar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Pages") {
                Picker("Shape of new pages", selection: $settings.newPageFormatID) {
                    Text("Same as the page before").tag("")
                    ForEach(settings.pageFormats) { format in
                        Text(format.title).tag(format.id)
                    }
                }
                Text("Applies to New Page and to new documents (which use US Letter when this is set to follow the page before). Add your own shapes, or reshape a whole PDF, from the page-shape button in the toolbar.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Section("Saving") {
                Toggle("Autosave", isOn: $settings.autosaveEnabled)
                Picker("Save every", selection: $settings.autosaveInterval) {
                    ForEach(AppSettings.autosaveIntervals, id: \.self) { interval in
                        Text(AppSettings.describe(interval: interval)).tag(interval)
                    }
                }
                .disabled(!settings.autosaveEnabled)
                Text("""
                    Autosave writes your changes into the open PDF file without asking. It skips \
                    documents that have not been saved as a PDF yet (such as an opened image) and \
                    documents with redaction boxes waiting to be applied.
                    """)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Hosts `SettingsView` in a window. One shared instance: choosing Settings again brings the
/// existing window forward.
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let hostingView = NSHostingView(rootView: SettingsView(settings: .shared))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: hostingView.fittingSize),
                              styleMask: [.titled, .closable],
                              backing: .buffered,
                              defer: false)
        window.title = "Settings"
        window.contentView = hostingView
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("SettingsWindowController is created in code, not from a storyboard or XIB.")
    }

    func show() {
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
