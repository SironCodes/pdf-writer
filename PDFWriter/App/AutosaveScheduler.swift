import AppKit
import Combine

/// Runs the timed autosave. One timer serves every open document.
final class AutosaveScheduler {
    static let shared = AutosaveScheduler()

    private var timer: Timer?
    private var retryTimer: Timer?
    private var settingsObserver: AnyCancellable?

    private init() {}

    func start() {
        guard settingsObserver == nil else { return }
        let settings = AppSettings.shared
        // Fires once now with the current values, then again whenever either setting changes.
        settingsObserver = settings.$autosaveEnabled
            .combineLatest(settings.$autosaveInterval)
            .sink { [weak self] enabled, interval in
                self?.reschedule(enabled: enabled, interval: interval)
            }
    }

    private func reschedule(enabled: Bool, interval: TimeInterval) {
        timer?.invalidate()
        timer = nil
        retryTimer?.invalidate()
        retryTimer = nil
        guard enabled else { return }

        let timer = Timer.scheduledTimer(withTimeInterval: max(interval, 5), repeats: true) { [weak self] _ in
            self?.saveAll()
        }
        // Lets macOS batch the timer with other work; exact timing does not matter here.
        timer.tolerance = interval * 0.1
        self.timer = timer
    }

    private func saveAll() {
        // Saving a large PDF takes a moment. Never do it while the pen is down, or the stroke
        // being drawn would stutter. Try again shortly instead.
        guard NSEvent.pressedMouseButtons == 0 else {
            retryTimer?.invalidate()
            retryTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: false) { [weak self] _ in
                self?.saveAll()
            }
            return
        }
        for case let document as PDFWriterDocument in NSDocumentController.shared.documents {
            document.performTimedAutosave()
        }
    }
}
