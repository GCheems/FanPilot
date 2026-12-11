import Foundation
import os
import Testing
@testable import FanPilotCore
@testable import FanPilotHelper

struct FanServiceTests {
    @Test func interruptedControlRestoresAutomaticWithNoActualRPM() throws {
        let hardware = HardwareStub(mode: 1, target: 1800)
        let journal = JournalStub(ownership: ownership())
        let service = FanService(hardware: hardware, journal: journal, consoleUser: { 501 })

        #expect(hardware.telemetry().fan == nil)
        service.start(powerReady: true, automaticallyTick: false)

        #expect(hardware.fanMode() == 0)
        #expect(try journal.load() == nil)
        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)
        #expect(reply.phase == .automatic)
        #expect(reply.automaticConfirmed == true)
    }

    @Test func conflictingTargetKeepsRecoveryJournalAndManualMode() throws {
        let hardware = HardwareStub(mode: 1, target: 2200)
        let journal = JournalStub(ownership: ownership())
        let service = FanService(hardware: hardware, journal: journal, consoleUser: { 501 })
        service.start(powerReady: true, automaticallyTick: false)

        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)

        #expect(reply.phase == .recovery)
        #expect(reply.automaticConfirmed != true)
        #expect(hardware.fanMode() == 1)
        #expect(try journal.load()?.lastTarget == 1800)
    }

    @Test(arguments: [UInt8?.none, 1, 2, 3])
    func stopWithoutLocalOwnershipRequiresCurrentAutomaticMode(mode: UInt8?) {
        let hardware = HardwareStub(mode: mode, target: nil)
        let service = FanService(hardware: hardware, journal: JournalStub(), consoleUser: { 501 })
        service.start(powerReady: true, automaticallyTick: false)

        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)

        #expect(reply.phase == (mode == 3 ? .automatic : .recovery))
        #expect((reply.automaticConfirmed == true) == (mode == 3))
        #expect(hardware.fanMode() == mode)
    }

    @Test(arguments: [70.0, 80.0, 90.0, 97.0])
    func probeRunsAboveSeventyAndRespectsTheTemperatureCurve(temperature: Double) throws {
        let fixture = ServiceFixture()
        fixture.hardware.setTemperatures(cpu: temperature, gpuKeys: 2)
        let probing = fixture.request(.probe)
        #expect(probing.phase == .probing)
        #expect(probing.requestedRPM == max(1800, Profile.balanced.rpm(at: temperature) ?? 1800))
        let finished = fixture.tick(at: 1)
        #expect(finished.phase == .automatic)
        #expect(finished.verified)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
    }

    @Test func probeRaisesItsTargetWhenTemperatureRises() throws {
        let fixture = ServiceFixture()
        fixture.hardware.setTemperatures(cpu: 80, gpuKeys: 2)
        #expect(fixture.request(.probe).requestedRPM == 2100)
        fixture.hardware.setActual(1200)
        fixture.hardware.setTemperatures(cpu: 97, gpuKeys: 2)
        let raised = fixture.tick(at: 1)
        #expect(raised.phase == .probing)
        #expect(raised.requestedRPM == 4900)
        fixture.hardware.setActual(4900)
        #expect(fixture.tick(at: 3).verified)
        #expect(fixture.hardware.fanMode() == 0)
    }

    @Test func temperatureLossWhileControllingHoldsTheTargetBeforeReturningToAutomatic() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 97, gpuKeys: 2)
        let controlling = fixture.tick(at: 3)
        #expect(controlling.phase == .controlling)
        #expect(controlling.requestedRPM == 4900)

        fixture.hardware.setTemperatures(cpu: 52, gpuKeys: 1)
        let partial = fixture.tick(at: 5)
        #expect(partial.phase == .controlling)
        #expect(partial.requestedRPM == 4900)
        #expect(partial.message.contains("暂缓降速"))
        #expect(fixture.hardware.fanMode() == 1)

        fixture.hardware.setTemperatures(cpu: 52, gpuKeys: 0)
        let holding = fixture.tick(at: 7)
        #expect(holding.phase == .controlling)
        #expect(holding.requestedRPM == 4900)
        #expect(holding.message.contains("GPU 温度读数不足"))
        let stopped = fixture.tick(at: 11)
        #expect(stopped.phase == .blocked)
        #expect(stopped.message == "GPU 温度读数持续不完整，已结束控制")
        #expect(stopped.automaticConfirmed == true)
        #expect(stopped.adaptiveConditionsPending == true)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
        #expect(fixture.request(.stop).automaticConfirmed == true)
        let status = fixture.request(.status)
        #expect(status.phase == .automatic)
        #expect(status.adaptiveConditionsPending != true)
    }

    @Test func defersAdaptiveWhenARequiredTemperatureReadingTemporarilyFails() throws {
        let fixture = ServiceFixture()
        try #require(fixture.request(.probe).phase == .probing)
        try #require(fixture.tick(at: 1).verified)
        fixture.hardware.setTemperatures(cpu: 52, gpuKeys: 1)
        let deferred = fixture.request(.start)
        #expect(deferred.phase == .blocked)
        #expect(deferred.adaptiveConditionsPending == true)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)

        fixture.hardware.setTemperatures(cpu: 52, gpuKeys: 2)
        #expect(fixture.request(.start).phase == .armed)
    }

    @Test func emergencyLeavesAnAlreadyMaxedAutomaticFanWithMacOS() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setActual(4900)
        fixture.hardware.setTemperatures(cpu: 97, gpuKeys: 2)

        let result = fixture.tick(at: 3)
        #expect(result.phase == .armed)
        #expect(result.snapshot?.controlTemperature == 97)
        #expect(result.requestedRPM == nil)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
    }

    @Test func knownEmergencyWithInsufficientSensorCoverageReleasesOnTheSameTick() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 80, gpuKeys: 2)
        _ = fixture.tick(at: 3)
        _ = fixture.tick(at: 5)
        try #require(fixture.tick(at: 7).requestedRPM == 1600)
        fixture.hardware.setActual(1600)
        fixture.hardware.setTemperatures(cpu: 98, gpuKeys: 0)

        let released = fixture.tick(at: 9)
        #expect(released.phase == .blocked)
        #expect(released.message.contains("读数不足"))
        #expect(released.requestedRPM == nil)
        #expect(released.snapshot == nil)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
    }

    @Test func coolingProfileCommandsFullSpeedAndReturnsOwnershipOnStop() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 80, gpuKeys: 2)
        #expect(fixture.request(.start, profile: .cooler).phase == .armed)

        let cooling = fixture.tick(at: 3)
        #expect(cooling.phase == .controlling)
        #expect(cooling.requestedRPM == 4900)
        #expect(fixture.hardware.fanMode() == 1)
        #expect(try fixture.journal.load()?.lastTarget == 4900)
        #expect(fixture.request(.stop).automaticConfirmed == true)
        #expect(fixture.hardware.fanMode() == 0)
    }

    @Test func statusSharesTheLastControlSampleWithoutResampling() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 80, gpuKeys: 2)
        let first = fixture.tick(at: 3)
        #expect(first.snapshot?.sampledAt == 3)
        #expect(first.snapshot?.telemetry.cpu == 80)
        #expect(first.snapshot?.controlTemperature == 80)

        fixture.hardware.setTemperatures(cpu: 84, gpuKeys: 2)
        #expect(fixture.request(.status).snapshot == first.snapshot)
        let second = fixture.tick(at: 5)
        #expect(second.snapshot?.sampledAt == 5)
        #expect(second.snapshot?.telemetry.cpu == 84)
        #expect((80..<84).contains(second.snapshot?.controlTemperature ?? 0))
        #expect(HelperStatus.decode(second.encoded()) == second)
    }

    @Test(arguments: [false, true])
    func recoveryRetriesJournalPreparationAndLoading(failsPreparing: Bool) throws {
        let hardware = HardwareStub(mode: 1, target: 1800)
        let journal = JournalStub(ownership: ownership(), failPrepare: failsPreparing, failLoad: !failsPreparing)
        let fixture = ServiceFixture(hardware: hardware, journal: journal)
        #expect(fixture.request(.status).phase == .recovery)
        fixture.service.powerChanged(waking: false)
        fixture.service.powerChanged(waking: true)
        #expect(fixture.request(.status).phase == .recovery)

        let reply = fixture.request(.stop)
        #expect(reply.phase == .automatic)
        #expect(reply.automaticConfirmed == true)
        #expect(hardware.fanMode() == 0)
        #expect(try journal.load() == nil)
    }

    @Test(arguments: [UInt8?.none, 0, 1, 3])
    func onlyQuarantinesACorruptRecordWhenAutomaticModeIsConfirmed(mode: UInt8?) throws {
        let hardware = HardwareStub(mode: mode, target: 1800)
        let journal = JournalStub(corrupt: true)
        let fixture = ServiceFixture(hardware: hardware, journal: journal)
        #expect(fixture.request(.status).phase == .recovery)

        let reply = fixture.request(.stop)
        let automatic = FanReading.isAutomaticMode(mode)
        #expect(reply.phase == (automatic ? .automatic : .recovery))
        #expect((reply.automaticConfirmed == true) == automatic)
        #expect(journal.quarantined == automatic)
        #expect(hardware.fanMode() == mode)
    }

    @Test func raisingTargetsRequiresFreshMotionAndTimesOutAfterTheLastRaise() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 94, gpuKeys: 2)
        _ = fixture.tick(at: 3)
        _ = fixture.tick(at: 5)
        fixture.hardware.setActual(1000)
        #expect(fixture.tick(at: 7).requestedRPM == 1600)
        fixture.hardware.setActual(1100)
        #expect(fixture.tick(at: 9).requestedRPM == 2200)
        #expect(fixture.tick(at: 11).requestedRPM == 2200)
        #expect(fixture.tick(at: 15).requestedRPM == 2200)
        #expect(fixture.tick(at: 17).phase == .controlling)
        let stopped = fixture.tick(at: 19)
        #expect(stopped.phase == .blocked)
        #expect(stopped.message.contains("实测转速未跟随目标"))
        #expect(fixture.hardware.fanMode() == 0)
    }

    @Test func healthyFanCanFinishAContinuousRampBeyondTheFirstDeadline() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 94, gpuKeys: 2)
        _ = fixture.tick(at: 3)
        _ = fixture.tick(at: 5)

        let samples: [(time: TimeInterval, actual: Double, target: Double)] = [
            (7, 1000, 1600), (9, 1200, 2200), (11, 1650, 2800), (13, 2200, 3400),
            (15, 2750, 3900), (17, 3400, 3900), (19, 3800, 3900), (25, 3900, 3900)
        ]
        for (time, actual, target) in samples {
            fixture.hardware.setActual(actual)
            let reply = fixture.tick(at: time)
            #expect(reply.phase == .controlling)
            #expect(reply.requestedRPM == target)
        }
    }

    @Test func emergencyTemperatureCanRequestMaximumWhileVerifyingAndStillTimesOutIfStalled() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 94, gpuKeys: 2)
        _ = fixture.tick(at: 3)
        _ = fixture.tick(at: 5)
        fixture.hardware.setActual(1000)
        #expect(fixture.tick(at: 7).requestedRPM == 1600)
        fixture.hardware.setTemperatures(cpu: 97, gpuKeys: 2)
        #expect(fixture.tick(at: 9).requestedRPM == 4900)
        #expect(fixture.tick(at: 15).phase == .controlling)
        #expect(fixture.tick(at: 23).phase == .controlling)
        let stopped = fixture.tick(at: 25)
        #expect(stopped.phase == .blocked)
        #expect(stopped.message.contains("实测转速未跟随目标"))
        #expect(fixture.hardware.fanMode() == 0)
    }

    @Test func failedTargetWriteRestoresAutomaticUsingThePendingRecord() throws {
        let fixture = ServiceFixture()
        fixture.hardware.rejectNextTargetWrite()
        let result = fixture.request(.probe)
        #expect(result.phase == .blocked)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
    }

    enum SessionEnd: CaseIterable { case sleep, disconnect, heartbeat, consoleChange }

    @Test(arguments: SessionEnd.allCases)
    func losingASessionReturnsControlToTheSystem(reason: SessionEnd) throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        fixture.hardware.setTemperatures(cpu: 97, gpuKeys: 2)
        #expect(fixture.tick(at: 3).phase == .controlling)

        switch reason {
        case .sleep:
            fixture.service.powerChanged(waking: false)
            fixture.service.powerChanged(waking: true)
        case .disconnect:
            fixture.service.disconnect(fixture.client)
        case .heartbeat:
            _ = fixture.tick(at: 10, heartbeat: false)
        case .consoleChange:
            fixture.console.withLock { $0 = 502 }
            fixture.service.tick()
        }
        let uid: uid_t = reason == .consoleChange ? 502 : 501
        #expect(fixture.request(.status, uid: uid).automaticConfirmed == true)
        #expect(fixture.hardware.fanMode() == 0)
        #expect(try fixture.journal.load() == nil)
    }

    @Test func nonConsoleUserAndSecondClientCannotInterruptAnOwner() throws {
        let fixture = ServiceFixture()
        try fixture.arm()
        #expect(fixture.request(.stop, uid: 502).phase == .blocked)
        let other = fixture.service.handle("stop", profile: "balanced", client: UUID(), uid: 501)
        #expect(other.phase == .blocked)
        #expect(fixture.request(.status).phase == .armed)
    }

    private func ownership() -> FanOwnership {
        var record = FanOwnership(initialTarget: 1000)
        record.lastTarget = 1800
        return record
    }
}

