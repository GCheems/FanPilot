import AppKit
import Foundation
import ServiceManagement
import Testing
@testable import FanPilot
@testable import FanPilotCore

@MainActor
struct PilotModelTests {
    @Test func launchEnablesVerifiedAdaptiveControlOnlyOnce() async {
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed),
                                 HelperStatus(.automatic, automaticConfirmed: true)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())

        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands.isEmpty)

        await model.processSample(reading(cpu: 72), now: 0)
        await model.activatePendingAdaptiveIfReady()
        #expect(model.status.phase == .armed)

        await model.stopControl()
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .start, .stop])
        #expect(model.status.phase == .automatic)
    }

    @Test func launchWaitsForApprovalAndFanSpeedBeforeProbing() async {
        let helper = HelperStub([HelperStatus(.automatic), HelperStatus(.automatic), HelperStatus(.probing),
                                 HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let daemon = RegistrationStub(status: .requiresApproval)
        let model = makeModel(helper: helper, daemon: daemon)

        await model.processSample(reading(cpu: 82, speed: 1601), now: 0)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands.isEmpty)

        daemon.status = .enabled
        model.refreshApproval()
        await model.activatePendingAdaptiveIfReady()
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])

        await model.processSample(reading(cpu: 82, speed: 1600), now: 2)
        await model.activatePendingAdaptiveIfReady()
        #expect(model.status.phase == .probing)
        await model.processSample(reading(), now: 4)
        #expect(helper.commands == [.status, .status, .probe, .status, .start])
        #expect(model.status.phase == .armed)
    }

    @Test(arguments: [false, true])
    func explicitAdaptiveRequestSurvivesApprovalUnlessCancelled(cancelled: Bool) async {
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let daemon = RegistrationStub(status: .requiresApproval)
        let model = makeModel(helper: helper, daemon: daemon)
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        #expect(model.isWaitingForAdaptive)
        #expect(helper.commands.isEmpty)
        if cancelled { model.cancelPendingAdaptive() }

        daemon.status = .enabled
        model.refreshApproval()
        await model.processSample(reading(), now: 2)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == (cancelled ? [] : [.status, .start]))
        #expect(model.status.phase == (cancelled ? .automatic : .armed))
    }

    @Test func transientStartRejectionWaitsForConsecutiveFreshReadings() async {
        let available = HelperStatus(.automatic, verified: true)
        let deferred = HelperStatus(.blocked, "系统热压力较高。", verified: true, adaptiveConditionsPending: true)
        let helper = HelperStub([available, deferred, available, HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        await model.activatePendingAdaptiveIfReady()
        #expect(model.isWaitingForAdaptive)

        for (time, cpuKeys) in [(2.0, 12), (6, 12), (10, 11), (14, 12), (24, 12), (28, 12)] {
            await model.processSample(reading(cpuKeys: cpuKeys), now: time)
            await model.activatePendingAdaptiveIfReady()
            #expect(helper.commands == [.status, .start])
        }
        await model.processSample(reading(), now: 32)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .start, .status, .start])
        #expect(model.status.phase == .armed)
    }

    enum HandoffSignal: CaseIterable {
        case confirmed, connectionLost, unreadable
    }

    @Test(arguments: HandoffSignal.allCases)
    func sensorOutageRestartsAdaptiveOnlyAfterConfirmedHandoffAndStableReadings(signal: HandoffSignal) async {
        let available = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        let held = HelperStatus(.blocked, "GPU 温度读数持续不完整，已结束控制", verified: true,
                                automaticConfirmed: true, adaptiveConditionsPending: true)
        let interruption: [HelperStatus?] = switch signal {
        case .confirmed: []
        case .connectionLost: [nil]
        case .unreadable: [HelperStatus(.blocked, automaticConfirmed: false, adaptiveConditionsPending: true)]
        }
        let helper = HelperStub([available, HelperStatus(.controlling)] + interruption
                                 + [held, available, HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        if !interruption.isEmpty {
            await model.processSample(reading(gpuKeys: 1), now: 2)
            #expect(model.destructiveState)
            #expect(!model.isWaitingForAdaptive)
        }
        await model.processSample(reading(gpuKeys: 1), now: 4)
        #expect(!model.destructiveState)
        #expect(model.isWaitingForAdaptive)
        #expect(model.activeMessage.contains("GPU"))

        let beforeRetry = helper.commands
        for (time, temperature) in [(8.0, 97.0), (12, 58), (16, 58)] {
            await model.processSample(reading(cpu: temperature), now: time)
            await model.activatePendingAdaptiveIfReady()
            #expect(helper.commands == beforeRetry)
        }
        await model.processSample(reading(), now: 20)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == beforeRetry + [.status, .start])
        #expect(model.status.phase == .armed)
        #expect(!model.isWaitingForAdaptive)
    }

    @Test func systemAutomaticCancelsADeferredRestartAndPersistsSelection() async throws {
        let domain = "FanPilotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let available = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        let stopped = HelperStatus(.blocked, automaticConfirmed: true, adaptiveConditionsPending: true)
        let helper = HelperStub([available, HelperStatus(.armed), stopped, available])
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false }, defaults: defaults)
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        await model.processSample(reading(gpuKeys: 1), now: 2)
        #expect(model.isWaitingForAdaptive)

        await model.selectSystemAutomatic()
        for time in [4.0, 8, 12, 16] {
            await model.processSample(reading(), now: time)
            await model.activatePendingAdaptiveIfReady()
        }
        #expect(helper.commands == [.status, .start, .status, .stop])
        #expect(!model.isWaitingForAdaptive)
        #expect(defaults.bool(forKey: "startupUsesSystemAutomatic"))
    }

    @Test(arguments: [nil, HelperStatus(.recovery), HelperStatus(.automatic)] as [HelperStatus?])
    func quittingKeepsRecoveryAvailableUntilAutomaticModeIsConfirmed(failure: HelperStatus?) async {
        let confirmed = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        let helper = HelperStub([confirmed, HelperStatus(.controlling), failure, confirmed])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()

        #expect(await !model.prepareToQuit())
        #expect(model.destructiveState)
        #expect(helper.closeCount == 0)
        #expect(await model.prepareToQuit())
        #expect(!model.destructiveState)
        #expect(helper.commands == [.status, .start, .stop, .stop])
    }

    @Test func quittingConfirmsAutomaticModeWhenAnAdaptiveStartIsStillInFlight() async {
        let (started, startNotice) = AsyncStream<Void>.makeStream()
        let (proceed, releaseReply) = AsyncStream<Void>.makeStream()
        let automatic = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        let helper = HelperStub([automatic, HelperStatus(.armed), automatic]) { command in
            if command == .start {
                startNotice.yield()
                for await _ in proceed { break }
            }
        }
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        let starting = Task { await model.enableAdaptive() }
        var events = started.makeAsyncIterator()
        _ = await events.next()

        #expect(await model.prepareToQuit())
        releaseReply.finish()
        startNotice.finish()
        await starting.value
        #expect(model.status.phase == .automatic)
        #expect(helper.commands == [.status, .start, .stop])
    }

    @Test(arguments: [false, true])
    func closingCalibrationStopsItsProbeEvenBeforeTheReply(isInFlight: Bool) async {
        let (started, startNotice) = AsyncStream<Void>.makeStream()
        let (proceed, releaseReply) = AsyncStream<Void>.makeStream()
        let stopped = HelperStatus(.automatic, automaticConfirmed: true)
        let helper = HelperStub([HelperStatus(.automatic), HelperStatus(.probing), stopped]) { command in
            if command == .probe && isInFlight {
                startNotice.yield()
                for await _ in proceed { break }
            }
        }
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        model.setCalibrationVisible(true)
        await model.processSample(reading(), now: 0)
        let calibration = Task { await model.prepareCalibration() }
        if isInFlight {
            var events = started.makeAsyncIterator()
            _ = await events.next()
        } else {
            await calibration.value
            #expect(model.status.phase == .probing)
        }
        await model.closeCalibrationWindow()
        releaseReply.finish()
        startNotice.finish()
        await calibration.value

        #expect(helper.commands == [.status, .probe, .stop])
        #expect(model.status.phase == .automatic)
        #expect(model.calibration.stage == .ready)
    }

    @Test func wakeRestoresAdaptiveOnlyAfterConfirmingAutomaticAndResampling() async {
        let confirmed = HelperStatus(.automatic, verified: true, automaticConfirmed: true)
        let helper = HelperStub([confirmed, HelperStatus(.controlling), nil, confirmed, confirmed, HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub(), uptime: { 0 })
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()

        await model.suspendForSleep()
        #expect(model.destructiveState)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .start, .stop])

        await model.resumeAfterWake()
        for time in [20.0, 24] {
            await model.processSample(reading(), now: time)
            await model.activatePendingAdaptiveIfReady()
            #expect(helper.commands == [.status, .start, .stop, .status])
        }
        await model.processSample(reading(), now: 28)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .start, .stop, .status, .status, .start])
        #expect(model.status.phase == .armed)
    }

    @Test func failedStatusAtLaunchNeverSendsProbeAndCanRetry() async {
        let uptime = UptimeStub()
        let helper = HelperStub([nil, HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub(), uptime: { uptime.now })
        await model.processSample(reading(), now: 0)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])
        #expect(model.status.phase == .automatic)
        #expect(!model.destructiveState)
        #expect(!model.activeMessage.isEmpty)

        uptime.now = 4
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])
        uptime.now = 5
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .status, .start])
        #expect(model.status.phase == .armed)
    }

    @Test func adaptiveStatusTimeoutsBackOffFromCompletionAndStopUntilManualRetry() async {
        let uptime = UptimeStub()
        let helper = HelperStub([nil, nil, nil, nil, HelperStatus(.automatic, verified: true), HelperStatus(.armed)]) {
            if $0 == .status { uptime.now += 4 }
        }
        let model = makeModel(helper: helper, daemon: RegistrationStub(), uptime: { uptime.now })
        await model.processSample(reading(), now: 0)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])

        for (index, retryAt) in [9.0, 28.0, 62.0].enumerated() {
            uptime.now = retryAt - 0.1
            await model.activatePendingAdaptiveIfReady()
            #expect(helper.commands == Array(repeating: .status, count: index + 1))
            #expect(model.canRequestControl)

            uptime.now = retryAt
            await model.activatePendingAdaptiveIfReady()
            #expect(helper.commands == Array(repeating: .status, count: index + 2))
        }

        uptime.now = 120
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status, .status, .status, .status])
        #expect(model.canRequestControl)
        #expect(model.activeMessage == "暂时无法连接风扇辅助进程，请稍后重试。")

        await model.enableAdaptive()
        #expect(helper.commands == [.status, .status, .status, .status, .status, .start])
        #expect(model.status.phase == .armed)
    }

    @Test func manualAdaptiveRequestWaitsForSpeedButNotTemperature() async {
        let helper = HelperStub([HelperStatus(.automatic), HelperStatus(.automatic), HelperStatus(.probing),
                                 HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(cpu: 81.7, speed: 1700), now: 0)
        await model.enableAdaptive()
        #expect(model.isWaitingForAdaptive)
        #expect(model.status.phase == .automatic)

        await model.processSample(reading(cpu: 85, speed: 1700), now: 2)
        await model.activatePendingAdaptiveIfReady()
        await model.processSample(reading(cpu: 85, speed: 1601), now: 4)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])

        await model.processSample(reading(cpu: 85, speed: 1600), now: 6)
        await model.activatePendingAdaptiveIfReady()
        #expect(model.status.phase == .probing)
        await model.processSample(reading(cpu: 69), now: 8)
        #expect(model.status.phase == .armed)
        #expect(!model.isWaitingForAdaptive)
        #expect(helper.commands == [.status, .status, .probe, .status, .start])
    }

    @Test func cancellingACoolingRequestPreventsAutomaticActivation() async {
        let helper = HelperStub([HelperStatus(.automatic)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(cpu: 80, speed: 1700), now: 0)
        await model.enableAdaptive()
        #expect(model.isWaitingForAdaptive)

        model.cancelPendingAdaptive()
        await model.processSample(reading(cpu: 69), now: 2)
        await model.activatePendingAdaptiveIfReady()
        #expect(helper.commands == [.status])
        #expect(!model.isWaitingForAdaptive)
        #expect(model.activeMessage.isEmpty)
    }

    @Test(arguments: [false, true])
    func retriesWhenTheHelperFindsConditionsHaveWorsened(beforeProbe: Bool) async {
        let automatic = HelperStatus(.automatic)
        let probing = HelperStatus(.probing)
        let hot = HelperStatus(.blocked, probeConditionsPending: true)
        let initialReplies = beforeProbe ? [automatic, hot] : [automatic, probing, hot]
        let helper = HelperStub(initialReplies + [automatic, probing, HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(cpu: 70), now: 0)
        await model.enableAdaptive()
        await model.processSample(reading(cpu: 80, speed: 1700), now: 2)
        await model.activatePendingAdaptiveIfReady()
        #expect(model.isWaitingForAdaptive)
        #expect(helper.commands == (beforeProbe ? [.status, .probe] : [.status, .probe, .status]))

        await model.processSample(reading(cpu: 69), now: 4)
        await model.activatePendingAdaptiveIfReady()
        await model.processSample(reading(cpu: 69), now: 6)
        #expect(model.status.phase == .armed)
        #expect(!model.isWaitingForAdaptive)
    }

    @Test func existingControlStillRequiresRecoveryAfterConnectionLoss() async {
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed), nil])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        await model.enableAdaptive()
        #expect(helper.commands == [.status, .start, .status])
        #expect(model.destructiveState)
    }

    @Test func externalControllerPreventsControlRequests() async {
        let helper = HelperStub([])
        let model = makeModel(helper: helper, daemon: RegistrationStub(), detectController: { true })
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        #expect(helper.commands.isEmpty)
        #expect(model.activeMessage.contains("其他正在运行的风扇工具"))
    }

    @Test func partialCPUReadingKeepsTheMenuTemperatureWithoutTurningItIntoControlInput() async {
        let model = makeModel(helper: HelperStub([]), daemon: RegistrationStub())
        await model.processSample(reading(cpu: 82, cpuKeys: 11), now: 0)
        let label = MenuBarStatusLabel(model: model)
        #expect(label.temperature == "≈82°")
        #expect(label.summary.contains("部分传感器缺读"))
        #expect(model.sample?.controlTemperature == nil)
    }

    @Test func menuBarChangesColorWhenTemperatureRoundsToTheSameNumber() async {
        let model = makeModel(helper: HelperStub([]), daemon: RegistrationStub())
        let previousDisplay = model.menuBarDisplay
        model.menuBarDisplay = .temperatureAndRPM
        defer { model.menuBarDisplay = previousDisplay }

        await model.processSample(reading(cpu: 79.9), now: 0)
        let warm = MenuBarStatusLabel(model: model)
        await model.processSample(reading(cpu: 80.1), now: 2)
        let elevated = MenuBarStatusLabel(model: model)
        let primaryColor = warm.attributedTitle(font: .systemFont(ofSize: 13)).attribute(.foregroundColor, at: 0, effectiveRange: nil)
        let styled = elevated.attributedTitle(font: .systemFont(ofSize: 13))

        #expect(warm.temperature == elevated.temperature)
        #expect(warm.temperatureBand == .warm)
        #expect(elevated.temperatureBand == .elevated)
        #expect(styled.string == "80° 1000")
        #expect(primaryColor != nil)
        var range = NSRange()
        #expect(styled.attribute(.foregroundColor, at: 0, effectiveRange: &range) != nil)
        #expect(range == NSRange(location: 0, length: 3))
        #expect(styled.attribute(.foregroundColor, at: 4, effectiveRange: nil) == nil)
    }

    @Test func menuBarSmoothsShortSpikesAndShowsAnEmergencyImmediately() async {
        let model = makeModel(helper: HelperStub([]), daemon: RegistrationStub())
        await model.processSample(reading(cpu: 60), now: 0)
        await model.processSample(reading(cpu: 72), now: 2)
        #expect(model.menuBarReading.temperature == 64)
        #expect(model.sample?.cpu == 72)
        await model.processSample(reading(cpu: 98), now: 4)
        #expect(model.menuBarReading.temperature == 98)
        await model.processSample(reading(cpu: 59), now: 12)
        #expect(model.menuBarReading.temperature == 59)
    }

    @Test func monitorReusesFreshHelperTelemetryAndFallsBackForRepeatedOrMissingSnapshots() async {
        let time = UptimeStub()
        time.now = 100
        let local = reading(cpu: 65)
        let shared = reading(cpu: 81, speed: 2000)
        let snapshots = HelperStatus(.controlling, rpm: 2100, snapshot: .init(
            telemetry: shared, sampledAt: 101, controlTemperature: 79
        ))
        let old = HelperStatus(.controlling, rpm: 2100, snapshot: .init(
            telemetry: shared, sampledAt: 103, controlTemperature: 79
        ))
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed),
                                 snapshots, snapshots, old, HelperStatus(.armed)])
        let reader = MonitorReaderStub(local)
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false },
                               defaults: UserDefaults(suiteName: "FanPilotTests.\(UUID().uuidString)")!,
                               uptime: { time.now }, reader: reader)
        model.setMonitorVisible(true, id: UUID())
        await model.poll()
        #expect(model.status.phase == .armed)
        #expect(await reader.hardwareReads == 1)

        time.now = 102
        await model.poll()
        #expect(model.sample == shared)
        #expect(model.controlTemperature == 79)
        #expect(model.cpuUsagePercent == 12)
        #expect(await reader.hardwareReads == 1)
        #expect(await reader.cpuOnlyReads == 1)

        time.now = 103
        await model.poll()
        #expect(model.sample == local)
        #expect(await reader.hardwareReads == 2)

        time.now = 108
        await model.poll()
        #expect(model.sample == local)
        #expect(model.controlTemperature == nil)
        #expect(await reader.hardwareReads == 3)

        time.now = 110
        await model.poll()
        #expect(model.sample == local)
        #expect(await reader.hardwareReads == 4)
    }

    @Test func pollingStaysFastForEachVisibleSurfaceAndForHiddenControl() async {
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed),
                                 HelperStatus(.automatic, automaticConfirmed: true)])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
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

    @Test func dismissingTemperatureWarningSuppressesRepeatedStatusButShowsNewFailure() async {
        let warning = HelperStatus(.controlling, "GPU 温度读数不完整，暂缓降速")
        let stopped = HelperStatus(.blocked, "GPU 温度读数持续不完整，风扇已交还 macOS")
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed),
                                 warning, warning, HelperStatus(.controlling), warning, stopped])
        let model = makeModel(helper: helper, daemon: RegistrationStub())
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()

        await model.processSample(reading(), now: 2)
        #expect(model.activeMessage == warning.message)
        model.dismissMessage()
        #expect(model.activeMessage.isEmpty)
        await model.processSample(reading(), now: 4)
        #expect(model.activeMessage.isEmpty)
        await model.processSample(reading(), now: 6)
        #expect(model.activeMessage.isEmpty)
        await model.processSample(reading(), now: 8)
        #expect(model.activeMessage == warning.message)
        await model.processSample(reading(), now: 10)
        #expect(model.modeText == "系统自动")
        #expect(model.activeMessage == stopped.message)
        model.dismissMessage()
        #expect(model.activeMessage.isEmpty)
        await model.processSample(reading(), now: 12)
        #expect(model.activeMessage.isEmpty)
        #expect(model.status.phase == .blocked)
    }

    @Test(arguments: [nil, HelperStatus(.blocked), HelperStatus(.automatic)] as [HelperStatus?])
    func removingAuthorizationRequiresAnAffirmativeHardwareReadback(reply: HelperStatus?) async {
        let helper = HelperStub([reply])
        let daemon = RegistrationStub()
        let model = makeModel(helper: helper, daemon: daemon)

        await model.unregisterHelper()

        #expect(helper.commands == [.stop])
        #expect(daemon.removalCount == 0)
        #expect(model.status.phase == .recovery)
    }

    @Test func removingAuthorizationSucceedsAfterConfirmedAutomaticMode() async {
        let helper = HelperStub([HelperStatus(.automatic, automaticConfirmed: true)])
        let daemon = RegistrationStub()
        let model = makeModel(helper: helper, daemon: daemon)

        await model.unregisterHelper()

        #expect(helper.commands == [.stop])
        #expect(daemon.removalCount == 1)
        #expect(!model.busy)
    }

    @Test func recoveryCanBeRetriedFromAnInactiveLocalSession() async {
        let helper = HelperStub([nil, HelperStatus(.automatic, automaticConfirmed: true)])
        let daemon = RegistrationStub()
        let model = makeModel(helper: helper, daemon: daemon)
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
        let model = makeModel(helper: helper, daemon: RegistrationStub())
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
        for time in stride(from: start - 30, through: start, by: 2) {
            await model.processSample(idle, now: time)
        }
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

    @Test(arguments: [true, false])
    func recommendationPersistsOnlyAfterAdaptiveControlAcceptsIt(accepted: Bool) async throws {
        let domain = "FanPilotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let helper = HelperStub([HelperStatus(.automatic), HelperStatus(.probing),
                                 HelperStatus(.automatic, verified: true), HelperStatus(accepted ? .armed : .blocked)])
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false }, defaults: defaults)
        let session = model.calibration
        let idle = reading()
        for (start, telemetry) in [(0.0, reading(cpu: 88, speed: 1000)),
                                   (430, reading(cpu: 80, speed: 1940)),
                                   (860, reading(cpu: 83, speed: 1670))] {
            for time in stride(from: start - 30, to: start, by: 2) {
                session.observeCooldown(idle, now: time)
            }
            try #require(session.begin(idle, now: start))
            let phase: ControlPhase = session.mode == .system ? .automatic : .armed
            for offset in stride(from: 2.0, through: 360, by: 2) {
                _ = session.sample(telemetry, now: start + offset, controlPhase: phase)
            }
            session.throughput = 100
            session.recordThroughput()
        }
        try #require(session.recommendation?.mode == .quieter)
        await model.processSample(idle, now: 1300)
        await model.applyRecommendation()
        #expect(helper.commands == [.status, .probe])
        #expect(helper.profiles.last == .quieter)
        #expect(defaults.string(forKey: "selectedProfile") == nil)
        #expect(model.profile == .balanced)

        await model.processSample(idle, now: 1302)
        #expect(helper.commands == [.status, .probe, .status, .start])
        #expect(helper.profiles.last == .quieter)
        #expect(model.profile == (accepted ? .quieter : .balanced))
        #expect(model.recommendedProfile == (accepted ? .quieter : nil))
        #expect(defaults.string(forKey: "selectedProfile") == (accepted ? Profile.quieter.rawValue : nil))
        #expect(defaults.string(forKey: "recommendedProfile") == (accepted ? Profile.quieter.rawValue : nil))
    }

    @Test func recommendedSystemModeSurvivesRelaunchUntilAdaptiveIsExplicitlyEnabled() async throws {
        let domain = "FanPilotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        defaults.set(Profile.cooler.rawValue, forKey: "selectedProfile")
        let helper = HelperStub([HelperStatus(.automatic, automaticConfirmed: true)])
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false }, defaults: defaults)
        let session = model.calibration
        let idle = reading()
        for (start, speed) in [(0.0, 1100.0), (430, 1600), (860, 1800)] {
            for time in stride(from: start - 30, to: start, by: 2) {
                session.observeCooldown(idle, now: time)
            }
            try #require(session.begin(idle, now: start))
            let phase: ControlPhase = session.mode == .system ? .automatic : .armed
            for offset in stride(from: 2.0, through: 360, by: 2) {
                _ = session.sample(reading(cpu: 80, speed: speed), now: start + offset, controlPhase: phase)
            }
            session.throughput = 100
            session.recordThroughput()
        }
        try #require(session.recommendation?.mode == .system)
        await model.applyRecommendation()
        #expect(helper.commands == [.stop])
        #expect(model.message == "已应用校准推荐：系统自动")

        let afterRestart = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed)])
        let relaunched = PilotModel(helper: afterRestart, daemon: RegistrationStub(), detectController: { false }, defaults: defaults)
        await relaunched.processSample(idle, now: 0)
        await relaunched.activatePendingAdaptiveIfReady()
        #expect(afterRestart.commands.isEmpty)
        await relaunched.enableAdaptive()
        #expect(afterRestart.commands == [.status, .start])
        #expect(afterRestart.profiles.last == .cooler)
        #expect(relaunched.status.phase == .armed)
        #expect(!defaults.bool(forKey: "startupUsesSystemAutomatic"))
    }

    @Test func rejectedProfileChangeDoesNotReplaceTheSavedChoice() async throws {
        let domain = "FanPilotTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let helper = HelperStub([HelperStatus(.automatic, verified: true), HelperStatus(.armed), HelperStatus(.blocked)])
        let model = PilotModel(helper: helper, daemon: RegistrationStub(), detectController: { false }, defaults: defaults)
        await model.processSample(reading(), now: 0)
        await model.enableAdaptive()
        await model.selectProfile(.cooler)
        #expect(helper.commands == [.status, .start, .start])
        #expect(helper.profiles.last == .cooler)
        #expect(model.profile == .balanced)
        #expect(defaults.string(forKey: "selectedProfile") == nil)
    }

    private func makeModel(
        helper: HelperStub, daemon: RegistrationStub,
        detectController: @escaping @MainActor () -> Bool = { false },
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) -> PilotModel {
        PilotModel(helper: helper, daemon: daemon, detectController: detectController,
                   defaults: UserDefaults(suiteName: "FanPilotTests.\(UUID().uuidString)")!, uptime: uptime)
    }

    private func reading(cpu: Double = 52, speed: Double = 1000, cpuKeys: Int = 12, gpuKeys: Int = 2) -> Telemetry {
        Telemetry(date: .now, cpuSensors: .init(hottest: cpu, available: cpuKeys, total: 12),
                  gpuSensors: .init(hottest: 49, available: gpuKeys, total: 2),
                  fan: FanReading(actual: speed, target: speed, minimum: 1000, maximum: 4900, mode: 0),
                  identity: HardwareIdentity(model: "Mac16,10", systemVersion: "27.2.1", verified: true),
                  thermalState: .nominal)
    }
}

