import Foundation
import OSLog

final class TemperatureSampler {
    private static let cpuKeys = ["Tp01", "Tp05", "Tp09", "Tp0D", "Tp0V", "Tp0Y", "Tp0b", "Tp0e",
                                  "Te05", "Te0S", "Te09", "Te0H"]
    private static let gpuKeys = ["Tg0G", "Tg0H"]
    private static let keys = cpuKeys + gpuKeys

    enum Failure: Error, CustomStringConvertible {
        case open(CInt), read(CInt), invalidTemperature(Double)

        var description: String {
            switch self {
            case .open(let status): "AppleSMC open 0x\(String(UInt32(bitPattern: status), radix: 16))"
            case .read(let status): "SMC read 0x\(String(UInt32(bitPattern: status), radix: 16))"
            case .invalidTemperature(let value): "invalid temperature \(value) °C"
            }
        }
    }

    private struct Outage {
        let start: TimeInterval
        var reported = false
    }

    private let logger = Logger(subsystem: "com.fanpilot.local", category: "temperature")
    private var outages: [String: Outage] = [:]
    private var lastWarnings: [String: TimeInterval] = [:]

    func sample(
        now: TimeInterval, read: (String) -> Result<Double, Failure>, reconnect: () -> Void
    ) -> (cpu: TemperatureReading, gpu: TemperatureReading) {
        func readValid(_ key: String) -> Result<Double, Failure> {
            read(key).flatMap { value in
                guard value.isFinite, value > 0, value <= 125 else {
                    return .failure(.invalidTemperature(value))
                }
                return .success(value)
            }
        }

        var results = Self.keys.map(readValid)
        if !results.contains(where: { (try? $0.get()) != nil }) { reconnect() }
        for (index, key) in Self.keys.enumerated() {
            if case .failure = results[index] { results[index] = readValid(key) }
            record(results[index], for: key, now: now)
        }
        return (summarize(results.prefix(Self.cpuKeys.count)), summarize(results.suffix(Self.gpuKeys.count)))
    }

    private func summarize(_ results: ArraySlice<Result<Double, Failure>>) -> TemperatureReading {
        let values = results.compactMap { try? $0.get() }
        return TemperatureReading(hottest: values.max(), available: values.count, total: results.count)
    }

    private func record(_ result: Result<Double, Failure>, for key: String, now: TimeInterval) {
        switch result {
        case .failure(let reason):
            var outage = outages[key] ?? Outage(start: now)
            if now - (lastWarnings[key] ?? -.infinity) >= 30 {
                let elapsed = Int(now - outage.start)
                logger.warning("Temperature key \(key, privacy: .public) unavailable for \(elapsed, privacy: .public)s after retry: \(reason.description, privacy: .public)")
                lastWarnings[key] = now
                outage.reported = true
            }
            outages[key] = outage
        case .success:
            if let outage = outages.removeValue(forKey: key), outage.reported {
                let elapsed = Int(now - outage.start)
                logger.notice("Temperature key \(key, privacy: .public) recovered after \(elapsed, privacy: .public)s.")
            }
        }
    }
}
