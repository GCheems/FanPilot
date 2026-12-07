import Foundation
import os
import Testing
@testable import FanPilotCore
@testable import FanPilotHelper

struct FanServiceTests {
    @Test func interruptedControlRestoresAutomaticWithNoActualRPM() {
        let hardware = HardwareStub(mode: 1, target: 1800)
        let journal = JournalStub(ownership: ownership())
        let service = FanService(hardware: hardware, journal: journal, consoleUser: { 501 })

        #expect(hardware.telemetry().fan == nil)
        service.start(powerReady: true)

        #expect(hardware.fanMode() == 0)
        #expect(journal.load() == nil)
        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)
        #expect(reply.phase == .automatic)
        #expect(reply.automaticConfirmed == true)
    }

    @Test func conflictingTargetKeepsRecoveryJournalAndManualMode() {
        let hardware = HardwareStub(mode: 1, target: 2200)
        let journal = JournalStub(ownership: ownership())
        let service = FanService(hardware: hardware, journal: journal, consoleUser: { 501 })
        service.start(powerReady: true)

        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)

        #expect(reply.phase == .recovery)
        #expect(reply.automaticConfirmed != true)
        #expect(hardware.fanMode() == 1)
        #expect(journal.load()?.lastTarget == 1800)
    }

    @Test(arguments: [UInt8?.none, 1, 2, 3])
    func stopWithoutLocalOwnershipRequiresCurrentAutomaticMode(mode: UInt8?) {
        let hardware = HardwareStub(mode: mode, target: nil)
        let service = FanService(hardware: hardware, journal: JournalStub(), consoleUser: { 501 })
        service.start(powerReady: true)

        let reply = service.handle("stop", profile: "balanced", client: UUID(), uid: 501)

        #expect(reply.phase == (mode == 3 ? .automatic : .recovery))
        #expect((reply.automaticConfirmed == true) == (mode == 3))
        #expect(hardware.fanMode() == mode)
    }

    private func ownership() -> FanOwnership {
        var record = FanOwnership(initialTarget: 1000)
        record.lastTarget = 1800
        return record
    }
}

private final class HardwareStub: FanHardware {
    let identity = HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true)
    private let mode: OSAllocatedUnfairLock<UInt8?>
    private let target: Double?

    init(mode: UInt8?, target: Double?) {
        self.mode = OSAllocatedUnfairLock(initialState: mode)
        self.target = target
    }

    func reopen() {}
    func telemetry() -> Telemetry {
        Telemetry(date: .now, cpu: 52, gpu: 48, fan: nil, identity: identity, thermalState: .nominal)
    }
    func fanMode() -> UInt8? { mode.withLock { $0 } }
    func fanTarget() -> Double? { target }
    func verifyControlHardware(_ reading: FanReading) -> Bool { false }
    func setMode(_ mode: UInt8) { self.mode.withLock { $0 = mode } }
    func setTarget(_ rpm: Double) {}
}

private final class JournalStub: FanRecoveryJournal {
    private let record: OSAllocatedUnfairLock<FanOwnership?>

    init(ownership: FanOwnership? = nil) {
        record = OSAllocatedUnfairLock(initialState: ownership)
    }

    func prepare() {}
    func load() -> FanOwnership? { record.withLock { $0 } }
    func save(_ ownership: FanOwnership) { record.withLock { $0 = ownership } }
    func clear() { record.withLock { $0 = nil } }
}
