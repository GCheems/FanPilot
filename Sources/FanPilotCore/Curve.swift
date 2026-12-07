import Foundation

public enum Profile: String, CaseIterable, Codable, Sendable, Identifiable {
    case balanced, quieter, cooler

    public var id: Self { self }

    public static let ordered: [Profile] = [.quieter, .balanced, .cooler]

    public var name: String {
        switch self {
        case .balanced: "均衡"
        case .quieter: "偏静音"
        case .cooler: "偏降温"
        }
    }

    public var summary: String {
        switch self {
        case .quieter: "68 °C 起转 · 优先低噪"
        case .balanced: "65 °C 起转 · 80 °C 约 2,000 RPM"
        case .cooler: "62 °C 起转 · 优先压温"
        }
    }

    public var startTemperature: Double {
        switch self {
        case .quieter: 68
        case .balanced: 65
        case .cooler: 62
        }
    }

    public func rpm(at temperature: Double) -> Double? {
        guard temperature.isFinite else { return nil }
        let taper = min(1, max(0, (90 - temperature) / 5))
        let offset: Double = switch self {
        case .balanced: 0
        case .quieter: -3
        case .cooler: 3
        }
        let adjusted = temperature + offset * taper
        guard adjusted > 65 else { return nil }
        let points: [(temperature: Double, rpm: Double)] = [
            (65, 1000), (70, 1500), (75, 1750), (80, 2000), (85, 2400),
            (90, 3100), (94, 3900), (97, 4900)
        ]
        for (lower, upper) in zip(points, points.dropFirst()) where adjusted <= upper.temperature {
            let fraction = (adjusted - lower.temperature) / (upper.temperature - lower.temperature)
            return lower.rpm + fraction * (upper.rpm - lower.rpm)
        }
        return 4900
    }
}

public enum FanAction: Equatable, Sendable {
    case hold, release, set(Double)
}

public struct ControlPolicy: Sendable {
    private var smoothed: Double?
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
        guard pressure == .nominal || pressure == .fair else { return .release }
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

        let elapsed = lastTick.map { min(3, max(0, now - $0)) } ?? 2
        lastTick = now
        if !isPartial {
            let previous = smoothed ?? raw
            smoothed = previous + (raw - previous) * (1 - exp(-elapsed / 8))
        } else if commanded == nil {
            return .hold
        }
        if raw >= 97 {
            fallingSince = nil
            return commanded == bounds.maximum ? .hold : .set(bounds.maximum)
        }

        let requested = profile.rpm(at: isPartial ? raw : (smoothed ?? raw)).map(bounds.clamp)
        if let commanded {
            return adjust(commanded: commanded, requested: requested, now: now, elapsed: elapsed,
                          allowsDecrease: !isPartial)
        }
        guard let requested, requested >= max(1400, systemRPM + 100) else {
            risingSince = nil
            return .hold
        }
        let since = risingSince ?? now
        risingSince = since
        guard now - since >= 4 else { return .hold }
        return .set(min(requested, max(1400, systemRPM + 300 * elapsed)).rounded())
    }

    private mutating func adjust(
        commanded: Double, requested: Double?, now: TimeInterval, elapsed: TimeInterval, allowsDecrease: Bool
    ) -> FanAction {
        if let requested, requested >= commanded + 100 {
            fallingSince = nil
            return .set(min(requested, commanded + elapsed * 300).rounded())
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
