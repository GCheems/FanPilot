import Foundation

public enum CalibrationMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case system, balanced, quieter, cooler

    public var id: Self { self }
    public var profile: Profile? { Profile(rawValue: rawValue) }
    public var name: String { profile?.name ?? "系统自动" }

    public static func followUp(baseline: TrialResult, balanced: TrialResult) -> Self {
        balanced.qualifies(relativeTo: baseline) ? .quieter : .cooler
    }
}

public struct TrialResult: Codable, Sendable, Identifiable {
    public var id: CalibrationMode { mode }
    public let mode: CalibrationMode
    public let p95: Double
    public let averageRPM: Double
    public let throughput: Double

    public init?(
        mode: CalibrationMode, temperatures: [Double], speeds: [Double],
        throughput: Double, minimumSamples: Int = 75
    ) {
        guard minimumSamples > 0, temperatures.count >= minimumSamples, temperatures.count == speeds.count,
              temperatures.allSatisfy({ (0...125).contains($0) }),
              speeds.allSatisfy({ (0...10_000).contains($0) }),
              throughput.isFinite, throughput > 0 else { return nil }
        self.mode = mode
        let sorted = temperatures.sorted()
        p95 = sorted[Int(ceil(Double(sorted.count) * 0.95)) - 1]
        averageRPM = speeds.reduce(0, +) / Double(speeds.count)
        self.throughput = throughput
    }

    public func qualifies(relativeTo baseline: Self) -> Bool {
        p95 <= 85 && throughput >= baseline.throughput * 0.97
    }

    public static func recommendation(from results: [Self]) -> Self? {
        guard let baseline = results.first(where: { $0.mode == .system }) else { return nil }
        return results.filter { $0.qualifies(relativeTo: baseline) }.min {
            if $0.averageRPM == $1.averageRPM { return $0.mode == .system && $1.mode != .system }
            return $0.averageRPM < $1.averageRPM
        }
    }
}
