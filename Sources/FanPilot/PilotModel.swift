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

    private(set) var sample: Telemetry?
    private(set) var history: [Telemetry] = []
    private(set) var status = HelperStatus(.automatic)
    private(set) var approval = SMAppService.Status.notRegistered
    private(set) var busy = false
    private(set) var message = ""
    private(set) var profile = Profile.balanced
    private(set) var recommendedProfile: Profile?
    var menuBarDisplay: MenuBarDisplay = .temperature {
        didSet {
            UserDefaults.standard.set(menuBarDisplay.rawValue, forKey: "menuBarDisplay")
        }
    }
    let calibration = CalibrationSession()

    @ObservationIgnored private let reader = TelemetryReader()
    @ObservationIgnored private let helper = HelperClient()
    @ObservationIgnored private let daemon = SMAppService.daemon(plistName: HelperTrust.daemonPlist)
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var session = false
    @ObservationIgnored private var afterProbe: ProbePurpose?
    @ObservationIgnored private var sleepObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var quitObserver: NSObjectProtocol?
    @ObservationIgnored private var activeObserver: NSObjectProtocol?
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var lastDataUptime: TimeInterval?
    @ObservationIgnored private var lastApprovalCheck: TimeInterval = -.infinity

    private enum ProbePurpose { case adaptive, calibration }

    init() {
        let defaults = UserDefaults.standard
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

    var controllerDetected: Bool {
        NSWorkspace.shared.runningApplications.contains { app in
            let id = app.bundleIdentifier?.lowercased() ?? ""
            let name = app.localizedName?.lowercased() ?? ""
            return id.hasPrefix("com.crystalidea.macsfancontrol") ||
                ["macs fan control", "tg pro", "macfan", "fanctl", "fan control"].contains(name)
        }
    }

    var hardwareVerified: Bool { sample?.identity.verified == true }
    var canRequestControl: Bool { hardwareVerified && !busy && status.phase != .recovery }
    var destructiveState: Bool { status.phase == .recovery }
    var isAdaptiveActive: Bool {
        status.phase == .armed || status.phase == .controlling || status.phase == .probing
    }

    var activeMessage: String {
        message.isEmpty ? status.message : message
    }

    var modeText: String {
        switch status.phase {
        case .probing: "风扇自检"
        case .armed: "自适应 · 待命"
        case .controlling: "自适应 · 调速中"
        case .recovery: "需要确认系统接管"
        case .automatic, .blocked:
            switch sample?.fan?.mode {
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
            Task { @MainActor in
                guard let self else { return }
                self.isAsleep = true
                if self.calibration.stage == .running {
                    self.calibration.retryCurrentRound("睡眠已中断本轮采样，可冷却后重测本轮。")
                }
                await self.stopControl()
            }
        }
        wakeObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                await self.reader.reopen()
                self.lastDataUptime = nil
                self.isAsleep = false
            }
        }
        quitObserver = workspaceCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if !self.controllerDetected &&
                    (self.status.phase == .blocked || self.message == Self.controllerPrompt) {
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
                let start = ProcessInfo.processInfo.systemUptime
                await self?.poll()
                let elapsed = ProcessInfo.processInfo.systemUptime - start
                try? await Task.sleep(for: .seconds(max(0.1, 2 - elapsed)))
            }
        }
    }

    func refreshApproval() {
        let previous = approval
        approval = daemon.status
        lastApprovalCheck = ProcessInfo.processInfo.systemUptime
        if approval == .enabled && (previous == .requiresApproval || message == Self.approvalPrompt) {
            message = "后台授权已生效，现在可以启用自适应调速。"
        }
    }

    func dismissMessage() {
        guard !destructiveState else { return }
        message = ""
    }

    func selectProfile(_ next: Profile) async {
        guard calibration.stage != .running else { return }
        profile = next
        UserDefaults.standard.set(next.rawValue, forKey: "selectedProfile")
        if status.phase == .armed || status.phase == .controlling {
            _ = await startSession(next)
        }
    }

    func enableAdaptive() async { await prepareControl(.adaptive) }
    func prepareCalibration() async { await prepareControl(.calibration) }

    func openApprovalSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    func unregisterHelper() async {
        guard calibration.stage != .running, !busy else { return }
        await stopControl()
        guard status.phase != .recovery else { return }
        do {
            try await daemon.unregister()
            refreshApproval()
            message = "已移除 FanPilot 后台授权。"
        } catch {
            message = "无法移除后台授权：\(error.localizedDescription)"
        }
    }

    func stopControl() async {
        generation += 1
        let revision = generation
        afterProbe = nil
        busy = true
        let needsReply = session || status.phase == .recovery || status.phase == .probing ||
            status.phase == .armed || status.phase == .controlling
        if needsReply {
            let reply = await helper.request(.stop)
            guard generation == revision else { return }
            status = reply ?? HelperStatus(.recovery, "辅助进程暂时无法确认风扇恢复。")
            message = status.message
        } else {
            status = HelperStatus(.automatic)
            message = ""
        }
        session = status.phase == .recovery
        if !session { helper.close() }
        busy = false
    }

    func prepareToQuit() async {
        if calibration.stage == .running { calibration.cancel() }
        await stopControl()
        helper.close()
    }

    func resetCalibration() {
        guard calibration.stage != .running else { return }
        calibration.reset()
    }

    func beginTrial() async {
        guard !busy, hardwareVerified else { return }
        let mode = calibration.mode
        if mode == .system && (session || status.phase == .recovery) {
            await stopControl()
        }
        guard status.phase != .recovery else { return }
        let reading = await reader.read()
        if mode != .system, !status.verified {
            message = "请运行风扇自检，再开始本轮校准。"
            return
        }
        guard !controllerDetected else {
            message = Self.controllerPrompt
            return
        }
        guard calibration.begin(reading, now: ProcessInfo.processInfo.systemUptime) else { return }
        if let testProfile = mode.profile {
            let accepted = await startSession(testProfile)
            if !accepted {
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

    func applyRecommendation() async {
        guard let recommendation = calibration.recommendation else { return }
        if let selected = recommendation.mode.profile {
            profile = selected
            recommendedProfile = selected
            UserDefaults.standard.set(selected.rawValue, forKey: "selectedProfile")
            UserDefaults.standard.set(selected.rawValue, forKey: "recommendedProfile")
            await prepareControl(.adaptive)
            if status.phase == .armed || status.phase == .controlling {
                message = "已应用校准推荐：\(selected.name)"
            }
        } else {
            recommendedProfile = nil
            UserDefaults.standard.removeObject(forKey: "recommendedProfile")
            await stopControl()
            if status.phase != .recovery { message = "已应用校准推荐：系统自动" }
        }
    }

    private func prepareControl(_ purpose: ProbePurpose) async {
        guard canRequestControl else { return }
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
                return
            }
        }
        busy = true
        generation += 1
        let revision = generation
        let current = await helper.request(.status)
        guard revision == generation else { return }
        if let current, current.verified, current.phase != .recovery {
            status = current
            busy = false
            if purpose == .adaptive { _ = await startSession(profile) }
            else { message = "风扇自检已通过，可以开始校准。" }
            return
        }
        let response = await helper.request(.probe, profile: profile)
        guard revision == generation else { return }
        busy = false
        status = response ?? HelperStatus(.blocked, "无法连接风扇辅助进程。请核对系统授权和应用签名。")
        message = status.message
        session = status.phase == .probing || status.phase == .recovery
        afterProbe = status.phase == .probing ? purpose : nil
    }

    private func startSession(_ selected: Profile) async -> Bool {
        guard !busy else { return false }
        busy = true
        generation += 1
        let revision = generation
        let next = await helper.request(.start, profile: selected)
        guard revision == generation else { return false }
        busy = false
        status = next ?? HelperStatus(.blocked, "无法启动风扇控制。")
        message = status.message
        let accepted = status.phase == .armed || status.phase == .controlling
        session = accepted || status.phase == .recovery
        return accepted
    }

    private func poll() async {
        guard !isAsleep else { return }
        let reading = await reader.read()
        guard !isAsleep else { return }
        sample = reading
        if reading.fan?.isAutomaticMode == true && message == Self.externalManualPrompt {
            message = ""
        }
        let now = ProcessInfo.processInfo.systemUptime
        if let lastDataUptime, now - lastDataUptime > 6,
           calibration.stage == .running {
            calibration.retryCurrentRound("采样中断，可待温度回落后重测本轮。")
            await stopControl()
        }
        lastDataUptime = now
        let before = reading.date.addingTimeInterval(-1800)
        history.append(reading)
        if let first = history.first, first.date < before {
            history.removeAll { $0.date < before }
        }
        if history.count > 905 { history.removeFirst(history.count - 905) }
        if approval != .enabled && now - lastApprovalCheck >= 10 { refreshApproval() }
        if session && !busy { await refreshSession() }
        if calibration.stage == .running &&
            (reading.thermalState != .nominal && reading.thermalState != .fair || (reading.controlTemperature ?? 0) >= 97) {
            calibration.retryCurrentRound("达到温度或热压力保护条件，本轮已中止。冷却后可重测本轮。")
            await stopControl()
        }
        if calibration.stage == .running, calibration.mode == .system,
           reading.fan?.mode == 1 {
            calibration.retryCurrentRound("其他控制器接管风扇，无法记录系统自动基线。")
            await stopControl()
        }
        if calibration.sample(reading, now: now) { await stopControl() }
        calibration.observeCooldown(reading, now: now)
    }

    private func refreshSession() async {
        let revision = generation
        let next = await helper.request(.status)
        guard revision == generation else { return }
        status = next ?? HelperStatus(.recovery, "辅助进程连接中断，正在等待确认系统恢复。")
        if !status.message.isEmpty { message = status.message }
        if status.phase == .probing || status.phase == .armed ||
            status.phase == .controlling || status.phase == .recovery { return }
        session = false
        let purpose = afterProbe
        afterProbe = nil
        if status.verified && status.phase == .automatic, let purpose {
            if purpose == .adaptive { _ = await startSession(profile) }
            else { message = "风扇自检通过，可以开始校准。" }
        } else if calibration.stage == .running && calibration.mode != .system {
            calibration.retryCurrentRound(message.isEmpty ? "风扇控制已中断，可重测本轮。" : message)
        }
    }
}
