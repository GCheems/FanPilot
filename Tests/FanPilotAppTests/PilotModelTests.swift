import Foundation
import ServiceManagement
import Testing
@testable import FanPilot
@testable import FanPilotCore

@MainActor
struct PilotModelTests {
    @Test func pollingStaysFastForEachVisibleSurfaceAndForHiddenControl() async {
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed),
                                 HelperStatus(.automatic, automaticConfirmed: true)])
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false })
        let window = UUID()
        let popover = UUID()

        #expect(model.monitoringInterval == 4)
        model.setMonitorVisible(true, id: window)
        model.setMonitorVisible(true, id: popover)
        model.setMonitorVisible(false, id: window)
        #expect(model.monitoringInterval == 2)
        model.setMonitorVisible(false, id: popover)
        #expect(model.monitoringInterval == 4)
        model.setCalibrationVisible(true)
        #expect(model.monitoringInterval == 2)
        model.setCalibrationVisible(false)

        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        #expect(model.monitoringInterval == 2)
        await model.stopControl()
        #expect(model.monitoringInterval == 4)

        #expect(model.calibration.begin(reading(), now: 0))
        #expect(model.monitoringInterval == 2)
    }

    @Test(arguments: [nil, HelperStatus(.blocked), HelperStatus(.automatic)] as [HelperStatus?])
    func removingAuthorizationRequiresAnAffirmativeHardwareReadback(reply: HelperStatus?) async {
        let helper = HelperStub([reply])
        let daemon = RegistrationStub()
        let model = PilotModel(helper: helper, daemon: daemon)

        await model.unregisterHelper()

        #expect(helper.commands == [.stop])
        #expect(daemon.removalCount == 0)
        #expect(model.status.phase == .recovery)
    }

    @Test func removingAuthorizationSucceedsAfterConfirmedAutomaticMode() async {
        let helper = HelperStub([HelperStatus(.automatic, automaticConfirmed: true)])
        let daemon = RegistrationStub()
        let model = PilotModel(helper: helper, daemon: daemon)

        await model.unregisterHelper()

        #expect(helper.commands == [.stop])
        #expect(daemon.removalCount == 1)
        #expect(!model.busy)
    }

    @Test func recoveryCanBeRetriedFromAnInactiveLocalSession() async {
        let helper = HelperStub([nil, HelperStatus(.automatic, automaticConfirmed: true)])
        let daemon = RegistrationStub()
        let model = PilotModel(helper: helper, daemon: daemon)
        await model.unregisterHelper()
        #expect(model.destructiveState)

        await model.retryAutomaticRecovery()

        #expect(helper.commands == [.stop, .stop])
        #expect(model.status.phase == .automatic)
        #expect(model.status.automaticConfirmed == true)
        #expect(daemon.removalCount == 0)
    }

    enum RoundEndFailure: CaseIterable {
        case statusTimeout, releasedEarly, stopTimeout
    }

    @Test(arguments: RoundEndFailure.allCases)
    func lossOfHelperControlAtEndOfRoundPreventsRecording(failure: RoundEndFailure) async {
        let armed = HelperStatus(.armed, verified: true)
        let restored = HelperStatus(.automatic, automaticConfirmed: true)
        let finalReplies: [HelperStatus?] = switch failure {
        case .statusTimeout: [nil, restored]
        case .releasedEarly: [restored]
        case .stopTimeout: [armed, nil]
        }
        let helper = HelperStub([HelperStatus(.automatic, verified: true), armed]
            + Array(repeating: armed, count: 179) + finalReplies)
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false })
        let session = model.calibration
        let idle = reading()
        let start: TimeInterval = 410
        #expect(session.begin(idle, now: 0))
        for time in stride(from: 2.0, to: 360.0, by: 2) {
            _ = session.sample(idle, now: time, controlPhase: .automatic)
        }
        #expect(session.sample(idle, now: 360, controlPhase: .automatic))
        model.calibration.throughput = 100
        model.recordCalibrationThroughput()
        await model.processSample(idle, now: start - 30)
        await model.processSample(idle, now: start)
        await model.enableAdaptive()
        #expect(model.status.phase == .armed)

        #expect(session.begin(idle, now: start))
        for offset in stride(from: 2.0, to: 360.0, by: 2) {
            await model.processSample(idle, now: start + offset)
        }
        #expect(session.stage == .running)
        #expect(session.validSampleCount == 90)
        await model.processSample(idle, now: start + 360)

        let stop: [HelperCommand] = failure == .releasedEarly ? [] : [.stop]
        #expect(helper.commands == [.status, .start] + Array(repeating: .status, count: 180) + stop)
        #expect(session.stage == .ready)
        #expect(session.validSampleCount == 0)
        session.throughput = 100
        model.recordCalibrationThroughput()
        #expect(session.results.map(\.mode) == [.system])
    }

    private func reading() -> Telemetry {
        Telemetry(date: .now, cpu: 52, gpu: 49,
                  fan: FanReading(actual: 1000, target: 1000, minimum: 1000, maximum: 4900, mode: 0),
                  identity: HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true),
                  thermalState: .nominal)
    }
}

@MainActor
private final class HelperStub: FanHelperClient {
    private var replies: [HelperStatus?]
    private(set) var commands: [HelperCommand] = []

    init(_ replies: [HelperStatus?]) { self.replies = replies }

    func request(_ command: HelperCommand, profile: Profile) async -> HelperStatus? {
        commands.append(command)
        return replies.isEmpty ? nil : replies.removeFirst()
    }

    func close() {}
}

@MainActor
private final class RegistrationStub: HelperRegistration {
    private(set) var status = SMAppService.Status.enabled
    private(set) var removalCount = 0

    func register() throws {}
    func unregister() async throws {
        removalCount += 1
        status = .notRegistered
    }
}