private struct ServiceFixture {
    let time = OSAllocatedUnfairLock(initialState: TimeInterval.zero)
    let console = OSAllocatedUnfairLock(initialState: uid_t(501))
    let client = UUID()
    let service: FanService
    let hardware: HardwareStub
    let journal: JournalStub

    init(hardware: HardwareStub = HardwareStub(mode: 0, target: 1000, readsFan: true), journal: JournalStub = JournalStub()) {
        self.hardware = hardware
        self.journal = journal
        service = FanService(hardware: hardware, journal: journal, consoleUser: { [console] in console.withLock { $0 } },
                             uptime: { [time] in time.withLock { $0 } })
        service.start(powerReady: true, automaticallyTick: false)
    }

    func request(_ command: HelperCommand, uid: uid_t = 501, profile: Profile = .balanced) -> HelperStatus {
        service.handle(command.rawValue, profile: profile.rawValue, client: client, uid: uid)
    }

    func tick(at value: TimeInterval, heartbeat: Bool = true) -> HelperStatus {
        time.withLock { $0 = value }
        if heartbeat { _ = request(.status) }
        service.tick()
        return request(.status)
    }

    func arm() throws {
        try #require(request(.probe).phase == .probing)
        try #require(tick(at: 1).verified)
        try #require(request(.start).phase == .armed)
    }
}

