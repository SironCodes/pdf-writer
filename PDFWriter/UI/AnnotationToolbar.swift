import SwiftUI

/// The annotation toolbar pinned to the top of every document window.
///
/// It is ordinary window content rather than a system toolbar (NSToolbar): the system one hides
/// itself in full-screen mode, and this toolbar must stay visible there (Phase 5).
///
/// It has two rows. The top row holds everything that is always available; the second row
/// holds the settings of whichever tool is chosen. Two rows keep the toolbar narrow enough for
/// a small laptop screen.
struct AnnotationToolbar: View {
    @ObservedObject var canvas: CanvasController
    @ObservedObject var tools: ToolState
    @ObservedObject var settings: AppSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                toggleButton("sidebar.left",
                             isOn: canvas.isSidebarVisible && !canvas.isFullScreen,
                             label: "Page sidebar",
                             help: canvas.isFullScreen
                                ? "The page sidebar is hidden in full screen"
                                : "Page sidebar (⌥⌘S): see, reorder and delete pages") {
                    canvas.toggleSidebar()
                }
                .disabled(canvas.isFullScreen)
                separator
                toolButtons
                separator
                drawingAids
                separator
                undoButtons
                separator
                settingToggles
                Spacer(minLength: 12)
                pageControls
                separator
                zoomControls
                separator
                iconButton(canvas.isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           label: canvas.isFullScreen ? "Exit full screen" : "Enter full screen",
                           help: canvas.isFullScreen ? "Exit full screen (Esc or ⌃⌘F)" : "Full screen (⌃⌘F)") {
                    canvas.toggleFullScreen()
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 4)

