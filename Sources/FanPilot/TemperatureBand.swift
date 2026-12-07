enum TemperatureBand {
    case normal, warm, elevated, high

    init(celsius: Double) {
        switch celsius {
        case 88...: self = .high
        case 80...: self = .elevated
        case 65...: self = .warm
        default: self = .normal
        }
    }

    var label: String {
        switch self {
        case .normal: "常温"
        case .warm: "偏暖"
        case .elevated: "温热"
        case .high: "高温"
        }
    }

    var showsLabel: Bool { self == .elevated || self == .high }
}