private final class HardwareStub: FanHardware, Sendable {
    private struct State: Sendable {
        var mode: UInt8?
        var target: Double?
        var cpu: Double = 52
        var gpuKeys = 2
        var actual: Double?
        var failNextWrite = false
    }

    let identity = HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true)
    private let state: OSAllocatedUnfairLock<State>
    private let readsFan: Bool

    init(mode: UInt8?, target: Double?, readsFan: Bool = false) {
        state = OSAllocatedUnfairLock(initialState: State(mode: mode, target: target))
        self.readsFan = readsFan
    }

    func reopen() {}
    func telemetry() -> Telemetry {
        state.withLock { values in
            let fan = readsFan ? FanReading(actual: values.actual ?? values.target ?? 1000, target: values.target,
                                            minimum: 1000, maximum: 4900, mode: values.mode) : nil
            return Telemetry(date: .now, cpuSensors: .init(hottest: values.cpu, available: 12, total: 12),
                             gpuSensors: .init(hottest: values.gpuKeys > 0 ? 48 : nil, available: values.gpuKeys, total: 2),
                             fan: fan, identity: identity, thermalState: .nominal)
        }
    }
    func setActual(_ rpm: Double) { state.withLock { $0.actual = rpm } }
    func rejectNextTargetWrite() { state.withLock { $0.failNextWrite = true } }
    func setTemperatures(cpu: Double, gpuKeys: Int) {
        state.withLock {
            $0.cpu = cpu
            $0.gpuKeys = gpuKeys
        }
    }
    func fanMode() -> UInt8? { state.withLock { $0.mode } }
    func fanTarget() -> Double? { state.withLock { $0.target } }
    func verifyControlHardware(_ reading: FanReading) -> Bool { readsFan }
    func setMode(_ mode: UInt8) {
        state.withLock {
            $0.mode = mode
            if mode == 0 { $0.target = 1000 }
        }
    }
    func setTarget(_ rpm: Double) throws {
        try state.withLock {
            if $0.failNextWrite {
                $0.failNextWrite = false
                throw CocoaError(.fileWriteUnknown)
            }
            $0.target = rpm
        }
    }
}

