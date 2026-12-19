import CSMC
import Foundation
import Testing
@testable import FanPilotCore

struct ControlTests {
    private let bounds = RPMBounds(minimum: 1000, maximum: 4900)!

    @Test func littleEndianSensorFloatDecoding() {
        var value = 0.0
        #expect(FPSMCDecodeFloat([0x00, 0x00, 0x42, 0x42], 4, &value) == 0)
        #expect(value == 48.5)
        #expect(FPSMCDecodeFloat([0x00, 0x00, 0x80, 0x7f], 4, &value) != 0)
        #expect(FPSMCDecodeFloat([0x00, 0x00], 2, &value) != 0)
    }

    @Test func curveAnchorsAndProfiles() {
        #expect(Profile.balanced.rpm(at: 65) == nil)
        #expect(Profile.balanced.rpm(at: 80) == 2100)
        #expect(Profile.balanced.rpm(at: 82.5) == 2250)
        #expect(Profile.balanced.rpm(at: 97) == 4900)
        #expect(Profile.balanced.rpm(at: .nan) == nil)
        #expect(Profile.quieter.rpm(at: 80) == 1850)
        #expect(Profile.quieter.rpm(at: 83) == 2000)
        #expect(Profile.cooler.rpm(at: 67) == nil)
        #expect(Profile.cooler.rpm(at: 70) == 2400)
        #expect(Profile.cooler.rpm(at: 75) == 3600)
        #expect(Profile.cooler.rpm(at: 80) == 4900)
        #expect(Profile.cooler.curveBreakpoints == [67, 70, 75, 80])
        #expect(Profile.quieter.curveBreakpoints.contains(86.875))
        #expect(Profile.ordered == [.quieter, .balanced, .cooler])
        for profile in Profile.ordered {
            #expect(profile.rpm(at: profile.startTemperature) == nil)
            #expect(profile.rpm(at: profile.startTemperature + 0.5) != nil)
        }
    }

    @Test func coolingProfileUsesTheCurrentHotspotToTakeOverAndRaiseToFullSpeed() {
        var policy = ControlPolicy()
        #expect(evaluate(&policy, at: 0, raw: 60, profile: .cooler) == .hold)
        #expect(evaluate(&policy, at: 2, raw: 75, profile: .cooler) == .set(3600))
        #expect(evaluate(&policy, at: 4, raw: 80, owned: 4850, profile: .cooler) == .set(4900))
        #expect(evaluate(&policy, at: 6, raw: 62, owned: 4900, profile: .cooler) == .hold)
        #expect(evaluate(&policy, at: 8, raw: 80, pressure: .serious, owned: 4900, profile: .cooler) == .release)

        var automatic = ControlPolicy()
        #expect(evaluate(&automatic, at: 0, raw: 70, automaticRPM: 3800, profile: .cooler) == .hold)
    }

    @Test func fanAutomaticModeAndIdentitySummary() {
        let autoZero = FanReading(actual: 1000, target: 1000, minimum: 1000, maximum: 4900, mode: 0)
        let autoThree = FanReading(actual: 1000, target: 1000, minimum: 1000, maximum: 4900, mode: 3)
        let manual = FanReading(actual: 1800, target: 1800, minimum: 1000, maximum: 4900, mode: 1)
        let missing = FanReading(actual: 1000, target: 1000, minimum: 1000, maximum: 4900, mode: nil)
        #expect(autoZero.isAutomaticMode)
        #expect(autoThree.isAutomaticMode)
        #expect(!manual.isAutomaticMode)
        #expect(!missing.isAutomaticMode)

        let verified = HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", build: "26B131", verified: true)
        let otherModel = HardwareIdentity(model: "Mac15,6", systemVersion: "27.2.1", verified: false)
        let newerOS = HardwareIdentity(model: "Mac16,10", systemVersion: "27.3.0", build: "26C10", verified: false)
        #expect(verified.mismatchSummary == nil)
        #expect(otherModel.mismatchSummary?.contains("Mac15,6") == true)
        #expect(newerOS.mismatchSummary?.contains("27.3.0") == true)
    }

    @Test func controlSupportIsLimitedToKnownModelAndBuildPairs() {
        #expect(HardwareIdentity.supportsControl(model: "Mac16,10", systemVersion: "27.2.1", build: "26B131"))
        #expect(HardwareIdentity.supportsControl(model: "Mac16,10", systemVersion: "27.3.0", build: "26C62"))
        #expect(!HardwareIdentity.supportsControl(model: "Mac16,10", systemVersion: "27.3.0", build: "26C10"))
        #expect(!HardwareIdentity.supportsControl(model: "Mac16,10", systemVersion: "27.3.1", build: "26C62"))
        #expect(!HardwareIdentity.supportsControl(model: "Mac15,6", systemVersion: "27.3.0", build: "26C62"))
    }

