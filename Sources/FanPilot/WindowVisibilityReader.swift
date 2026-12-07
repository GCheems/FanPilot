import AppKit
import SwiftUI

struct WindowVisibilityReader: NSViewRepresentable {
    let onChange: @MainActor (Bool) -> Void

    func makeNSView(context: Context) -> Reporter {
        let view = Reporter()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ view: Reporter, context: Context) {
        view.onChange = onChange
    }

    final class Reporter: NSView {
        var onChange: (@MainActor (Bool) -> Void)?
        private var lastVisibility = false

        deinit { NotificationCenter.default.removeObserver(self) }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self)
            if let window {
                for name in [NSWindow.didChangeOcclusionStateNotification,
                             NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                    center.addObserver(self, selector: #selector(report), name: name, object: window)
                }
            }
            report()
        }

        override func viewDidHide() { super.viewDidHide(); report() }
        override func viewDidUnhide() { super.viewDidUnhide(); report() }

        @objc private func report() {
            // AppKit may report a window move while SwiftUI is updating the host view.
            Task { @MainActor [weak self] in
                guard let self else { return }
                let visible = window.map { $0.isVisible && !$0.isMiniaturized && $0.occlusionState.contains(.visible) } == true
                    && !isHiddenOrHasHiddenAncestor
                guard visible != lastVisibility else { return }
                lastVisibility = visible
                onChange?(visible)
            }
        }
    }
}
