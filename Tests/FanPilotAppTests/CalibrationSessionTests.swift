import Foundation
import Testing
@testable import FanPilot
@testable import FanPilotCore

@MainActor
struct CalibrationSessionTests {
    @Test func completesThreeRoundsAndSelectsTheLowestQualifyingSpeed() {
        let session = CalibrationSession()
        let idle = reading(cpu: 52, speed: 1000)
        #expect(session.begin(idle, now: 0))
        finish(session, starting: 0, temperature: 88, speed: 1000, work: 100)
        #expect(session.mode == .balanced)

        cool(session, with: idle, from: 400, through: 426)
        #expect(!session.begin(idle, now: 428))
        #expect(session.begin(idle, now: 430))
        finish(session, starting: 430, temperature: 80, speed: 1940, work: 100)
        #expect(session.mode == .quieter)

        cool(session, with: idle, from: 820, through: 848)
        #expect(session.begin(idle, now: 850))
        finish(session, starting: 850, temperature: 83, speed: 1670, work: 98)
        #expect(session.stage == .summary)
        #expect(session.recommendation?.mode == .quieter)
    }

    @Test func completesFourRoundsAndReportsGPUPercentile() {
        let session = CalibrationSession()
        let idle = reading(cpu: 52, speed: 1000)
        session.selectScope(.complete)
        let trials: [(mode: CalibrationMode, temperature: Double, speed: Double)] = [
            (.system, 88, 1100), (.balanced, 86, 1800), (.quieter, 84, 1550), (.cooler, 81, 2000)
        ]
        for (index, trial) in trials.enumerated() {
            let start = Double(index) * 430
            #expect(session.mode == trial.mode)
            if index > 0 { cool(session, with: idle, from: start - 30, through: start - 2) }
            #expect(session.begin(idle, now: start))
            finish(session, starting: start, temperature: trial.temperature, speed: trial.speed, work: 100)
        }
        #expect(session.stage == .summary)
        #expect(session.roundIndex == 5)
        #expect(session.results.map(\.mode) == trials.map(\.mode))
        #expect(session.recommendation?.mode == .quieter)
        #expect(session.recommendation?.gpuP95 == 49)
        #expect(session.nearLimitModes == [.balanced, .quieter])

        session.prepareRetest(.quieter)
        #expect(session.recommendation?.mode == .quieter)
        session.cancelRetest()
        #expect(session.stage == .summary)
        session.prepareRetest(.quieter)
        cool(session, with: idle, from: 1700, through: 1728)
        #expect(session.begin(idle, now: 1730))
        finish(session, starting: 1730, temperature: 88, speed: 1550, work: 99)
        #expect(session.stage == .summary)
        #expect(session.results.map(\.mode) == trials.map(\.mode))
        #expect(session.recommendation?.mode == .cooler)
    }

    @Test func cooldownRestartsAfterMissingSamplesOrSleep() {
        let session = CalibrationSession()
        let idle = reading(cpu: 52, speed: 1000)
        #expect(session.begin(idle, now: 0))
        finish(session, starting: 0, temperature: 80, speed: 1100, work: 100)
        session.observeCooldown(idle, now: 400)
        #expect(!session.begin(idle, now: 431))
        #expect(session.cooldownRemaining == 30)
        cool(session, with: idle, from: 433, through: 459)
        session.resetCooldown()
        #expect(!session.begin(idle, now: 461))
        #expect(session.cooldownRemaining == 30)
        cool(session, with: idle, from: 463, through: 489)
        #expect(session.begin(idle, now: 491))
    }

    @Test func handlesCancellationAndIncompleteSamples() {
        let session = CalibrationSession()
        let idle = reading(cpu: 52, speed: 1000)
        #expect(session.begin(idle, now: 0))
        #expect(session.sample(idle, now: 360, controlPhase: .automatic))
        session.throughput = 100
        session.recordThroughput()
        #expect(session.stage == .ready)
        #expect(session.results.isEmpty)
        #expect(session.error != nil)
        #expect(session.begin(idle, now: 380))
        session.cancel("测试中止")
        #expect(session.stage == .cancelled)
        #expect(!session.sample(idle, now: 740, controlPhase: .automatic))
        #expect(session.recommendation == nil)
    }