    @Test func dwellAndHigherSystemRequest() {
        var control = ControlPolicy()
        #expect(evaluate(&control, at: 0, raw: 80) == .hold)
        #expect(evaluate(&control, at: 2, raw: 80) == .hold)
        #expect(evaluate(&control, at: 4, raw: 80) == .set(1600))

        var systemAlreadyFaster = ControlPolicy()
        for time in stride(from: 0.0, through: 20.0, by: 2) {
            #expect(evaluate(&systemAlreadyFaster, at: time, raw: 80, automaticRPM: 2400) == .hold)
        }
    }

    @Test func lowTemperatureReturnsToAutomaticAfterDwell() {
        var control = ControlPolicy()
        for time in stride(from: 0.0, to: 30, by: 2) {
            #expect(evaluate(&control, at: time, raw: 60, owned: 2400) == .hold)
        }
        #expect(evaluate(&control, at: 30, raw: 60, owned: 2400) == .release)
    }

    @Test func smallRiseRequiresTwoFreshSamplesButHighTemperatureBypassesThatWait() {
        var isolatedSpike = ControlPolicy()
        #expect(evaluate(&isolatedSpike, at: 0, raw: 80, owned: 2100) == .hold)
        #expect(evaluate(&isolatedSpike, at: 2, raw: 88, owned: 2100) == .hold)
        #expect(evaluate(&isolatedSpike, at: 4, raw: 80, owned: 2100) == .hold)
        #expect(evaluate(&isolatedSpike, at: 6, raw: 97, owned: 2100) == .set(4900))

        var sustainedRise = ControlPolicy()
        #expect(evaluate(&sustainedRise, at: 0, raw: 80, owned: 2100) == .hold)
        #expect(evaluate(&sustainedRise, at: 2, raw: 86, owned: 2100) == .hold)
        #expect(evaluate(&sustainedRise, at: 4, raw: 86, owned: 2100) == .set(2242))

        var high = ControlPolicy()
        #expect(evaluate(&high, at: 0, raw: 80, owned: 2100) == .hold)
        #expect(evaluate(&high, at: 2, raw: 90, owned: 2100) == .set(2233))
    }

    @Test func emergencyBypassesDwellAndPressureReleases() {
        var control = ControlPolicy()
        #expect(evaluate(&control, at: 0, raw: 50) == .hold)
        #expect(evaluate(&control, at: 2, raw: 97) == .set(4900))
        #expect(evaluate(&control, at: 4, raw: 99, pressure: .serious, owned: 4900) == .release)
        #expect(evaluate(&control, at: 6, raw: 99, pressure: .critical, owned: 4900) == .release)
    }

    @Test func staleReadingsRelease() {
        var control = ControlPolicy()
        #expect(evaluate(&control, at: 0, raw: 80, owned: 2000) == .hold)
        #expect(evaluate(&control, at: 2, raw: nil, owned: 2000) == .hold)
        #expect(evaluate(&control, at: 6, raw: nil, owned: 2000) == .release)
    }

    @Test func startingWithAValidSampleGivesTheFirstMissingTickAGracePeriod() {
        var control = ControlPolicy(completeSampleAt: 10)
        #expect(evaluate(&control, at: 12, raw: nil) == .hold)
        #expect(evaluate(&control, at: 15, raw: nil) == .hold)
        #expect(evaluate(&control, at: 16, raw: nil) == .release)
    }

    @Test func singleMissingKeyKeepsArmedControlUntilTheCompleteSampleExpires() {
        var control = ControlPolicy(completeSampleAt: 0)
        for time in stride(from: 2.0, through: 14.0, by: 2) {
            #expect(evaluate(&control, at: time, raw: 99, partial: true) == .hold)
        }
        #expect(evaluate(&control, at: 16, raw: 99, partial: true) == .release)
    }

    @Test func partialReadingsCanRaiseAnOwnedTargetAndRestartTheCoolingDwell() {
        var control = ControlPolicy(completeSampleAt: 0)
        #expect(evaluate(&control, at: 2, raw: 90, partial: true, owned: 2400) == .set(3000))
        #expect(evaluate(&control, at: 4, raw: 97, partial: true, owned: 3000) == .set(4900))

        for time in stride(from: 6.0, to: 36.0, by: 2) {
            #expect(evaluate(&control, at: time, raw: 60, owned: 2400) == .hold)
        }
        #expect(evaluate(&control, at: 36, raw: 60, partial: true, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 38, raw: 60, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 68, raw: 60, owned: 2400) == .release)
    }

