import AppKit
import FanPilotCore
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
            exit(sample.fan == nil ? EX_UNAVAILABLE : EX_OK)
        }
    }

    var body: some Scene {
        Window("FanPilot", id: "monitor") {
            MonitorView(model: delegate.model, isPopover: false)
                .containerBackground(.ultraThinMaterial, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(.presented)
        .defaultPosition(.center)
        .defaultSize(width: 464, height: 590)
        .windowResizability(.contentMinSize)

        MenuBarExtra {
            MonitorView(model: delegate.model, isPopover: true)
        } label: {
            MenuBarStatusLabel(model: delegate.model)
        }
        .menuBarExtraStyle(.window)

        Window("FanPilot 校准", id: "calibration") {
            CalibrationView(model: delegate.model)
                .containerBackground(.ultraThinMaterial, for: .window)
        }
        .windowStyle(.hiddenTitleBar)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(.suppressed)
        .defaultSize(width: 620, height: 570)
        .windowResizability(.contentMinSize)
    }

}

@MainActor
final class PilotDelegate: NSObject, NSApplicationDelegate {
    let model = PilotModel()
    private var quitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.startMonitoring()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if quitting { return .terminateLater }
        quitting = true
        Task {
            await model.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