            HStack(spacing: 10) {
                toolOptions
                Spacer(minLength: 0)
            }
            .frame(height: 28)
            .padding(.horizontal, 12)
            .padding(.bottom, 5)
        }
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private var separator: some View {
        Divider().frame(height: 22)
    }

    // MARK: Tools

    private var toolButtons: some View {
        HStack(spacing: 4) {
            ForEach(Tool.allCases) { tool in
                Button {
                    tools.selectedTool = tool
                } label: {
                    Image(systemName: tool.symbolName)
                        .font(.system(size: 15, weight: .medium))
                        .frame(width: 32, height: 26)
                        .background(highlight(isOn: tools.activeTool == tool))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(helpText(for: tool))
                .accessibilityLabel(tool.title)
                .accessibilityAddTraits(tools.activeTool == tool ? .isSelected : [])
            }
        }
    }

    private func helpText(for tool: Tool) -> String {
        if tool == .eraser && tools.isPenEraserEndActive {
            return "Stroke eraser: active because the pen's eraser end is in use"
        }
        return tool.helpText
    }

    // MARK: Options for the selected tool

    /// Shows only the settings that apply to the tool chosen in the toolbar. It follows the
    /// chosen tool, not the pen's eraser end, so flipping the pen does not make the toolbar jump.
    @ViewBuilder
    private var toolOptions: some View {
        switch tools.selectedTool {
        case .pen:
            swatches(PenPresets.colors, selectedID: tools.penColorID, kind: "pen") { tools.penColorID = $0 }
            separator
            widthButtons(PenPresets.widths, selected: tools.penWidth, scale: 1, kind: "Pen") { tools.penWidth = $0 }
        case .text:
            textSizeButtons
            separator
            swatches(PenPresets.colors, selectedID: tools.textColorID, kind: "text") { tools.textColorID = $0 }
            separator
            listButtons
            hint(canvas.isEditingText
                 ? "Click outside the box or press Esc to finish."
                 : "Click or drag on the page to type; click existing text to edit it.")
        case .highlighter:
            highlighterModeButtons
            separator
            swatches(HighlighterPresets.colors, selectedID: tools.highlighterColorID, kind: "highlighter") {
                tools.highlighterColorID = $0
            }
            if tools.highlighterMode == .freehand {
                separator
                // Drawn at 40% of real size so the widest preset still fits in the button.
                widthButtons(HighlighterPresets.widths, selected: tools.highlighterWidth, scale: 0.4, kind: "Highlighter") {
                    tools.highlighterWidth = $0
                }
            }
        case .redact:
            Label("Redactions become permanent when you save", systemImage: "exclamationmark.triangle.fill")
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help("Until you save, a redaction box can be removed with Undo or the eraser. Saving deletes the content under it for good.")
        case .arrange:
            Button {
                canvas.deleteSelection()
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canvas.hasSelection)
            .help("Delete the selected stroke or shape (Delete key)")
            hint(canvas.hasSelection
                 ? "Drag to move. Corner handles resize in proportion; side handles stretch."
                 : "Click a stroke, shape or text box to select it.")
        case .lasso:
            Button {
                canvas.deleteSelection()
            } label: {
                Label("Delete", systemImage: "trash")
                    .font(.callout)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canvas.hasSelection)
            .help("Delete everything selected (Delete key)")
            hint(canvas.hasSelection
                 ? "Drag to move, drag a corner to resize. ⌘X cuts, ⌘C copies, ⌘V pastes."
                 : "Draw a loop round things to select them, or tap one. ⌘V pastes, including screenshots.")
        case .select:
            hint("Scroll the document, and select or copy its text.")
        case .eraser:
            eraserModeButtons
            hint(tools.eraserMode.hint)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    // MARK: Ruler, straight lines, shapes, new page

    private var drawingAids: some View {
        HStack(spacing: 4) {
            toggleButton("ruler",
                         isOn: tools.isRulerVisible,
                         label: "Ruler",
                         help: "Ruler (⌘R): drag its middle to move it and its ends to turn it. A stroke started against an edge follows that edge.") {
                tools.isRulerVisible.toggle()
            }
            toggleButton("line.diagonal",
                         isOn: settings.straightLineMode,
                         label: "Straight-line mode",
                         help: "Straight-line mode (⌘L): \(settings.straightLineMode ? "on" : "off"). Each stroke is one straight line from press to lift. Holding ⌘ while drawing does the same for one stroke.") {
                settings.straightLineMode.toggle()
            }
            Menu {
                ForEach(ShapeKind.allCases) { kind in
                    Button {
                        canvas.insertShape(kind)
                    } label: {
                        Label(kind.title, systemImage: kind.symbolName)
                    }
                }
            } label: {
                Image(systemName: "square.on.circle")
                    .font(.system(size: 14))
                    .frame(width: 30, height: 26)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Insert a shape in the pen's colour and width")
            .accessibilityLabel("Insert shape")

            iconButton("doc.badge.plus", label: "New page", help: "New blank page after this one (⌘N)") {
                canvas.insertBlankPage()
            }
            iconButton("xmark.bin", label: "Clear page", help: "Clear page (⇧E): remove everything drawn on this page. Undo brings it back.") {
                canvas.clearCurrentPage()
            }
            pageShapeMenu
        }
    }

    private var textSizeButtons: some View {
        HStack(spacing: 4) {
            ForEach(TextBox.sizes, id: \.self) { size in
                let isSelected = tools.textSize == size
                Button {
                    tools.textSize = size
                } label: {
                    Text(Self.format(size))
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .frame(width: 30, height: 24)
                        .background(highlight(isOn: isSelected))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Text size \(Self.format(size)) pt")
                .accessibilityLabel("Text size \(Self.format(size)) points")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    /// Bullets and numbers apply to the line being typed, so they need an open text box.
    private var listButtons: some View {
        HStack(spacing: 4) {
            iconButton("list.bullet", label: "Bulleted list", help: "Bulleted list (⇧⌘8): start or stop bullets on the current line") {
                canvas.toggleList(.bullet)
            }
            iconButton("list.number", label: "Numbered list", help: "Numbered list (⇧⌘7): start or stop numbering on the current line") {
                canvas.toggleList(.numbered)
            }
        }
        .disabled(!canvas.isEditingText)
    }

    /// Chooses the shape (aspect ratio) of new pages, and can reshape the whole document.
    private var pageShapeMenu: some View {
        Menu {
            Section("New pages") {
                // Toggles show a tick beside the one in use.
                Toggle("Same as the page before", isOn: Binding(
                    get: { settings.newPageFormatID.isEmpty },
                    set: { _ in settings.newPageFormatID = "" }))
                ForEach(settings.pageFormats) { format in
                    Toggle(format.title, isOn: Binding(
                        get: { settings.newPageFormatID == format.id },
                        set: { _ in settings.newPageFormatID = format.id }))
                }
            }
            Divider()
            Menu("Change Every Page To") {
                ForEach(settings.pageFormats) { format in
                    Button(format.title) { canvas.applyPageFormat(format) }
                }
            }
            Divider()
            Button("Add Custom Shape…") { canvas.addCustomPageFormat() }
            if !settings.customPageFormats.isEmpty {
                Menu("Remove Custom Shape") {
                    ForEach(settings.customPageFormats) { format in
                        Button(format.title) { settings.removeCustomPageFormat(format) }
                    }
                }
            }
        } label: {
            Image(systemName: "aspectratio")
                .font(.system(size: 14))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Page shape: choose the aspect ratio of new pages, or change every page of this PDF")
        .accessibilityLabel("Page shape")
    }

    private var eraserModeButtons: some View {
        HStack(spacing: 4) {
            ForEach(EraserMode.allCases) { mode in
                let isSelected = tools.eraserMode == mode
                Button {
                    tools.eraserMode = mode
                } label: {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: 14))
                        .frame(width: 30, height: 26)
                        .background(highlight(isOn: isSelected))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.helpText)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private var highlighterModeButtons: some View {
        HStack(spacing: 4) {
            ForEach(HighlighterMode.allCases) { mode in
                let isSelected = tools.highlighterMode == mode
                Button {
                    tools.highlighterMode = mode
                } label: {
                    Image(systemName: mode.symbolName)
                        .font(.system(size: 14))
                        .frame(width: 30, height: 26)
                        .background(highlight(isOn: isSelected))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode.helpText)
                .accessibilityLabel(mode.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func swatches(_ presets: [ColorPreset],
                          selectedID: String,
                          kind: String,
                          select: @escaping (String) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(presets) { preset in
                let isSelected = selectedID == preset.id
                Button {
                    select(preset.id)
                } label: {
                    Circle()
                        .fill(Color(nsColor: preset.color))
                        .frame(width: 16, height: 16)
                        .padding(3)
                        .overlay(
                            Circle().strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 2)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("\(preset.name) \(kind)")
                .accessibilityLabel("\(preset.name) \(kind) colour")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func widthButtons(_ widths: [CGFloat],
                              selected: CGFloat,
                              scale: CGFloat,
                              kind: String,
                              select: @escaping (CGFloat) -> Void) -> some View {
        HStack(spacing: 4) {
            ForEach(widths, id: \.self) { width in
                let isSelected = selected == width
                Button {
                    select(width)
                } label: {
                    Capsule()
                        .fill(Color.primary)
                        .frame(width: 18, height: max(width * scale, 1))
                        .frame(width: 30, height: 26)
                        .background(highlight(isOn: isSelected))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("\(kind) width \(Self.format(width)) pt")
                .accessibilityLabel("\(kind) width \(Self.format(width)) points")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private static func format(_ width: CGFloat) -> String {
        width == width.rounded() ? String(Int(width)) : String(format: "%.1f", Double(width))
    }

    // MARK: Undo / redo

    private var undoButtons: some View {
        HStack(spacing: 4) {
            iconButton("arrow.uturn.backward", label: "Undo", help: "Undo (⌘Z)") { canvas.undo() }
                .disabled(!canvas.canUndo)
            iconButton("arrow.uturn.forward", label: "Redo", help: "Redo (⇧⌘Z)") { canvas.redo() }
                .disabled(!canvas.canRedo)
        }
    }

    // MARK: Settings shortcuts

    private var settingToggles: some View {
        HStack(spacing: 4) {
            toggleButton("scribble.variable",
                         isOn: settings.smoothWriting,
                         label: "Smooth writing",
                         help: "Smooth writing: \(settings.smoothWriting ? "on" : "off")") {
                settings.smoothWriting.toggle()
            }
            toggleButton("clock.arrow.circlepath",
                         isOn: settings.autosaveEnabled,
                         label: "Autosave",
                         help: settings.autosaveEnabled
                            ? "Autosave: on, every \(AppSettings.describe(interval: settings.autosaveInterval)). Change the interval in Settings (⌘,)"
                            : "Autosave: off") {
                settings.autosaveEnabled.toggle()
            }
        }
    }

    private func toggleButton(_ symbol: String,
                              isOn: Bool,
                              label: String,
                              help: String,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 30, height: 26)
                .background(highlight(isOn: isOn))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityAddTraits(.isToggle)
    }

    // MARK: Pages

    private var pageControls: some View {
        HStack(spacing: 4) {
            iconButton("chevron.up", label: "Previous page", help: "Previous page (⌘[)") { canvas.goToPreviousPage() }
                .disabled(canvas.pageIndex <= 0)
            Text(canvas.pageCount > 0 ? "\(canvas.pageIndex + 1) / \(canvas.pageCount)" : "–")
                .monospacedDigit()
                .frame(minWidth: 54)
                .accessibilityLabel("Page \(canvas.pageIndex + 1) of \(canvas.pageCount)")
            iconButton("chevron.down", label: "Next page", help: "Next page (⌘])") { canvas.goToNextPage() }
                .disabled(canvas.pageIndex >= canvas.pageCount - 1)
        }
    }

    // MARK: Zoom

    private var zoomControls: some View {
        HStack(spacing: 4) {
            iconButton("minus.magnifyingglass", label: "Zoom out", help: "Zoom out (⌘−)") { canvas.zoomOut() }
            Text("\(canvas.zoomPercent)%")
                .monospacedDigit()
                .frame(minWidth: 46)
                .accessibilityLabel("Zoom \(canvas.zoomPercent) percent")
            iconButton("plus.magnifyingglass", label: "Zoom in", help: "Zoom in (⌘+)") { canvas.zoomIn() }
            iconButton("arrow.left.and.right", label: "Zoom to fit",
                       help: canvas.isFullScreen ? "Fit the whole page (⌘9)" : "Fit page width (⌘9)") { canvas.zoomToFit() }
        }
    }

    // MARK: Building blocks

    private func iconButton(_ symbol: String,
                            label: String,
                            help: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 28, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }

    private func highlight(isOn: Bool) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(isOn ? Color.accentColor.opacity(0.25) : Color.clear)
    }
}