@MainActor
private final class UptimeStub {
    var now: TimeInterval = 0
}

private actor MonitorReaderStub: PilotTelemetryReader {
    private let reading: Telemetry
    private(set) var hardwareReads = 0
    private(set) var cpuOnlyReads = 0

    init(_ reading: Telemetry) { self.reading = reading }

    func read() -> Telemetry { reading }
    func readForMonitor(usageEpoch: UInt64?) -> (reading: Telemetry, cpuPercent: Int?) {
        hardwareReads += 1
        return (reading, usageEpoch == nil ? nil : 10)
    }
    func readCPUUsage(epoch: UInt64?) -> Int? {
        cpuOnlyReads += 1
        return epoch == nil ? nil : 12
    }
    func readFanMode() -> UInt8? { reading.fan?.mode }
    func reopen() {}
}

@MainActor
private final class HelperStub: FanHelperClient {
    private var replies: [HelperStatus?]
    private let onRequest: @MainActor (HelperCommand) async -> Void
    private(set) var commands: [HelperCommand] = []
    private(set) var profiles: [Profile] = []
    private(set) var closeCount = 0

    init(_ replies: [HelperStatus?], onRequest: @escaping @MainActor (HelperCommand) async -> Void = { _ in }) {
        self.replies = replies
        self.onRequest = onRequest
    }

    func request(_ command: HelperCommand, profile: Profile) async -> HelperStatus? {
        commands.append(command)
        profiles.append(profile)
        let reply = replies.isEmpty ? nil : replies.removeFirst()
        await onRequest(command)
        return reply
    }

    func close() { closeCount += 1 }
}

@MainActor
private final class RegistrationStub: HelperRegistration {
    var status: SMAppService.Status
    private(set) var removalCount = 0

    init(status: SMAppService.Status = .enabled) { self.status = status }

    func register() throws {}
    func unregister() async throws {
        removalCount += 1
        status = .notRegistered
    }
}
