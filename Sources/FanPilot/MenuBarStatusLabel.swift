import FanPilotCore
import SwiftUI

struct MenuBarReading: Equatable {
    var temperature: Int?
    var rpm: Int?
    var fanMode: UInt8?
}

struct MenuBarStatusLabel: View {
    let model: PilotModel

    var body: some View {
        let reading = model.menuBarReading
        let temperature = reading.temperature.map { "\($0)°" } ?? "—°"
        let iconName: String = switch model.status.phase {
        case .recovery: "exclamationmark.triangle.fill"
        case .controlling: "fan.fill"
        default: "fan"
        }
        let title: String? = switch model.menuBarDisplay {
        case .iconOnly: nil
        case .temperature: temperature
        case .temperatureAndRPM: "\(temperature) \(reading.rpm.map(String.init) ?? "—")"
        }
        let cpuSummary = reading.temperature.map { "CPU \($0) 摄氏度" } ?? "CPU 温度不可用"
        let rpmSummary = reading.rpm.map { "，风扇 \($0) 转每分" } ?? ""
        let summary = "FanPilot，\(model.modeText)，\(cpuSummary)\(rpmSummary)"

        if let title {
            Label {
                Text(title).monospacedDigit()
            } icon: {
                Image(systemName: iconName)
            }
            .accessibilityLabel(summary)
        } else {
            Image(systemName: iconName)
                .accessibilityLabel(summary)
        }
    }
}
