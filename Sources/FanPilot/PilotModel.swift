import AppKit
import FanPilotCore
import Foundation
import Observation
import ServiceManagement

enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case temperature = "温度"
    case temperatureAndRPM = "温度与转速"
    case iconOnly = "仅图标"

    var id: Self { self }
}

@Observable @MainActor
final class PilotModel {
    private static let approvalPrompt = "在系统设置的登录项中允许 FanPilot，然后继续。"
    private static let externalManualPrompt = "检测到外部手动模式，请先用原控制工具切回系统自动。"
    private static let controllerPrompt = "请先退出 Macs Fan Control 或其他正在运行的风扇工具。"
    private static let waitingForProbePrompt = "等待读数有效、系统热压力和风扇转速回落后，将自动自检并开启自适应。"
    private static let waitingForReadingsPrompt = "风扇处于系统自动，且读数和热压力连续稳定 8 秒后，将重试自适应。"
    private nonisolated static let stableReadingDuration: TimeInterval = 8
    private static let adaptiveRetryDelays: [TimeInterval] = [5, 15, 30]
    private static let startupAutomaticKey = "startupUsesSystemAutomatic"

    private(set) var sample: Telemetry?
    private(set) var history: [Telemetry] = []
    private(set) var historyRevision: UInt64 = 0
    private(set) var cpuUsagePercent: Int?
    private(set) var fanSpeedTier: FanSpeedTier?
    private(set) var menuBarReading = MenuBarReading()
    private(set) var status = HelperStatus(.automatic)
    private(set) var approval = SMAppService.Status.notRegistered
    private var controlBusy = false
    private var removingHelper = false
    private(set) var message = ""
    private(set) var profile = Profile.balanced
    private(set) var recommendedProfile: Profile?
    var menuBarDisplay: MenuBarDisplay = .temperature {
        didSet {
            defaults.set(menuBarDisplay.rawValue, forKey: "menuBarDisplay")
        }
    }
    let calibration = CalibrationSession()

    @ObservationIgnored private let reader: any PilotTelemetryReader
    @ObservationIgnored private let helper: any FanHelperClient
    @ObservationIgnored private let daemon: any HelperRegistration
    @ObservationIgnored private let detectController: @MainActor () -> Bool
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let uptime: @MainActor () -> TimeInterval
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var monitorSleep: Task<Void, Never>?
    @ObservationIgnored private var pollRevision: UInt64 = 0
    @ObservationIgnored private var usageEpoch: UInt64 = 0
    @ObservationIgnored private var visibleMonitors: Set<UUID> = []
    @ObservationIgnored private var calibrationVisible = false
    @ObservationIgnored private var calibrationWindowRevision = 0
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var controlWritePending = false
    @ObservationIgnored private var session = false {
        didSet { if session && !oldValue { wakeMonitor() } }
    }
    @ObservationIgnored private var afterProbe: ProbePurpose?
    @ObservationIgnored private var adaptiveToResume: ProbePurpose?
    private var pendingAdaptive: PendingAdaptive?
    @ObservationIgnored private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var lastDataUptime: TimeInterval?
    @ObservationIgnored private var smoothedMenuTemperature: Double?
    @ObservationIgnored private(set) var historyBreaks: Set<Date> = []
    @ObservationIgnored private var needsHistoryBreak = false
    @ObservationIgnored private var lastApprovalCheck: TimeInterval = -.infinity

    private enum ProbePurpose { case adaptive(Profile, recommended: Bool = false), calibration }
    private enum AdaptiveWait { case approval, probe, stableReadings }

    private struct PendingAdaptive {
        var recommendedProfile: Profile?
        var wait: AdaptiveWait?
        var retryAt: TimeInterval = -.infinity
        var retryCount = 0
        var firstReadyAt: TimeInterval?
        var lastReadyAt: TimeInterval?

