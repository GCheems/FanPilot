import Foundation

public enum Profile: String, CaseIterable, Codable, Sendable, Identifiable {
    case balanced, quieter, cooler

    public var id: Self { self }

    public static let ordered: [Profile] = [.quieter, .balanced, .cooler]

    public var name: String {
        switch self {
        case .balanced: "均衡"
        case .quieter: "静音"
        case .cooler: "狂暴"
        }
    }

    public var summary: String {
        switch self {
        case .quieter: "优先低噪"
        case .balanced: "日常使用"
        case .cooler: "极限压温"
        }
    }

    private var temperatureOffset: Double {
        switch self {
        case .balanced, .cooler: 0
        case .quieter: -3
        }
    }

    public var startTemperature: Double { points[0].temperature - temperatureOffset }

    private static let quietReferencePoints: [(temperature: Double, rpm: Double)] = [
        (65, 1000), (70, 1500), (75, 1750), (80, 2000), (85, 2400),
        (90, 3100), (94, 3900), (97, 4900)
    ]
    private static let balancedPoints = quietReferencePoints.map { point in
        (temperature: point.temperature, rpm: point.temperature == 80 ? 2100 : point.rpm)
    }
    private static let coolerPoints: [(temperature: Double, rpm: Double)] = [
        (67, 1000), (70, 2400), (75, 3600), (80, 4900)
    ]

    private var points: [(temperature: Double, rpm: Double)] {
        switch self {
        case .balanced: Self.balancedPoints
        case .quieter: Self.quietReferencePoints
        case .cooler: Self.coolerPoints
        }
    }

    public var curveBreakpoints: [Double] {
        guard self == .quieter else { return points.map(\.temperature) }
        let offset = temperatureOffset
        let taperStart = 85 + offset
        let temperatures = points.map { point in
            let adjusted = point.temperature
            if adjusted <= taperStart { return adjusted - offset }
            if adjusted < 90 { return 85 + (adjusted - taperStart) / (1 - offset / 5) }
            return adjusted
        }
        return Set(temperatures + [85]).sorted()
    }

    public func rpm(at temperature: Double) -> Double? {
        guard temperature.isFinite else { return nil }
        let taper = min(1, max(0, (90 - temperature) / 5))
        let adjusted = temperature + temperatureOffset * taper
        let points = self.points
        guard adjusted > points[0].temperature else { return nil }
        for (lower, upper) in zip(points, points.dropFirst()) where adjusted <= upper.temperature {
            let fraction = (adjusted - lower.temperature) / (upper.temperature - lower.temperature)
            return lower.rpm + fraction * (upper.rpm - lower.rpm)
        }
        return points.last?.rpm
    }
}

public enum FanAction: Equatable, Sendable {
    case hold, release, set(Double)
}

public struct ControlPolicy: Sendable {
    public static let emergencyTemperature = 97.0
    public private(set) var controlTemperature: Double?
    private var smoothed: Double?
    private var previousCompleteRaw: Double?
    private var lastTick: TimeInterval?
    private var lastCompleteAt: TimeInterval?
    private var lastUsableAt: TimeInterval?
    private var risingSince: TimeInterval?
    private var fallingSince: TimeInterval?

    public init(completeSampleAt: TimeInterval? = nil) {
        lastCompleteAt = completeSampleAt
        lastUsableAt = completeSampleAt
    }

    public mutating func evaluate(
        raw: Double?, isPartial: Bool = false, pressure: ProcessInfo.ThermalState, now: TimeInterval,
        profile: Profile, bounds: RPMBounds, systemRPM: Double, commanded: Double?
    ) -> FanAction {
        controlTemperature = nil
        guard pressure == .nominal || pressure == .fair else { return .release }
        let previousRaw = previousCompleteRaw
        previousCompleteRaw = nil
        let valid = raw.flatMap { $0.isFinite && $0 > 0 && $0 <= 125 ? $0 : nil }
        if valid == nil || isPartial {
            risingSince = nil
            fallingSince = nil
            // A single missing key is tolerated briefly while both chips still have fresh readings.
            guard let lastCompleteAt, now - lastCompleteAt <= 15 else { return .release }
        }
        guard let raw = valid else {
            guard let lastUsableAt, now - lastUsableAt <= 5 else { return .release }
            return .hold
        }
        if !isPartial { lastCompleteAt = now }
        lastUsableAt = now

        let interval = lastTick.map { now - $0 } ?? 2
        let elapsed = min(3, max(0, interval))
        lastTick = now
        if !isPartial {
            previousCompleteRaw = raw
            let previous = smoothed ?? raw
            smoothed = previous + (raw - previous) * (1 - exp(-elapsed / 8))
        } else if commanded == nil {
            return .hold
        }
        if raw >= Self.emergencyTemperature {
            controlTemperature = raw
            fallingSince = nil
            if commanded == nil && systemRPM >= bounds.maximum { return .hold }
            return commanded == bounds.maximum ? .hold : .set(bounds.maximum)
        }

        let filtered = smoothed ?? raw
        let temperature = if isPartial { raw } else if profile == .cooler { max(raw, filtered) } else { filtered }
        controlTemperature = temperature
        let requested = profile.rpm(at: temperature).map(bounds.clamp)
        if let commanded {
            if profile == .cooler, requested == bounds.maximum, commanded < bounds.maximum {
                fallingSince = nil
                return .set(bounds.maximum)
            }
            if profile != .cooler, !isPartial, raw < 90, let requested, (100...200).contains(requested - commanded) {
                fallingSince = nil
                // A small rise can outlast a single spike in the EMA. Require two fresh raw
                // samples to support the higher target before writing it.
                let threshold = commanded + 100
                guard interval > 0, interval <= 4,
                      let previousRaw, (profile.rpm(at: previousRaw) ?? 0) >= threshold,
                      (profile.rpm(at: raw) ?? 0) >= threshold else { return .hold }
            }
            return adjust(commanded: commanded, requested: requested, now: now, elapsed: elapsed,
                          allowsDecrease: !isPartial, limitsIncrease: profile != .cooler)
        }
        guard let requested, requested >= max(1400, systemRPM + 100) else {
            risingSince = nil
            return .hold
        }
        if profile == .cooler { return .set(requested.rounded()) }
        let since = risingSince ?? now
        risingSince = since
        guard now - since >= 4 else { return .hold }
        return .set(min(requested, max(1400, systemRPM + 300 * elapsed)).rounded())
    }

    private mutating func adjust(
        commanded: Double, requested: Double?, now: TimeInterval, elapsed: TimeInterval,
        allowsDecrease: Bool, limitsIncrease: Bool
    ) -> FanAction {
        if let requested, requested >= commanded + 100 {
            fallingSince = nil
            let target = limitsIncrease ? min(requested, commanded + elapsed * 300) : requested
            return .set(target.rounded())
        }
        guard allowsDecrease else { return .hold }
        if let requested, requested > commanded - 100, requested >= 1400 {
            fallingSince = nil
            return .hold
        }
        let since = fallingSince ?? now
        fallingSince = since
        guard now - since >= 30 else { return .hold }
        guard let requested, requested >= 1400 else { return .release }
        return .set(max(requested, commanded - elapsed * 125).rounded())
    }
}
