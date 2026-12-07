import AppKit
import Observation

@Observable @MainActor
final class KeyboardFocusVisibility {
    private(set) var isVisible = false
    @ObservationIgnored private var monitor: Any?

    func start() {
        let events: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
            MainActor.assumeIsolated {
                let keyboard = event.type == .keyDown
                if let self, self.isVisible != keyboard { self.isVisible = keyboard }
            }
            return event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}