private final class JournalStub: FanRecoveryJournal {
    private struct State {
        var ownership: FanOwnership?
        var failPrepare: Bool
        var failLoad: Bool
        var corrupt: Bool
        var quarantined = false
    }
    private let state: OSAllocatedUnfairLock<State>

    init(ownership: FanOwnership? = nil, failPrepare: Bool = false, failLoad: Bool = false, corrupt: Bool = false) {
        state = OSAllocatedUnfairLock(initialState: State(ownership: ownership, failPrepare: failPrepare,
                                                         failLoad: failLoad, corrupt: corrupt))
    }

    var quarantined: Bool { state.withLock { $0.quarantined } }
    func prepare() throws {
        try state.withLock {
            if $0.failPrepare {
                $0.failPrepare = false
                throw CocoaError(.fileReadNoPermission)
            }
        }
    }
    func load() throws -> FanOwnership? {
        try state.withLock {
            if $0.corrupt { throw RecoveryJournalError.corruptRecord }
            if $0.failLoad {
                $0.failLoad = false
                throw CocoaError(.fileReadNoPermission)
            }
            return $0.ownership
        }
    }
    func save(_ ownership: FanOwnership) { state.withLock { $0.ownership = ownership } }
    func clear() { state.withLock { $0.ownership = nil } }
    func quarantineCorruptRecord() {
        state.withLock {
            $0.corrupt = false
            $0.quarantined = true
        }
    }
}