    @Test func retryPreservesCompletedRoundsAndAcceptsModeThree() {
        let session = CalibrationSession()
        let idleMode3 = reading(cpu: 52, speed: 1000, mode: 3)
        #expect(session.begin(idleMode3, now: 0))
        finish(session, starting: 0, temperature: 88, speed: 1000, work: 100)
        #expect(session.results.count == 1)
        #expect(session.mode == .balanced)

        session.observeCooldown(idleMode3, now: 400)
        #expect(session.cooldownRemaining == 30)
        cool(session, with: idleMode3, from: 402, through: 420)
        #expect(session.cooldownRemaining == 10)
        cool(session, with: idleMode3, from: 422, through: 430)
        #expect(session.cooldownRemaining == 0)

        #expect(session.begin(idleMode3, now: 430))
        #expect(session.isWarmupPhase)
        _ = session.sample(reading(cpu: 80, speed: 1900, mode: 1), now: 620, controlPhase: .controlling)
        #expect(!session.isWarmupPhase)
        #expect(session.validSampleCount == 1)

        session.retryCurrentRound("重测测试")
        #expect(session.stage == .ready)
        #expect(session.results.count == 1)
        #expect(session.mode == .balanced)
        #expect(session.validSampleCount == 0)
    }

    @Test func abandoningCalibrationClearsVerifiedResultsAndTheCurrentRound() {
        let session = CalibrationSession()
        #expect(session.begin(reading(cpu: 52, speed: 1000), now: 0))
        finish(session, starting: 0, temperature: 80, speed: 1000, work: 100)
        #expect(session.results.count == 1)
        session.unitName = "项"

        session.cancel()

        #expect(session.stage == .cancelled)
        #expect(session.mode == .system)
        #expect(session.results.isEmpty)
        #expect(session.recommendation == nil)
        #expect(session.baselineStartTemperature == nil)
        #expect(session.validSampleCount == 0)
        #expect(session.unitName.isEmpty)
    }

    @Test(arguments: [UInt8?.none, 1, 2])
    func unknownOrManualFanModeInvalidatesBaseline(mode: UInt8?) {
        let session = CalibrationSession()
        #expect(session.begin(reading(cpu: 52, speed: 1000), now: 0))
        #expect(!session.sample(reading(cpu: 62, speed: 1000, mode: mode), now: 360,
                                controlPhase: .automatic))
        #expect(session.stage == .ready)
        #expect(session.validSampleCount == 0)
        #expect(session.error != nil)
        session.throughput = 100
        session.recordThroughput()
        #expect(session.results.isEmpty)
    }

    private func cool(
        _ session: CalibrationSession, with sample: Telemetry, from start: Double, through end: Double
    ) {
        for time in stride(from: start, through: end, by: 2) {
            session.observeCooldown(sample, now: time)
        }
    }

    private func finish(
        _ session: CalibrationSession, starting: Double, temperature: Double, speed: Double, work: Double
    ) {
        let sample = reading(cpu: temperature, speed: speed)
        let phase: ControlPhase = session.mode == .system ? .automatic : .armed
        for offset in stride(from: 2.0, to: 360.0, by: 2) {
            #expect(!session.sample(sample, now: starting + offset, controlPhase: phase))
        }
        #expect(session.sample(sample, now: starting + 360, controlPhase: phase))
        session.throughput = work
        session.recordThroughput()
    }

    @Test func incompleteSampleCannotBiasCalibrationButStillTriggersHeatProtection() {
        let session = CalibrationSession()
        #expect(session.begin(reading(cpu: 52, speed: 1000), now: 0))

        let partial = reading(cpu: 60, speed: 1000, cpuKeys: 11)
        #expect(!session.sample(partial, now: 180, controlPhase: .automatic))
        #expect(session.stage == .running)
        #expect(session.validSampleCount == 0)

        let hot = reading(cpu: 97, speed: 1000, cpuKeys: 11)
        #expect(!session.sample(hot, now: 182, controlPhase: .automatic))
        #expect(session.stage == .ready)
        #expect(session.error?.contains("达到温度") == true)
    }

    private func reading(cpu: Double, speed: Double, mode: UInt8? = 0, cpuKeys: Int = 12) -> Telemetry {
        Telemetry(date: .now, cpuSensors: .init(hottest: cpu, available: cpuKeys, total: 12),
                  gpuSensors: .init(hottest: 49, available: 2, total: 2),
                  fan: FanReading(actual: speed, target: speed, minimum: 1000, maximum: 4900, mode: mode),
                  identity: HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true),
                  thermalState: .nominal)
    }
}