        var hasStableReadings: Bool {
            guard let firstReadyAt, let lastReadyAt else { return false }
            return lastReadyAt - firstReadyAt >= PilotModel.stableReadingDuration
        }

        mutating func observeReadiness(_ ready: Bool, now: TimeInterval) {
            guard ready else {
                firstReadyAt = nil
                lastReadyAt = nil
                return
            }
            if lastReadyAt.map({ !(0...6).contains(now - $0) }) ?? true { firstReadyAt = now }
            lastReadyAt = now
        }
    }

    init(
        helper: any FanHelperClient = HelperClient(),
        daemon: any HelperRegistration = SMAppService.daemon(plistName: HelperTrust.daemonPlist),
        detectController: @escaping @MainActor () -> Bool = { PilotModel.externalControllerRunning() },
        defaults: UserDefaults = .standard,
        uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        reader: any PilotTelemetryReader = TelemetryReader()
    ) {
        self.helper = helper
        self.daemon = daemon
        self.detectController = detectController
        self.defaults = defaults
        self.uptime = uptime
        self.reader = reader
        if !defaults.bool(forKey: Self.startupAutomaticKey) { pendingAdaptive = PendingAdaptive() }
        if let configured = defaults.string(forKey: "selectedProfile"),
           let previous = Profile(rawValue: configured) {
            profile = previous
        }
        if let recommended = defaults.string(forKey: "recommendedProfile"),
           let stored = Profile(rawValue: recommended) {
            recommendedProfile = stored
        }
        if let display = defaults.string(forKey: "menuBarDisplay"),
           let stored = MenuBarDisplay(rawValue: display) {
            menuBarDisplay = stored
        }
    }

