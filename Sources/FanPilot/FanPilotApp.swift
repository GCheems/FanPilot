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
            menuBarLabel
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

    @ViewBuilder
    private var menuBarLabel: some View {
        let model = delegate.model
        let temperature = model.sample?.cpu
        let rpm = model.sample?.fan?.actual
        let iconName: String = switch model.status.phase {
        case .recovery: "exclamationmark.triangle.fill"
        case .controlling: "fan.fill"
        default: "fan"
        }

        let titleText: String? = switch model.menuBarDisplay {
        case .iconOnly:
            nil
        case .temperature:
            temperature.map { "\(Int($0.rounded()))°" } ?? "—°"
        case .temperatureAndRPM:
            "\(temperature.map { "\(Int($0.rounded()))°" } ?? "—°") \(rpm.map { "\(Int($0.rounded()))" } ?? "—")"
        }

        let accessibilitySummary: String = {
            let tempPart = temperature.map { "CPU \(Int($0.rounded())) 摄氏度" } ?? "CPU 温度不可用"
            let rpmPart = rpm.map { "，风扇 \(Int($0.rounded())) 转每分" } ?? ""
            return "FanPilot，\(model.modeText)，\(tempPart)\(rpmPart)"
        }()

        if let titleText {
            Label {
                Text(titleText).monospacedDigit()
            } icon: {
                Image(systemName: iconName)
            }
            .accessibilityLabel(accessibilitySummary)
        } else {
            Image(systemName: iconName)
                .accessibilityLabel(accessibilitySummary)
        }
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
