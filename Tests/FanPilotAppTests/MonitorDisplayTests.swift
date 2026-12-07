import Foundation
import Testing
@testable import FanPilot
@testable import FanPilotCore

struct MonitorDisplayTests {
    @Test func sensorReadingDeterminesFanTierWithHysteresis() {
        #expect(FanSpeedTier.update(nil, with: fan(1000)) == .low)
        #expect(FanSpeedTier.update(.low, with: fan(1600)) == .low)
        #expect(FanSpeedTier.update(.low, with: fan(1718)) == .medium)
        #expect(FanSpeedTier.update(.medium, with: fan(1560)) == .medium)
        #expect(FanSpeedTier.update(.medium, with: fan(1490)) == .low)
        #expect(FanSpeedTier.update(.medium, with: fan(2770)) == .medium)
        #expect(FanSpeedTier.update(.medium, with: fan(3100)) == .high)
        #expect(FanSpeedTier.update(.high, with: fan(2700)) == .high)
        #expect(FanSpeedTier.update(.high, with: fan(2500)) == .medium)
        #expect(FanSpeedTier.update(.high, with: fan(0)) == nil)
        #expect(FanSpeedTier.update(.medium, with: nil) == nil)
        #expect(FanSpeedTier.update(nil, with: fan(3000, minimum: nil, maximum: nil)) == .high)
        #expect(FanSpeedTier.update(nil, with: fan(2000, minimum: 2000, maximum: 6500)) == .low)
    }

    @Test func temperaturesUseTheAgreedColorBands() {
        #expect(TemperatureBand(celsius: 64.9) == .normal)
        #expect(TemperatureBand(celsius: 65) == .warm)
        #expect(TemperatureBand(celsius: 73.2) == .warm)
        #expect(TemperatureBand(celsius: 80) == .elevated)
        #expect(TemperatureBand(celsius: 88) == .high)
    }

    @Test func plotKeepsPeaksRawHoverSamplesAndSeparateSegments() throws {
        let samples = [reading(at: 0, cpu: 60), reading(at: 4, cpu: 69), reading(at: 6, cpu: nil),
                       reading(at: 8, cpu: 95), reading(at: 14, cpu: 80), reading(at: 22, cpu: 71),
                       reading(at: 32, cpu: 70)]
        let plot = try #require(HistoryPlotData(history: samples, metric: .temperature, duration: 120))

        #expect(plot.primary.map(\.segment) == [1, 1, 2, 2, 2, 3])
        #expect(plot.primary.map(\.value).max() == 95)
        #expect(plot.yDomain.contains(95))
        #expect(plot.nearestSample(to: Date(timeIntervalSinceReferenceDate: 7.5))?.cpu == 95)
        #expect(plot.nearestSample(to: Date(timeIntervalSinceReferenceDate: 6))?.cpu == nil)
        #expect(plot.secondary.map(\.segment) == [4, 4, 4, 4, 4, 4, 5])
    }

    @Test func densePlotRetainsExtremaAndTheEndsOfEachSegment() throws {
        let samples = (0...899).map { index in
            let cpu: Double? = switch index {
            case 200: 110
            case 201: 45
            case 450: nil
            default: 62 + Double(index % 7)
            }
            return reading(at: Double(index * 2), cpu: cpu)
        }
        let plot = try #require(HistoryPlotData(history: samples, metric: .temperature, duration: 1800))

        #expect(plot.samples.count == samples.count)
        #expect(plot.primary.count < 170)
        #expect(plot.primary.contains { $0.date == samples[200].date && $0.value == 110 })
        #expect(plot.primary.contains { $0.date == samples[201].date && $0.value == 45 })
        #expect(plot.primary.contains { $0.date == samples[449].date && $0.segment == 1 })
        #expect(plot.primary.contains { $0.date == samples[451].date && $0.segment == 2 })
        #expect(plot.nearestSample(to: samples[205].date)?.cpu == samples[205].cpu)
    }

    @Test func plotBreaksAcrossSleepEvenWithinTheTimeThreshold() throws {
        let samples = [reading(at: 0, cpu: 60), reading(at: 4, cpu: 64), reading(at: 8, cpu: 62)]
        let plot = try #require(HistoryPlotData(history: samples, metric: .temperature, duration: 120,
                                               historyBreaks: [samples[1].date]))
        #expect(plot.primary.map(\.segment) == [1, 2, 2])
        #expect(plot.secondary.map(\.segment) == [3, 4, 4])
    }

    private func fan(_ rpm: Double, minimum: Double? = 1000, maximum: Double? = 4900) -> FanReading {
        FanReading(actual: rpm, target: 4200, minimum: minimum, maximum: maximum, mode: 0)
    }

    private func reading(at seconds: TimeInterval, cpu: Double?) -> Telemetry {
        Telemetry(date: Date(timeIntervalSinceReferenceDate: seconds),
                  cpuSensors: .init(hottest: cpu, available: cpu == nil ? 0 : 12, total: 12),
                  gpuSensors: .init(hottest: 48, available: 2, total: 2), fan: fan(1000),
                  identity: HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true),
                  thermalState: .nominal)
    }
}