    @Test func entireGroupLossStillExpiresAfterFiveSecondsDuringPartialControl() {
        var control = ControlPolicy(completeSampleAt: 0)
        #expect(evaluate(&control, at: 2, raw: 85, partial: true, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 4, raw: nil, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 8, raw: nil, owned: 2400) == .release)
    }

    @Test func aReturningGroupCanResumePartialControlBeforeTheFirstExpiredTick() {
        var control = ControlPolicy(completeSampleAt: 0)
        #expect(evaluate(&control, at: 2, raw: nil, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 4, raw: nil, owned: 2400) == .hold)
        #expect(evaluate(&control, at: 6, raw: 85, partial: true, owned: 2400) == .hold)
    }

    @Test func alternatingMissingAndPartialSamplesCannotExtendTheCompleteSampleDeadline() {
        var control = ControlPolicy(completeSampleAt: 0)
        for time in stride(from: 2.0, through: 14.0, by: 4) {
            #expect(evaluate(&control, at: time, raw: 60, partial: true, owned: 2000) == .hold)
            if time < 14 {
                #expect(evaluate(&control, at: time + 2, raw: nil, owned: 2000) == .hold)
            }
        }
        #expect(evaluate(&control, at: 16, raw: nil, owned: 2000) == .release)
    }

    @Test func recoveryRecognizesInterruptedWritesAndForeignTargets() {
        var ownership = FanOwnership(initialTarget: 1000)
        ownership.pendingTarget = 1800
        #expect(ownership.recovery(for: 1, target: 1000) == .restoreAutomatic)
        #expect(ownership.recovery(for: 1, target: 1800) == .restoreAutomatic)
        #expect(ownership.recovery(for: 3, target: nil) == .alreadyAutomatic)
        #expect(ownership.recovery(for: nil, target: nil) == .unreadable)
        #expect(ownership.recovery(for: 1, target: nil) == .unreadable)
        #expect(ownership.recovery(for: 1, target: 2300) == .conflictingTarget)
        ownership.lastTarget = 1800
        ownership.pendingTarget = 2200
        #expect(ownership.recovery(for: 1, target: 1800) == .restoreAutomatic)
        #expect(ownership.recovery(for: 1, target: 2200) == .restoreAutomatic)
        #expect(ownership.recovery(for: 1, target: 1000) == .conflictingTarget)
    }

    @Test func helperStatusDecodesResponsesThatPredateAutomaticConfirmation() throws {
        let legacy = #"{"phase":"automatic","message":"","verified":true}"#
        let status = try #require(HelperStatus.decode(legacy))
        #expect(status.phase == .automatic)
        #expect(status.automaticConfirmed == nil)
        #expect(status.snapshot == nil)

        let confirmed = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        #expect(HelperStatus.decode(confirmed.encoded()) == confirmed)
    }

    @Test func recommendationUsesTemperatureThroughputAndSpeed() throws {
        let baseline = try trial(.system, temperature: 88, rpm: 1100, work: 100)
        let balanced = try trial(.balanced, temperature: 81, rpm: 1900, work: 99)
        let quieterTooSlow = try trial(.quieter, temperature: 83, rpm: 1600, work: 96)
        let quiet = try trial(.quieter, temperature: 84, rpm: 1650, work: 97)
        #expect(CalibrationMode.followUp(baseline: baseline, balanced: balanced) == .quieter)
        #expect(TrialResult.recommendation(from: [baseline, balanced, quieterTooSlow])?.mode == .balanced)
        #expect(TrialResult.recommendation(from: [baseline, balanced, quiet])?.mode == .quieter)
        #expect(TrialResult.recommendation(from: [baseline, quieterTooSlow]) == nil)
        #expect(TrialResult.recommendation(from: [balanced]) == nil)
        #expect(TrialResult(mode: .cooler, temperatures: [82], speeds: [2300], throughput: 100) == nil)
    }

    private func evaluate(
        _ control: inout ControlPolicy, at time: Double, raw: Double?,
        partial: Bool = false, pressure: ProcessInfo.ThermalState = .nominal,
        owned: Double? = nil, automaticRPM: Double = 1000, profile: Profile = .balanced
    ) -> FanAction {
        control.evaluate(raw: raw, isPartial: partial, pressure: pressure, now: time, profile: profile,
                         bounds: bounds, systemRPM: automaticRPM, commanded: owned)
    }

    private func trial(_ mode: CalibrationMode, temperature: Double, rpm: Double, work: Double) throws -> TrialResult {
        try #require(TrialResult(
            mode: mode, temperatures: Array(repeating: temperature, count: 90),
            speeds: Array(repeating: rpm, count: 90), throughput: work
        ))
    }
}
