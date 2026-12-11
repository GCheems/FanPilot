import AppKit
import FanPilotCore
import OSLog
import SwiftUI

@main
struct FanPilotApp: App {
    @NSApplicationDelegateAdaptor(PilotDelegate.self) private var delegate

    init() {
        if CommandLine.arguments.contains("--inspect") {
            let hardware = Hardware()
            let sample = hardware.telemetry()
            let cpu = sample.cpu.map { String(format: "%.2f", $0) } ?? "unavailable"
            let gpu = sample.gpu.map { String(format: "%.2f", $0) } ?? "unavailable"
            let rpm = sample.fan.map { String(format: "%.0f", $0.actual) } ?? "unavailable"
            let mode = sample.fan?.mode.map { String($0) } ?? "unavailable"
            print("\(sample.identity.model) macOS \(sample.identity.systemVersion) verified=\(sample.identity.verified)")
            print("CPU=\(cpu) °C GPU=\(gpu) °C fan=\(rpm) RPM mode=\(mode)")
            print("Temperature keys: CPU=\(sample.cpuSensors.available)/\(sample.cpuSensors.total) GPU=\(sample.gpuSensors.available)/\(sample.gpuSensors.total)")
            exit(sample.fan == nil ? EX_UNAVAILABLE : EX_OK)
        }
    }

    var body: some Scene {
        Window("FanPilot", id: "monitor") {
            MonitorWindowContent(delegate: delegate)
                .containerBackground(.ultraThinMaterial, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(.presented)
        .defaultPosition(.center)
        .defaultSize(width: 464, height: 590)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: ["fanpilot://show-monitor"])

        Window("FanPilot 校准", id: "calibration") {
            CalibrationView(model: delegate.model)
                .containerBackground(.ultraThinMaterial, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 620, height: 570)
        .windowResizability(.contentMinSize)
        .handlesExternalEvents(matching: ["fanpilot://show-calibration"])
    }

}

private struct MonitorWindowContent: View {
    @Environment(\.openWindow) private var openWindow
    let delegate: PilotDelegate

    var body: some View {
        MonitorView(model: delegate.model)
            .environment(delegate.keyboardFocus)
            .onAppear { delegate.openWindow = openWindow }
    }
}

@MainActor
final class PilotDelegate: NSObject, NSApplicationDelegate {
    let model = PilotModel()
    let keyboardFocus = KeyboardFocusVisibility()
    var openWindow: OpenWindowAction?
    private var menuBar: MenuBarController?
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        keyboardFocus.start()
        menuBar = MenuBarController(model: model, keyboardFocus: keyboardFocus) { [weak self] id in
            self?.showWindow(id)
        }
        model.startMonitoring()
    }

    private func showWindow(_ id: String) {
        if let openWindow {
            openWindow(id: id)
        } else {
            // A scene can be opened by URL before any window has supplied its OpenWindowAction.
            guard let url = URL(string: "fanpilot://show-\(id)") else { return }
            NSWorkspace.shared.open([url], withApplicationAt: Bundle.main.bundleURL, configuration: .init()) { _, error in
                if let error {
                    Logger(subsystem: "com.fanpilot.local", category: "window")
                        .error("Could not open a FanPilot window: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        keyboardFocus.stop()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        quitting = true
        Task {
            let canQuit = await model.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: canQuit)
            if !canQuit {
                quitting = false
                showWindow("monitor")
                sender.activate()
            }
        }
        return .terminateLater
    }
}
