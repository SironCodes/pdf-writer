import PDFKit
import SwiftUI

/// The page sidebar: a small picture of every page. Click one to go to it, drag one to move
/// it, and right-click one (or use the buttons underneath) to delete it or add a page after it.
struct PageSidebar: View {
    @ObservedObject var canvas: CanvasController

    static let width: CGFloat = 150

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                List(selection: selectedPage) {
                    ForEach(Array(canvas.pages.enumerated()), id: \.element) { index, page in
                        row(for: page, number: index + 1)
                            .tag(page)
                    }
                    .onMove { source, destination in
                        canvas.movePages(from: source, to: destination)
                    }
                }
                .listStyle(.sidebar)
                .onChange(of: canvas.pageIndex) { _, newIndex in
                    // Keep the page being viewed in sight as the document scrolls.
                    if canvas.pages.indices.contains(newIndex) {
                        proxy.scrollTo(canvas.pages[newIndex])
                    }
                }
            }
            Divider()
            HStack(spacing: 4) {
                button("plus", label: "New page", help: "New blank page after the selected one (⌘N)") {
                    canvas.insertBlankPage()
                }
                button("trash", label: "Delete page", help: "Delete the selected page (⌘⌫)") {
                    canvas.deleteCurrentPage()
                }
                .disabled(canvas.pageCount <= 1)
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
        }
        .frame(width: Self.width)
        .background(.bar)
    }

    /// The list's selection is simply the page on show: picking a row goes to that page.
    private var selectedPage: Binding<PDFPage?> {
        Binding(
            get: { canvas.pages.indices.contains(canvas.pageIndex) ? canvas.pages[canvas.pageIndex] : nil },
            set: { page in
                if let page { canvas.go(to: page) }
            }
        )
    }

    private func row(for page: PDFPage, number: Int) -> some View {
        // Reading the revision makes this row redraw when something is drawn on a page.
        let _ = canvas.thumbnailRevision
        return VStack(spacing: 4) {
            Image(nsImage: page.thumbnail(of: CGSize(width: 220, height: 300), for: .cropBox))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: 104, maxHeight: 140)
                .border(Color.secondary.opacity(0.4), width: 0.5)
            Text("\(number)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
        .accessibilityLabel("Page \(number)")
        .contextMenu {
            Button("New Page After This One") { canvas.insertBlankPage(after: page) }
            Button("Delete Page") { canvas.deletePage(page) }
                .disabled(canvas.pageCount <= 1)
        }
    }

    private func button(_ symbol: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13))
                .frame(width: 26, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(label)
    }
}
