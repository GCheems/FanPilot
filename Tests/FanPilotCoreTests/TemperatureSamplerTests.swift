import Foundation
import Testing
@testable import FanPilotCore

struct TemperatureSamplerTests {
    @Test func retriesFailedKeysOnceAndReportsPartialCoverage() {
        let sampler = TemperatureSampler()
        var attempts: [String: Int] = [:]
        var reopens = 0
        let sample = sampler.sample(now: 0, read: { key in
            attempts[key, default: 0] += 1
            switch key {
            case "Tp01": return .success(attempts[key] == 1 ? 0 : 61)
            case "Tg0G": return .success(70)
            case "Tg0H": return .failure(.read(1))
            default: return .success(50)
            }
        }, reconnect: { reopens += 1 })

        #expect(attempts.filter { $0.value != 1 } == ["Tp01": 2, "Tg0H": 2])
        #expect(attempts.count == 14)
        #expect(reopens == 0)
        #expect(sample.cpu == TemperatureReading(hottest: 61, available: 12, total: 12))
        #expect(sample.gpu == TemperatureReading(hottest: 70, available: 1, total: 2))
        #expect(sample.gpu.isPartial)
        let reading = telemetry(cpu: sample.cpu, gpu: sample.gpu)
        #expect(reading.cpu == 61)
        #expect(reading.gpu == nil)
        #expect(reading.controlTemperature == nil)
        #expect(reading.adaptiveTemperature == 70)
    }

    @Test func reconnectsBeforeRetryingWhenTheWholeFirstPassFails() {
        let sampler = TemperatureSampler()
        var reopens = 0
        let sample = sampler.sample(now: 0, read: { _ in
            reopens == 0 ? .failure(.open(1)) : .success(55)
        }, reconnect: { reopens += 1 })

        #expect(reopens == 1)
        #expect(sample.cpu.complete == 55)
        #expect(sample.gpu.complete == 55)
    }

    @Test func multipleMissingKeysOrAnEmptyGroupAreInsufficientForAdaptiveControl() {
        let sampler = TemperatureSampler()
        let sample = sampler.sample(now: 0, read: { key in
            .success(["Tp01": .infinity, "Tg0H": 126][key] ?? 55)
        }, reconnect: {})
        let reading = telemetry(cpu: sample.cpu, gpu: sample.gpu)
        #expect(sample.cpu.available == 11)
        #expect(sample.gpu.available == 1)
        #expect(reading.adaptiveTemperature == nil)
        #expect(reading.highestObservedTemperature == 55)

        let emptyGPU = telemetry(cpu: .init(hottest: 60, available: 12, total: 12),
                                 gpu: .init(hottest: nil, available: 0, total: 2))
        #expect(emptyGPU.adaptiveTemperature == nil)
        #expect(emptyGPU.highestObservedTemperature == 60)
    }

    private func telemetry(cpu: TemperatureReading, gpu: TemperatureReading) -> Telemetry {
        Telemetry(date: .now, cpuSensors: cpu, gpuSensors: gpu, fan: nil,
                  identity: HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true),
                  thermalState: .nominal)
    }
}
