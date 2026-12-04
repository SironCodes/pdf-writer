import AppKit

/// Watches for a tablet pen's eraser end.
///
/// A tablet sends a "proximity" event when a pen tip (or its eraser end) comes near the surface
/// and another when it leaves. That event says which end is in use. This is the only tablet
/// data the app reads: pressure and tilt are never queried, and all drawing treats the pen as
/// an ordinary pointer.
final class TabletMonitor {
    static let shared = TabletMonitor()

    private var localMonitor: Any?
    private var globalMonitor: Any?

    private static let mouseTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved,
    ]

    private init() {}

    func start() {
        guard localMonitor == nil else { return }

        // Events delivered to this app.
        let localMask: NSEvent.EventTypeMask = [
            .tabletProximity, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .mouseMoved,
        ]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: localMask) { [weak self] event in
            self?.handle(event)
            return event
        }

        // The pen may be flipped while another app is in front; without this the app would miss
        // that and draw with the eraser end. Observing tablet proximity globally does not need
        // the Accessibility permission and exposes nothing about other apps' content.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.tabletProximity]) { [weak self] event in
            self?.handle(event)
        }
    }

    private func handle(_ event: NSEvent) {
        let isMouseEvent = Self.mouseTypes.contains(event.type)

        // Proximity arrives either as its own event type or as a mouse event with a proximity
        // subtype. `subtype` and `pointingDeviceType` are only valid on those events, and
        // reading them on any other event raises an exception, hence the careful checks.
        let isProximity = event.type == .tabletProximity
            || (isMouseEvent && event.subtype == .tabletProximity)

        if isProximity {
            let isEraser = event.isEnteringProximity && event.pointingDeviceType == .eraser
            ToolState.shared.setPenEraserEndActive(isEraser)
        } else if event.type == .leftMouseDown && event.subtype == .mouseEvent {
            // A click from an ordinary mouse or trackpad: the pen cannot be in use, so clear a
            // stale flag in case the "pen left" event was never delivered.
            ToolState.shared.setPenEraserEndActive(false)
        }
    }
}
