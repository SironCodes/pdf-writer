import SwiftUI

/// The content of a document window: the always-visible toolbar above the PDF canvas.
struct DocumentRootView: View {
    @ObservedObject var canvas: CanvasController
    @ObservedObject var tools: ToolState

    var body: some View {
        VStack(spacing: 0) {
            AnnotationToolbar(canvas: canvas, tools: tools, settings: .shared)
            Divider()
            HStack(spacing: 0) {
                // Full-screen shows the page and the toolbar only, so the sidebar steps aside.
                if canvas.isSidebarVisible && !canvas.isFullScreen {
                    PageSidebar(canvas: canvas)
                    Divider()
                }
                CanvasHostView(canvas: canvas)
            }
        }
        // In full-screen the window covers the whole display. On a MacBook with a camera
        // housing ("notch") the toolbar starts just below it, with black beside it.
        .padding(.top, canvas.fullScreenTopInset)
        .background(canvas.isFullScreen ? Color.black : Color.clear)
        .ignoresSafeArea()
    }
}

/// Places the AppKit canvas (PDF view + drawing overlay) inside the SwiftUI layout.
struct CanvasHostView: NSViewRepresentable {
    let canvas: CanvasController

    func makeNSView(context: Context) -> NSView {
        canvas.containerView
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