    private static func externalControllerRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let id = app.bundleIdentifier?.lowercased() ?? ""
            let name = app.localizedName?.lowercased() ?? ""
            return id.hasPrefix("com.crystalidea.macsfancontrol") ||
                ["macs fan control", "tg pro", "macfan", "fanctl", "fan control"].contains(name)
        }
    }

    var controllerDetected: Bool { detectController() }
    var hardwareVerified: Bool { sample?.identity.verified == true }
    var busy: Bool { controlBusy || removingHelper }
    var canRequestControl: Bool { hardwareVerified && !busy && status.phase != .recovery }
    var destructiveState: Bool { status.phase == .recovery }
    var canApplyRecommendation: Bool {
        guard calibration.stage == .summary, let recommendation = calibration.recommendation,
              !busy, !destructiveState, !isAsleep, status.phase != .probing else { return false }
        return recommendation.mode.profile == nil || canRequestControl
    }
    var isAdaptiveActive: Bool {
        status.phase.isAdaptiveControl || status.phase == .probing
    }
    var isWaitingForAdaptive: Bool { pendingAdaptive?.wait != nil }
    var controlTemperature: Double? {
        guard status.phase.isAdaptiveControl, let snapshot = status.snapshot,
              (0...4).contains(uptime() - snapshot.sampledAt) else { return nil }
        return snapshot.controlTemperature
    }

    var monitoringInterval: TimeInterval {
        !visibleMonitors.isEmpty || calibrationVisible || calibration.stage == .running || session || busy ? 2 : 4
    }

    func setMonitorVisible(_ visible: Bool, id: UUID) {
        let previouslyVisible = !visibleMonitors.isEmpty
        if visible { visibleMonitors.insert(id) } else { visibleMonitors.remove(id) }
        let currentlyVisible = !visibleMonitors.isEmpty
        guard previouslyVisible != currentlyVisible else { return }
        resetCPUUsage()
        wakeMonitor()
    }

    func setCalibrationVisible(_ visible: Bool) {
        guard calibrationVisible != visible else { return }
        calibrationVisible = visible
        wakeMonitor()
    }

    func closeCalibrationWindow() async {
        setCalibrationVisible(false)
        calibrationWindowRevision += 1
        if calibration.stage == .running {
            await retryCalibrationRound("校准窗口已关闭，本轮采样已停止，已完成轮次已保留。")
        } else if case .calibration = afterProbe {
            await stopControl(requireConfirmation: true)
        }
    }

    var activeMessage: String {
        if !message.isEmpty { return message }
        if destructiveState { return "尚未确认风扇由系统自动控制。" }
        switch pendingAdaptive?.wait {
        case .approval: return approval == .enabled ? "等待读数有效后将继续开启自适应。" : Self.approvalPrompt
        case .probe: return Self.waitingForProbePrompt
        case .stableReadings: return Self.waitingForReadingsPrompt
        case nil: return ""
        }
    }

    var modeText: String {
        switch status.phase {
        case .probing: "风扇自检"
        case .armed: "自适应 · 待命"
        case .controlling: "自适应 · 调速中"
        case .recovery: "需要确认系统接管"
        case .automatic, .blocked:
            switch menuBarReading.fanMode {
            case 0, 3: "系统自动"
            case 1: "外部手动模式"
            default: "风扇状态不可用"
            }
        }
    }

    func startMonitoring() {
        guard monitorTask == nil else { return }
        approval = daemon.status
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        sleepObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.willSleepNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.suspendForSleep() }
        }
        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in await self?.resumeAfterWake() }
        }
        quitObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.controllerDetected && self.message == Self.controllerPrompt {
                    self.message = ""
                }
            }
        }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshApproval()
            }
        }
        monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let revision = self?.pollRevision else { return }
                let start = ProcessInfo.processInfo.systemUptime
                await self?.poll()
                guard let interval = self?.monitoringInterval, let asleep = self?.isAsleep else { return }
                if !asleep && self?.pollRevision != revision { continue }
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                let delay = asleep ? 3600 : max(0.1, interval - elapsed)
                let pause = Task<Void, Never> {
                    try? await Task.sleep(for: .seconds(delay), tolerance: .milliseconds(100))
                }
                self?.monitorSleep = pause
                await pause.value
                self?.monitorSleep = nil
            }
        }
    }

    func suspendForSleep() async {
        guard !isAsleep else { return }
        isAsleep = true
        needsHistoryBreak = true
        smoothedMenuTemperature = nil
        resetCPUUsage()
        fanSpeedTier = nil
        wakeMonitor()
        calibration.resetCooldown()
        if calibration.stage == .running {
            calibration.retryCurrentRound("睡眠已中断本轮采样，可冷却后重测本轮。")
        } else if status.phase.isAdaptiveControl {
            deferAdaptive(.adaptive(profile), until: .stableReadings, message: Self.waitingForReadingsPrompt)
        } else if let purpose = afterProbe ?? adaptiveToResume {
            deferAdaptive(purpose, until: .stableReadings, message: Self.waitingForReadingsPrompt)
        }
        pendingAdaptive?.observeReadiness(false, now: uptime())
        await stopControl(preserveAdaptiveRequest: true)
    }

    func resumeAfterWake() async {
        await reader.reopen()
        lastDataUptime = nil
        isAsleep = false
        wakeMonitor()
    }

    func refreshApproval() {
        let previous = approval
        approval = daemon.status
        lastApprovalCheck = ProcessInfo.processInfo.systemUptime
        if approval == .enabled && (previous == .requiresApproval || message == Self.approvalPrompt) {
            message = pendingAdaptive == nil
                ? "后台授权已生效，现在可以启用自适应调速。"
                : "后台授权已生效。等待读数有效后将继续开启自适应。"
            wakeMonitor()
        }
    }

    func dismissMessage() {
        guard !destructiveState else { return }
        message = ""
    }

    func cancelPendingAdaptive() {
        guard isWaitingForAdaptive else { return }
        pendingAdaptive = nil
        message = ""
    }

    func selectProfile(_ next: Profile) async {
        guard calibration.stage != .running, status.phase != .probing, !busy, !destructiveState else { return }
        if status.phase.isAdaptiveControl {
            guard await startSession(next) else { return }
        }
        saveProfile(next)
    }

    private func saveProfile(_ next: Profile) {
        profile = next
        defaults.set(next.rawValue, forKey: "selectedProfile")
    }

    func enableAdaptive() async {
        guard canRequestControl, !isAsleep, calibration.stage != .running, status.phase != .probing else { return }
        pendingAdaptive = nil
        await prepareControl(.adaptive(profile))
    }

    func prepareCalibration() async {
        guard calibration.stage == .ready else { return }
        pendingAdaptive = nil
        await prepareControl(.calibration)
    }

    func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func unregisterHelper() async {
        guard calibration.stage != .running, !busy else { return }
        pendingAdaptive = nil
        refreshApproval()
        guard approval == .enabled || approval == .requiresApproval else { return }
        removingHelper = true
        defer { removingHelper = false }

        var confirmed = false
        if approval == .requiresApproval && !session && !isAdaptiveActive && !destructiveState {
            // A daemon awaiting approval cannot answer XPC. Inspect the live mode before removing it.
            let mode = await reader.readFanMode()
            if daemon.status == .requiresApproval {
                guard FanReading.isAutomaticMode(mode) else {
                    message = "尚未确认风扇处于系统自动，无法移除后台授权。"
                    return
                }
                confirmed = true
            }
        }
        if !confirmed { guard await stopControl(requireConfirmation: true) else { return } }
        do {
            try await daemon.unregister()
            refreshApproval()
            message = "已移除 FanPilot 后台授权。"
        } catch {
            message = "无法移除后台授权：\(error.localizedDescription)"
        }
    }

    func retryAutomaticRecovery() async {
        guard destructiveState, !busy else { return }
        if await stopControl(requireConfirmation: true) {
            message = "已确认风扇由系统自动控制。"
        }
    }

    @discardableResult
    func stopControl(requireConfirmation: Bool = false, preserveAdaptiveRequest: Bool = false) async -> Bool {
        if !preserveAdaptiveRequest { pendingAdaptive = nil }
        adaptiveToResume = nil
        generation += 1
        let revision = generation
        afterProbe = nil
        controlBusy = true
        defer { if generation == revision { controlBusy = false } }

        let needsReply = requireConfirmation || mayHaveControl
        if needsReply {
            let reply = await helper.request(.stop)
            guard generation == revision else { return false }
            controlWritePending = false
            guard let reply, reply.phase == .automatic, reply.automaticConfirmed == true else {
                let detail = reply.flatMap { $0.message.isEmpty ? nil : $0.message }
                let fallback = reply?.phase == .automatic
                    ? "辅助进程未提供风扇模式回读。请更新 FanPilot 后重试。"
                    : "辅助进程暂时无法确认风扇恢复。"
                status = HelperStatus(.recovery, detail ?? fallback)
                message = status.message
                session = true
                return false
            }
            status = reply
            message = reply.message
        } else {
            status = HelperStatus(.automatic, verified: status.verified)
            message = ""
        }
        session = false
        helper.close()
        return true
    }

    private var mayHaveControl: Bool { session || destructiveState || isAdaptiveActive || controlWritePending }

    func prepareToQuit() async -> Bool {
        if calibration.stage == .running { calibration.cancel() }
        return await stopControl()
    }

    func resetCalibration() {
        guard calibration.stage != .running else { return }
        calibration.reset()
    }

    func prepareCalibrationRetest(_ mode: CalibrationMode) async {
        guard calibration.stage == .summary, !busy, !isAsleep, !destructiveState,
              status.phase != .probing else { return }
        if session || isAdaptiveActive {
            guard await stopControl(requireConfirmation: true) else { return }
        }
        calibration.prepareRetest(mode)
    }

    func beginTrial() async {
        guard !busy, hardwareVerified, calibration.stage == .ready else { return }
        pendingAdaptive = nil
        let mode = calibration.mode
        let windowRevision = calibrationWindowRevision
        if mode == .system && (session || status.phase == .recovery) {
            guard await stopControl() else { return }
        }
        guard status.phase != .recovery else { return }
        let revision = generation
        controlBusy = true
        let reading = await reader.read()
        guard revision == generation else { return }
        controlBusy = false
        guard !busy, !isAsleep, calibrationWindowRevision == windowRevision,
              calibration.mode == mode, calibration.stage == .ready else { return }
        if mode != .system, !status.verified {
            message = "请运行风扇自检，再开始本轮校准。"
            return
        }
        guard !controllerDetected else {
            message = Self.controllerPrompt
            return
        }
        guard calibration.begin(reading, now: uptime()) else { return }
        wakeMonitor()
        if let testProfile = mode.profile {
            let accepted = await startSession(testProfile)
            if !accepted && calibration.stage == .running {
                calibration.retryCurrentRound(message.isEmpty ? "无法启动本轮自适应控制。" : message)
                await stopControl()
            }
        }
    }

    func retryCalibrationRound(_ reason: String? = nil) async {
        calibration.retryCurrentRound(reason)
        await stopControl()
    }

    func cancelCalibration() async {
        calibration.cancel()
        await stopControl()
    }

    func recordCalibrationThroughput() {
        guard !busy, !destructiveState else { return }
        calibration.recordThroughput()
    }

    func applyRecommendation() async {
        guard canApplyRecommendation, let recommendation = calibration.recommendation else { return }
        pendingAdaptive = nil
        if let selected = recommendation.mode.profile {
            await prepareControl(.adaptive(selected, recommended: true))
            return
        }

        guard await confirmSystemAutomatic() else { return }
        defaults.set(true, forKey: Self.startupAutomaticKey)
        recommendedProfile = nil
        defaults.removeObject(forKey: "recommendedProfile")
        message = "已应用校准推荐：系统自动"
    }

    func selectSystemAutomatic() async {
        guard !busy, !isAsleep, await confirmSystemAutomatic() else { return }
        defaults.set(true, forKey: Self.startupAutomaticKey)
    }

    private func confirmSystemAutomatic() async -> Bool {
        pendingAdaptive = nil
        let needsHelper = daemon.status == .enabled || session || isAdaptiveActive || destructiveState
        if !needsHelper {
            let revision = generation
            controlBusy = true
            let mode = await reader.readFanMode()
            guard revision == generation else { return false }
            controlBusy = false
            guard FanReading.isAutomaticMode(mode) else {
                message = "尚未确认风扇处于系统自动。"
                return false
            }
        }
        return await stopControl(requireConfirmation: needsHelper)
    }

    func activatePendingAdaptiveIfReady() async {
        guard let pending = pendingAdaptive, approval == .enabled, canRequestControl, !isAsleep,
              calibration.stage != .running, !isAdaptiveActive,
              uptime() >= pending.retryAt, let fan = automaticControlFan,
              pending.wait != .probe || fan.canRunProbe,
              pending.wait != .stableReadings || pending.hasStableReadings else { return }

        pendingAdaptive = nil
        let recommended = pending.recommendedProfile
        await prepareControl(.adaptive(recommended ?? profile, recommended: recommended != nil), retrying: pending)
    }

    private var automaticControlFan: FanReading? {
        guard let sample, sample.controlTemperature != nil, let fan = sample.fan,
              fan.isAutomaticMode, fan.target != nil, fan.bounds != nil,
              sample.thermalState == .nominal || sample.thermalState == .fair else { return nil }
        return fan
    }

    @discardableResult
    private func deferAdaptive(_ purpose: ProbePurpose, until wait: AdaptiveWait, message: String) -> Bool {
        guard case .adaptive(let selected, let recommended) = purpose else { return false }
        pendingAdaptive = PendingAdaptive(recommendedProfile: recommended ? selected : nil, wait: wait)
        self.message = message
        return true
    }

    private func prepareControl(_ purpose: ProbePurpose, retrying pending: PendingAdaptive? = nil) async {
        guard canRequestControl, !isAsleep, status.phase != .probing, calibration.stage != .running else { return }
        if controllerDetected {
            message = Self.controllerPrompt
            return
        }
        if sample?.fan?.mode == 1 && status.phase != .controlling {
            message = Self.externalManualPrompt
            return
        }
        approval = daemon.status
        if approval != .enabled {
            if let pending {
                pendingAdaptive = pending
                return
            }
            if approval != .requiresApproval {
                do {
                    try daemon.register()
                } catch {
                    // macOS may register the pending request and return EPERM until approval.
                    refreshApproval()
                    if approval != .requiresApproval && approval != .enabled {
                        message = "无法注册风扇辅助进程：\(error.localizedDescription)"
                        return
                    }
                }
                refreshApproval()
            }
            if approval != .enabled {
                message = Self.approvalPrompt
                deferAdaptive(purpose, until: .approval, message: Self.approvalPrompt)
                return
            }
        }
        controlBusy = true
        generation += 1
        let revision = generation
        let windowRevision = calibrationWindowRevision
        let current = await helper.request(.status)
        guard revision == generation else { return }
        if case .calibration = purpose, calibrationWindowRevision != windowRevision {
            controlBusy = false
            return
        }
        guard let current else {
            controlBusy = false
            if session || isAdaptiveActive {
                status = HelperStatus(.recovery, "辅助进程连接中断，正在等待确认系统恢复。")
                message = status.message
                session = true
            } else {
                message = "暂时无法连接风扇辅助进程，请稍后重试。"
                if var pending, pending.retryCount < Self.adaptiveRetryDelays.count {
                    pending.retryAt = uptime() + Self.adaptiveRetryDelays[pending.retryCount]
                    pending.retryCount += 1
                    pendingAdaptive = pending
                }
            }
            return
        }
        if current.phase == .recovery {
            status = current
            message = current.message
            session = true
            controlBusy = false
            return
        }
        if current.verified {
            status = current
            controlBusy = false
            await completePreparation(purpose)
            return
        }
        if automaticControlFan?.canRunProbe != true &&
            deferAdaptive(purpose, until: .probe, message: Self.waitingForProbePrompt) {
            controlBusy = false
            return
        }
        let candidate: Profile = if case .adaptive(let selected, _) = purpose { selected } else { profile }
        afterProbe = purpose
        controlWritePending = true
        let response = await helper.request(.probe, profile: candidate)
        guard revision == generation else { return }
        controlWritePending = false
        controlBusy = false
        status = response ?? HelperStatus(.recovery, "无法确认风扇自检状态，请重试确认系统自动。")
        message = status.message
        session = status.phase == .probing || status.phase == .recovery
        afterProbe = session ? purpose : nil
        if response == nil, case .adaptive = purpose { adaptiveToResume = purpose }
        if response?.probeConditionsPending == true {
            deferAdaptive(purpose, until: .probe, message: Self.waitingForProbePrompt)
        }
    }

    private func completePreparation(_ purpose: ProbePurpose) async {
        switch purpose {
        case .adaptive(let selected, let recommended):
            guard await startSession(selected, retrying: purpose) else { return }
            defaults.set(false, forKey: Self.startupAutomaticKey)
            if recommended {
                saveProfile(selected)
                recommendedProfile = selected
                defaults.set(selected.rawValue, forKey: "recommendedProfile")
                message = "已应用校准推荐：\(selected.name)"
            }
        case .calibration:
            message = "风扇自检已通过，可以开始校准。"
        }
    }

    private func startSession(_ selected: Profile, retrying purpose: ProbePurpose? = nil) async -> Bool {
        guard !busy else { return false }
        controlBusy = true
        generation += 1
        let revision = generation
        controlWritePending = true
        let next = await helper.request(.start, profile: selected)
        guard revision == generation else { return false }
        controlWritePending = false
        controlBusy = false
        if next == nil { adaptiveToResume = purpose }
        status = next ?? HelperStatus(.recovery, "无法确认风扇是否启动控制，请重试确认系统自动。")
        message = status.message
        let accepted = status.phase.isAdaptiveControl
        session = accepted || status.phase == .recovery
        if let purpose, status.adaptiveConditionsPending == true {
            deferAdaptive(purpose, until: .stableReadings, message: "\(status.message) \(Self.waitingForReadingsPrompt)")
        }
        return accepted
    }

    func poll() async {
        guard !isAsleep else { return }
        let revision = generation
        let epoch = visibleMonitors.isEmpty ? nil : usageEpoch
        let checkedSession = session && !busy
        let snapshot = checkedSession ? await refreshSession() : nil
        guard !isAsleep, generation == revision else { return }

        let reading: Telemetry
        let percent: Int?
        let sampledAt: TimeInterval
        if let snapshot, (0...3).contains(uptime() - snapshot.sampledAt),
           lastDataUptime.map({ snapshot.sampledAt > $0 }) ?? true {
            reading = snapshot.telemetry
            sampledAt = snapshot.sampledAt
            percent = await reader.readCPUUsage(epoch: epoch)
        } else {
            (reading, percent) = await reader.readForMonitor(usageEpoch: epoch)
            sampledAt = uptime()
        }
        guard !isAsleep, generation == revision else { return }
        if epoch == usageEpoch && percent != cpuUsagePercent { cpuUsagePercent = percent }
        await processSample(reading, now: sampledAt, refreshControl: !checkedSession)
        await activatePendingAdaptiveIfReady()
    }

    private func wakeMonitor() {
        pollRevision &+= 1
        monitorSleep?.cancel()
    }

    private func resetCPUUsage() {
        usageEpoch &+= 1
        if cpuUsagePercent != nil { cpuUsagePercent = nil }
    }

    func processSample(_ reading: Telemetry, now: TimeInterval, refreshControl: Bool = true) async {
        sample = reading
        let gap = lastDataUptime.map { now - $0 }
        let hottestCPU = reading.cpuSensors.hottest
        smoothedMenuTemperature = hottestCPU.map { raw in
            guard let previous = smoothedMenuTemperature, let gap, (0...6).contains(gap),
                  raw < ControlPolicy.emergencyTemperature else { return raw }
            return previous + (raw - previous) * (1 - exp(-gap / 5))
        }
        let temperature = smoothedMenuTemperature.flatMap { Int(exactly: $0.rounded()) }
        let menuReading = MenuBarReading(temperature: temperature,
                                        rpm: reading.fan.flatMap { Int(exactly: $0.actual.rounded()) },
                                        fanMode: reading.fan?.mode,
                                        temperatureBand: temperature == nil ? nil : hottestCPU.map(TemperatureBand.init(celsius:)),
                                        temperatureIsPartial: reading.cpuSensors.isPartial)
        if menuReading != menuBarReading { menuBarReading = menuReading }
        let tier = FanSpeedTier.update(fanSpeedTier, with: reading.fan)
        if tier != fanSpeedTier { fanSpeedTier = tier }
        if reading.fan?.isAutomaticMode == true && message == Self.externalManualPrompt {
            message = ""
        }
        lastDataUptime = now
        if let gap, gap > 6, calibration.stage == .running {
            calibration.retryCurrentRound("采样中断，可待温度回落后重测本轮。")
            await stopControl()
        }
        let before = reading.date.addingTimeInterval(-1800)
        if needsHistoryBreak {
            if !history.isEmpty { historyBreaks.insert(reading.date) }
            needsHistoryBreak = false
        }
        history.append(reading)
        if let first = history.first, first.date < before {
            history.removeAll { $0.date < before }
        }
        if history.count > 905 { history.removeFirst(history.count - 905) }
        if !historyBreaks.isEmpty, let oldest = history.first?.date {
            historyBreaks = historyBreaks.filter { $0 >= oldest }
        }
        historyRevision &+= 1
        if approval != .enabled && now - lastApprovalCheck >= 10 { refreshApproval() }
        let revision = generation
        if refreshControl && session && !busy { _ = await refreshSession() }
        guard !isAsleep, generation == revision else { return }
        if pendingAdaptive?.wait == .stableReadings {
            let belowEmergency = reading.controlTemperature.map { $0 < ControlPolicy.emergencyTemperature } == true
            pendingAdaptive?.observeReadiness(automaticControlFan != nil && belowEmergency, now: now)
        }
        if !busy, calibration.stage == .running {
            let completed = calibration.sample(reading, now: now, controlPhase: status.phase)
            if calibration.stage != .running {
                let restored = await stopControl()
                if completed && !restored && calibration.stage == .enteringResult {
                    calibration.retryCurrentRound("未能确认风扇已交还系统，本轮需在恢复后重测。")
                }
            }
        }
        calibration.observeCooldown(reading, now: now)
    }

    private func refreshSession() async -> ControlSnapshot? {
        let revision = generation
        let next = await helper.request(.status)
        guard revision == generation else { return nil }
        let wasRecovering = destructiveState
        let wasAdaptive = status.phase.isAdaptiveControl && calibration.stage != .running
        let probeIntent: ProbePurpose? = if case .adaptive = afterProbe { afterProbe } else { nil }
        let adaptive = adaptiveToResume ?? (wasAdaptive ? .adaptive(profile) : probeIntent)
        // Loss of the session is resolved only by a fresh automatic-mode readback.
        if wasRecovering, let next, next.phase != .recovery,
           !((next.phase == .automatic || next.phase == .blocked) && next.automaticConfirmed == true) { return nil }
        if let adaptive, next == nil ||
            (next?.adaptiveConditionsPending == true && next?.automaticConfirmed != true) {
            adaptiveToResume = adaptive
            status = HelperStatus(.recovery, "正在等待辅助进程确认风扇已恢复系统自动。")
            message = status.message
            return nil
        }
        let previousMessage = status.message
        status = next ?? HelperStatus(.recovery, "辅助进程连接中断，正在等待确认系统恢复。")
        if wasRecovering || (status.message != previousMessage && (!status.message.isEmpty || message == previousMessage)) {
            message = status.message
        }
        if isAdaptiveActive || destructiveState { return status.snapshot }
        session = false
        let purpose = afterProbe
        afterProbe = nil
        if let purpose, status.probeConditionsPending == true,
           deferAdaptive(purpose, until: .probe, message: Self.waitingForProbePrompt) { return nil }
        if let adaptive, status.automaticConfirmed == true,
            (status.adaptiveConditionsPending == true || (wasRecovering && status.phase == .automatic)) {
            deferAdaptive(adaptive, until: .stableReadings,
                          message: [status.message, Self.waitingForReadingsPrompt].filter { !$0.isEmpty }.joined(separator: " "))
        }
        adaptiveToResume = nil
        if !wasRecovering && status.verified && status.phase == .automatic, let purpose {
            await completePreparation(purpose)
        }
        return nil
    }
}

@MainActor
protocol HelperRegistration {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() async throws
}

extension SMAppService: HelperRegistration {}

protocol PilotTelemetryReader: Sendable {
    func read() async -> Telemetry
    func readForMonitor(usageEpoch: UInt64?) async -> (reading: Telemetry, cpuPercent: Int?)
    func readCPUUsage(epoch: UInt64?) async -> Int?
    func readFanMode() async -> UInt8?
    func reopen() async
}

extension TelemetryReader: PilotTelemetryReader {}
