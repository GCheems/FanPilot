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

    @Test func temperatureLossWhileControllingHoldsTheTargetBeforeReturningToAutomatic() async throws {
        let hardware = HardwareStub(mode: 0, target: 1000, readsFan: true)
        let journal = JournalStub()
        let service = FanService(hardware: hardware, journal: journal, consoleUser: { 501 })
        service.start(powerReady: true)
        defer { service.shutdown() }
        let client = UUID()
        func request(_ command: String) -> HelperStatus {
            service.handle(command, profile: "balanced", client: client, uid: 501)
        }
        func waitForStatus(where matches: (HelperStatus) -> Bool) async throws -> HelperStatus {
            let clock = ContinuousClock()
            let deadline = clock.now + .seconds(8)
            var reply = request("status")
            while !matches(reply) && clock.now < deadline {
                try await clock.sleep(for: .milliseconds(100))
                reply = request("status")
            }
            try #require(matches(reply))
            return reply
        }

        try #require(request("probe").phase == .probing)
        _ = try await waitForStatus { $0.verified && $0.phase == .automatic }
        try #require(request("start").phase == .armed)
        hardware.setTemperatures(cpu: 97, gpuKeys: 2)
        let controlling = try await waitForStatus { $0.phase == .controlling }
        #expect(controlling.requestedRPM == 4900)

        hardware.setTemperatures(cpu: 52, gpuKeys: 1)
        let partial = try await waitForStatus { $0.message.contains("暂缓降速") }
        #expect(partial.phase == .controlling)
        #expect(partial.requestedRPM == 4900)
        #expect(hardware.fanMode() == 1)

        hardware.setTemperatures(cpu: 52, gpuKeys: 0)
        let holding = try await waitForStatus { $0.message.contains("GPU 温度读数不足") }
        #expect(holding.phase == .controlling)
        #expect(holding.requestedRPM == 4900)
        let stopped = try await waitForStatus { $0.phase == .blocked }
        #expect(stopped.message == "GPU 温度读数持续不完整，风扇已交还 macOS")
        #expect(hardware.fanMode() == 0)
        #expect(journal.load() == nil)
    }

    private func ownership() -> FanOwnership {
        var record = FanOwnership(initialTarget: 1000)
        record.lastTarget = 1800
        return record
    }
}

private final class HardwareStub: FanHardware, Sendable {
    private struct State: Sendable {
        var mode: UInt8?
        var target: Double?
        var cpu: Double = 52
        var gpuKeys = 2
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
            let fan = readsFan ? FanReading(actual: values.target ?? 1000, target: values.target,
                                            minimum: 1000, maximum: 4900, mode: values.mode) : nil
            return Telemetry(date: .now, cpuSensors: .init(hottest: values.cpu, available: 12, total: 12),
                             gpuSensors: .init(hottest: values.gpuKeys > 0 ? 48 : nil, available: values.gpuKeys, total: 2),
                             fan: fan, identity: identity, thermalState: .nominal)
        }
    }
    func setTemperatures(cpu: Double, gpuKeys: Int) {
        state.withLock {
            $0.cpu = cpu
            $0.gpuKeys = gpuKeys
        }
    }
    func fanMode() -> UInt8? { state.withLock { $0.mode } }
    func fanTarget() -> Double? { state.withLock { $0.target } }
    func verifyControlHardware(_ reading: FanReading) -> Bool { readsFan }
    func setMode(_ mode: UInt8) { state.withLock { $0.mode = mode } }
    func setTarget(_ rpm: Double) { state.withLock { $0.target = rpm } }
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
