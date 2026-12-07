import FanPilotCore

enum FanSpeedTier: Int {
    case low, medium, high

    static let displayBounds = RPMBounds(minimum: 1000, maximum: 4900)!
    private static let mediumThreshold = 0.15
    private static let highThreshold = 0.45
    private static let hysteresis = 0.02

    var secondsPerTurn: Double {
        switch self {
        case .low: 4
        case .medium: 2.4
        case .high: 1.25
        }
    }

    static func update(_ previous: Self?, with fan: FanReading?) -> Self? {
        guard let fan, fan.actual.isFinite, fan.actual > 0 else { return nil }
        let bounds = fan.bounds ?? displayBounds
        let ratio = (bounds.clamp(fan.actual) - bounds.minimum) / (bounds.maximum - bounds.minimum)

        let high = switch previous {
        case .high: highThreshold - hysteresis
        case nil: highThreshold
        default: highThreshold + hysteresis
        }
        if ratio >= high { return .high }

        let medium = switch previous {
        case .low: mediumThreshold + hysteresis
        case nil: mediumThreshold
        default: mediumThreshold - hysteresis
        }
        return ratio >= medium ? .medium : .low
    }
}
