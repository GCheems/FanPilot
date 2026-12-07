import AppKit
import Observation
import SwiftUI

@MainActor
final class MenuBarController: NSObject, NSPopoverDelegate {
    private let model: PilotModel
    private let keyboardFocus: KeyboardFocusVisibility
    private let openWindow: (String) -> Void
    private let statusItem: NSStatusItem
    private var popover: NSPopover?
    private var insideClickMonitor: Any?
    private var outsideClickMonitor: Any?
    private var lastLabel: MenuBarStatusLabel?

    init(model: PilotModel, keyboardFocus: KeyboardFocusVisibility, openWindow: @escaping (String) -> Void) {
        self.model = model
        self.keyboardFocus = keyboardFocus
        self.openWindow = openWindow
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()

        statusItem.button?.target = self
        statusItem.button?.action = #selector(handleClick)
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        observeLabel()
    }

    private func observeLabel() {
        withObservationTracking {
            updateLabel(MenuBarStatusLabel(model: model))
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeLabel() }
        }
    }

    private func updateLabel(_ label: MenuBarStatusLabel) {
        guard let button = statusItem.button, label != lastLabel else { return }
        if label.iconName != lastLabel?.iconName {
            button.image = NSImage(systemSymbolName: label.iconName, accessibilityDescription: nil)
            button.image?.isTemplate = true
        }
        if label.temperature != lastLabel?.temperature || label.temperatureBand != lastLabel?.temperatureBand
            || label.rpm != lastLabel?.rpm {
            button.attributedTitle = label.attributedTitle(
                font: .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
            )
        }
        button.imagePosition = label.temperature == nil ? .imageOnly : .imageLeading
        button.setAccessibilityLabel(label.summary)
        lastLabel = label
    }

    private func makePopover() -> NSPopover {
        let panel = NSPopover()
        // The status item and popover share one toggle. AppKit's transient dismissal
        // can close the popover before the status item's mouse-up action arrives.
        panel.behavior = .applicationDefined
        panel.delegate = self
        let content = MonitorView(model: model, isPopover: true) { [weak self] id in self?.showWindow(id) }
            .environment(keyboardFocus)
            .fixedSize()
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak panel] size in
                guard let panel, size.width > 0, size.height > 0, size != panel.contentSize else { return }
                panel.contentSize = size
            }
        let hosting = NSHostingController(rootView: content)
        panel.contentViewController = hosting
        panel.contentSize = hosting.sizeThatFits(in: CGSize(width: 420, height: CGFloat.greatestFiniteMagnitude))
        return panel
    }

    @objc private func handleClick() {
        guard let button = statusItem.button else { return }
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || (event?.type == .leftMouseUp && event?.modifierFlags.contains(.control) == true) {
            showContextMenu(from: button)
        } else {
            togglePopover(from: button)
        }
    }

    private func togglePopover(from button: NSStatusBarButton) {
        if popover?.isShown == true {
            closePopover()
            return
        }
        let panel = makePopover()
        popover = panel
        panel.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if panel.isShown {
            button.highlight(true)
            monitorPopoverEvents(panel, button: button)
        }
    }

    func popoverDidClose(_ notification: Notification) {
        guard let panel = notification.object as? NSPopover, panel === popover else { return }
        clearPopover()
    }

    private func closePopover() {
        guard let panel = popover else { return }
        clearPopover()
        panel.close()
    }

    private func clearPopover() {
        removePopoverEventMonitors()
        statusItem.button?.highlight(false)
        popover = nil
    }

    private func monitorPopoverEvents(_ panel: NSPopover, button: NSStatusBarButton) {
        removePopoverEventMonitors()
        insideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) {
            [weak self, weak panel, weak button] event in
            guard let self, let panel, panel === popover, panel.isShown else { return event }
            let panelWindow = panel.contentViewController?.view.window
            if event.type == .keyDown {
                if event.keyCode == 53, event.window === panelWindow {
                    closePopover()
                    return nil
                }
            } else if event.window !== panelWindow && event.window?.parent !== panelWindow && event.window !== button?.window {
                closePopover()
            }
            return event
        }
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self, weak panel] _ in
            Task { @MainActor in
                guard let self, let panel, panel === self.popover else { return }
                self.closePopover()
            }
        }
    }

    private func removePopoverEventMonitors() {
        if let insideClickMonitor { NSEvent.removeMonitor(insideClickMonitor) }
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        insideClickMonitor = nil
        outsideClickMonitor = nil
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        closePopover()

        let menu = NSMenu()
        let monitor = NSMenuItem(title: "打开监控窗口", action: #selector(showMonitor), keyEquivalent: "")
        monitor.target = self
        menu.addItem(monitor)

        let display = NSMenuItem(title: "菜单栏显示", action: nil, keyEquivalent: "")
        let formats = NSMenu()
        for option in MenuBarDisplay.allCases {
            let item = NSMenuItem(title: option.rawValue, action: #selector(changeDisplay(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.rawValue
            item.state = model.menuBarDisplay == option ? .on : .off
            formats.addItem(item)
        }
        display.submenu = formats
        menu.addItem(display)

        menu.addItem(.separator())
        let quit = NSMenuItem(title: "退出 FanPilot", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = NSApp
        menu.addItem(quit)

        button.highlight(true)
        defer { button.highlight(false) }
        let bottom = button.isFlipped ? button.bounds.maxY : button.bounds.minY
        menu.popUp(positioning: nil, at: CGPoint(x: button.bounds.minX, y: bottom), in: button)
    }

    @objc private func changeDisplay(_ item: NSMenuItem) {
        guard let value = item.representedObject as? String, let option = MenuBarDisplay(rawValue: value) else { return }
        model.menuBarDisplay = option
    }

    @objc private func showMonitor() { showWindow("monitor") }

    private func showWindow(_ id: String) {
        closePopover()
        openWindow(id)
        NSApp.activate()
    }
}
