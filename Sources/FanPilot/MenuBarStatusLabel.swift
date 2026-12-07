import AppKit

struct MenuBarReading: Equatable {
    var temperature: Int?
    var rpm: Int?
    var fanMode: UInt8?
    var temperatureBand: TemperatureBand?
    var temperatureIsPartial = false
}

struct MenuBarStatusLabel: Equatable {
    let iconName: String
    let temperature: String?
    let temperatureBand: TemperatureBand?
    let rpm: String?
    let summary: String

    @MainActor init(model: PilotModel) {
        let reading = model.menuBarReading
        let display = model.menuBarDisplay
        iconName = switch model.status.phase {
        case .recovery: "exclamationmark.triangle.fill"
        case .controlling: "fan.fill"
        default: "fan"
        }
        temperature = display == .iconOnly ? nil : reading.temperature.map {
            "\(reading.temperatureIsPartial ? "≈" : "")\($0)°"
        } ?? "—°"
        temperatureBand = display == .iconOnly ? nil : reading.temperatureBand
        rpm = display == .temperatureAndRPM ? reading.rpm.map(String.init) ?? "—" : nil
        let cpuSummary = reading.temperature.map {
            "CPU \($0) 摄氏度" + (reading.temperatureIsPartial ? "，部分传感器缺读" : "")
        } ?? "CPU 温度不可用"
        let rpmSummary = reading.rpm.map { "，风扇 \($0) 转每分" } ?? ""
        summary = "FanPilot，\(model.modeText)，\(cpuSummary)\(rpmSummary)"
    }

    @MainActor func attributedTitle(font: NSFont) -> NSAttributedString {
        guard let temperature else { return NSAttributedString(string: "") }
        let title = NSMutableAttributedString(string: temperature, attributes: [.font: font])
        if let temperatureBand, let color = PilotTheme.cpuTemperatureAccent(temperatureBand) {
            title.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: title.length))
        }
        if let rpm { title.append(NSAttributedString(string: " \(rpm)", attributes: [.font: font])) }
        return title
    }
}
