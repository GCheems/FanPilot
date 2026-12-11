import Darwin
import FanPilotCore
import Foundation
import OSLog

final class FanService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.fanpilot.local.hardware")
    private let hardware: any FanHardware
    private let journal: any FanRecoveryJournal
    private let consoleUser: @Sendable () -> uid_t?
    private let uptime: @Sendable () -> TimeInterval
    private let logger = Logger(subsystem: "com.fanpilot.local", category: "fan")
    private var clock: DispatchSourceTimer?
    private var ownership: FanOwnership?
    private var policy = ControlPolicy()
    private var lastTelemetry: (reading: Telemetry, sampledAt: TimeInterval)?
    private var owner: UUID?
    private var ownerUID: uid_t?
    private var lastHeartbeat: TimeInterval = 0
    private var phase: ControlPhase = .automatic
    private var message = ""
    private var temperatureWarning: String?
    private var profile = Profile.balanced
    private var verified = false
    private var powerReady = false
    private var journalReady = false
    private var sleeping = false
    private struct TargetVerification {
        let deadline: TimeInterval
        let initialRPM: Double

        func canRaiseTarget(from goal: Double, to requested: Double, actual: Double) -> Bool {
            requested > goal && actual >= initialRPM + 100 && abs(actual - goal) < abs(initialRPM - goal)
        }
    }

    private var verification: TargetVerification?
    private var probeDeadline: TimeInterval?
    private var probeTarget: Double?
    private var probeConditionsPending = false
    private var adaptiveConditionsPending = false
    private var releaseAttempts = 0

    private var now: TimeInterval { uptime() }
    private var armedMessage: String { "正在监测，达到\(profile.name)曲线条件时升速" }

    init(
        hardware: any FanHardware = Hardware(), journal: any FanRecoveryJournal = RecoveryJournal(),
        consoleUser: @escaping @Sendable () -> uid_t? = { FanService.consoleUID },
        uptime: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.hardware = hardware
        self.journal = journal
        self.consoleUser = consoleUser
        self.uptime = uptime
    }

    func start(powerReady: Bool, automaticallyTick: Bool = true) {
        queue.sync {
            self.powerReady = powerReady
            guard hardware.identity.verified else {
                phase = .blocked
                message = "当前机型或系统版本仅支持监测"
                return
            }
            do {
                try loadJournal()
                if ownership != nil { try release() }
            } catch {
                reportRecoveryError(error)
            }

            guard automaticallyTick else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + 1, repeating: .seconds(2), leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.tickOnQueue() }
            clock = timer
            timer.resume()
        }
    }

    func tick() { queue.sync { tickOnQueue() } }

    func powerChanged(waking: Bool) {
        queue.sync {
            sleeping = !waking
            if waking {
                hardware.reopen()
                if ownership != nil { stop(message: "唤醒后核对系统自动状态") }
            } else {
                stop(message: "睡眠前已结束控制")
            }
        }
    }

    func shutdown() {
        queue.sync { stop(message: "辅助进程已退出") }
    }

    func disconnect(_ client: UUID) {
        queue.async { [self] in
            if owner == client { stop(message: "连接断开，控制已结束") }
        }
    }

    func handle(_ raw: String, profile rawProfile: String, client: UUID, uid: uid_t) -> HelperStatus {
        let receivedAt = ProcessInfo.processInfo.systemUptime
        return queue.sync {
            guard uid != 0, uid == consoleUser(),
                  let command = HelperCommand(rawValue: raw) else {
                return HelperStatus(.blocked, "当前会话未获得控制权限")
            }
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                let queued = startedAt - receivedAt
                let executed = ProcessInfo.processInfo.systemUptime - startedAt
                if queued >= 1 || executed >= 1 {
                    logger.notice("Request \(command.rawValue, privacy: .public) took \(queued, privacy: .public)s queued and \(executed, privacy: .public)s executing.")
                }
            }
            if let owner, owner != client {
                return HelperStatus(.blocked, "另一个 FanPilot 会话正在控制风扇")
            }
            if owner == client { lastHeartbeat = now }
            switch command {
            case .status:
                return status()
            case .stop:
                if phase == .recovery {
                    hardware.reopen()
                    if !journalReady {
                        do { try loadJournal(allowQuarantine: true) }
                        catch {
                            reportRecoveryError(error)
                            return status()
                        }
                    }
                }
                if ownership != nil || owner == client { stop() }
                guard phase != .recovery || ownership == nil else { return status() }
                guard FanReading.isAutomaticMode(hardware.fanMode()) else {
                    return HelperStatus(.recovery, "尚未确认系统自动。若有其他风扇工具在控制，请先用原工具切回系统自动。", verified: verified)
                }
                phase = .automatic
                message = ""
                probeConditionsPending = false
                adaptiveConditionsPending = false
                return HelperStatus(.automatic, message, verified: verified, automaticConfirmed: true)
            case .probe, .start:
                guard let candidate = Profile(rawValue: rawProfile) else {
                    return HelperStatus(.blocked, "未知的控制曲线")
                }
                return begin(command, profile: candidate, client: client, uid: uid)
            }
        }
    }

    private func loadJournal(allowQuarantine: Bool = false) throws {
        try journal.prepare()
        do {
            ownership = try journal.load()
        } catch RecoveryJournalError.corruptRecord
            where allowQuarantine && FanReading.isAutomaticMode(hardware.fanMode()) {
            try journal.quarantineCorruptRecord()
            ownership = nil
        }
        journalReady = true
    }

    private func reportRecoveryError(_ error: any Error) {
        phase = .recovery
        message = "无法核对上次控制状态：\(error.localizedDescription)"
    }

    static var consoleUID: uid_t? {
        var information = stat()
        guard stat("/dev/console", &information) == 0,
              information.st_uid >= 500 else { return nil }
        return information.st_uid
    }

    private func status() -> HelperStatus {
        let automaticConfirmed = (phase == .automatic || phase == .blocked) &&
            journalReady && owner == nil && ownership == nil &&
            FanReading.isAutomaticMode(hardware.fanMode())
        let snapshot = phase.isAdaptiveControl ? lastTelemetry.map {
            ControlSnapshot(telemetry: $0.reading, sampledAt: $0.sampledAt,
                            controlTemperature: policy.controlTemperature)
        } : nil
        return HelperStatus(phase, temperatureWarning ?? message, verified: verified, rpm: ownership?.lastTarget,
                            automaticConfirmed: automaticConfirmed, probeConditionsPending: probeConditionsPending ? true : nil,
                            adaptiveConditionsPending: adaptiveConditionsPending ? true : nil,
                            snapshot: snapshot)
    }

    private func begin(_ command: HelperCommand, profile: Profile, client: UUID, uid: uid_t) -> HelperStatus {
        guard journalReady, powerReady, !sleeping, phase != .recovery else {
            return HelperStatus(phase == .recovery ? .recovery : .blocked,
                                message.isEmpty ? "无法确认恢复或睡眠保护可用" : message)
        }
        if command == .start && !verified {
            return HelperStatus(.blocked, "需要重新运行风扇自检。", adaptiveConditionsPending: true)
        }
        if owner == client && command == .start && (phase == .armed || phase == .controlling) {
            self.profile = profile
            if phase == .armed {
                message = armedMessage
            }
            return status()
        }
        if ownership != nil {
            stop()
            guard phase == .automatic else { return status() }
        }
        let sample = hardware.telemetry()
        guard sample.thermalState == .nominal || sample.thermalState == .fair else {
            return waitForValidReadings(command, "系统热压力较高，请等待冷却。")
        }
        guard let raw = sample.controlTemperature else {
            let affected = incompleteTemperatureGroups(in: sample)
            return waitForValidReadings(command, "\(affected) 温度读数不完整，请等待读数恢复。")
        }
        guard let fan = sample.fan, fan.target != nil, fan.mode != nil,
              fan.minimum != nil, fan.maximum != nil else {
            return waitForValidReadings(command, "暂时无法读取风扇状态。")
        }
        guard hardware.verifyControlHardware(fan), fan.isAutomaticMode else {
            return HelperStatus(.blocked, "需要有效的风扇读数和系统自动风扇模式。", verified: verified)
        }
        if command == .probe && !fan.canRunProbe {
            return HelperStatus(.blocked, "请等待风扇转速回落后再自检", verified: verified,
                                probeConditionsPending: true)
        }
        probeConditionsPending = false
        adaptiveConditionsPending = false
        self.profile = profile
        owner = client
        ownerUID = uid
        lastHeartbeat = now
        policy = ControlPolicy(completeSampleAt: lastHeartbeat)
        if command == .start {
            lastTelemetry = (sample, lastHeartbeat)
            phase = .armed
            message = armedMessage
            return status()
        }
        verified = false
        do {
            let goal = max(1800, profile.rpm(at: raw) ?? 1800).rounded()
            try apply(goal, fan: fan)
            phase = .probing
            probeTarget = goal
            probeDeadline = now + max(10, min(16, 6 + abs(goal - fan.actual) / 350))
            message = "正在核对风扇自检"
        } catch {
            stop(message: String(describing: error), phase: .blocked)
        }
        return status()
    }

    private func waitForValidReadings(_ command: HelperCommand, _ detail: String) -> HelperStatus {
        HelperStatus(.blocked, detail, verified: verified,
                     probeConditionsPending: command == .probe ? true : nil,
                     adaptiveConditionsPending: command == .start ? true : nil)
    }

    private func tickOnQueue() {
        guard !sleeping else { return }
        if phase == .recovery, ownership != nil, releaseAttempts < 5 {
            releaseAttempts += 1
            hardware.reopen()
            stop(message: "已恢复系统自动", retry: true)
            return
        }
        guard owner != nil else { return }
        guard now - lastHeartbeat <= 6, consoleUser() == ownerUID else {
            stop(message: "会话已失效，已结束控制")
            return
        }
        let sample = hardware.telemetry()
        let sampledAt = now
        guard sample.thermalState == .nominal || sample.thermalState == .fair else {
            stop(message: "系统热压力较高，已结束控制", phase: .blocked,
                 probeConditionsPending: phase == .probing, adaptiveConditionsPending: phase.isAdaptiveControl)
            return
        }
        guard let fan = sample.fan, let bounds = fan.bounds, let target = fan.target, fan.mode != nil else {
            stop(message: "风扇读数暂时不可用，已结束控制", phase: .blocked,
                 probeConditionsPending: phase == .probing, adaptiveConditionsPending: phase.isAdaptiveControl)
            return
        }
        guard hardware.verifyControlHardware(fan) else {
            stop(message: "风扇硬件状态不符合当前控制条件，已结束控制", phase: .blocked)
            return
        }
        if let ownership, fan.mode != 1 || !ownership.matches(target) {
            stop(message: "系统或其他工具已改变风扇控制状态", phase: .blocked)
            return
        }
        if phase == .probing {
            checkProbe(sample, fan: fan)
            return
        }
        let adaptiveTemperature = sample.adaptiveTemperature
        if ownership != nil, adaptiveTemperature == nil,
           let hottest = sample.highestObservedTemperature, hottest >= ControlPolicy.emergencyTemperature {
            logger.warning("High temperature \(hottest, privacy: .public) °C with insufficient sensor coverage. Returning fan control to macOS.")
            stop(message: "热点温度达到保护阈值且读数不足，风扇已交还 macOS", phase: .blocked,
                 adaptiveConditionsPending: true)
            return
        }
        lastTelemetry = (sample, sampledAt)
        if let verification, let goal = ownership?.lastTarget {
            if abs(fan.actual - goal) <= max(180, goal * 0.10) {
                self.verification = nil
            } else if now >= verification.deadline {
                stop(message: "实测转速未跟随目标，已结束控制", phase: .blocked)
                return
            }
        }
        if ownership == nil && !fan.isAutomaticMode {
            stop(message: "系统或其他工具正在控制风扇", phase: .blocked)
            return
        }
        let affectedSensors = incompleteTemperatureGroups(in: sample)
        let isIncomplete = !affectedSensors.isEmpty
        if isIncomplete {
            let detail = adaptiveTemperature != nil ? "温度读数不完整" : "温度读数不足"
            let protection = ownership == nil ? "等待读数恢复" : "暂缓降速"
            temperatureWarning = "\(affectedSensors) \(detail)，\(protection)"
        } else {
            temperatureWarning = nil
        }
        let action = policy.evaluate(
            raw: adaptiveTemperature, isPartial: isIncomplete, pressure: sample.thermalState, now: sampledAt,
            profile: profile, bounds: bounds, systemRPM: max(fan.actual, target), commanded: ownership?.lastTarget
        )
        switch action {
        case .hold:
            break
        case .release:
            if isIncomplete {
                logger.notice("Adaptive control ended due to incomplete \(affectedSensors, privacy: .public) temperatures.")
                stop(message: "\(affectedSensors) 温度读数持续不完整，已结束控制", phase: .blocked,
                     adaptiveConditionsPending: true)
                return
            }
            let client = owner
            let uid = ownerUID
            stop(message: armedMessage)
            if phase == .automatic {
                owner = client
                ownerUID = uid
                phase = .armed
                policy = ControlPolicy(completeSampleAt: sampledAt)
            }
        case .set(let rpm):
            let emergency = (adaptiveTemperature ?? 0) >= ControlPolicy.emergencyTemperature
            if let verification, !emergency {
                guard let goal = ownership?.lastTarget,
                      verification.canRaiseTarget(from: goal, to: rpm, actual: fan.actual) else { return }
            }
            do {
                let previous = ownership?.lastTarget
                try apply(rpm, fan: fan)
                phase = .controlling
                message = ""
                let reason = if emergency { "high-temperature protection" }
                    else if previous == nil { "adaptive takeover" }
                    else if rpm > (previous ?? 0) { "warming" } else { "cooldown" }
                if let raw = adaptiveTemperature, let filtered = policy.controlTemperature {
                    logger.info("Fan target \(rpm, privacy: .public) RPM (\(reason, privacy: .public)); observed \(raw, privacy: .public) °C, control \(filtered, privacy: .public) °C, actual \(fan.actual, privacy: .public) RPM.")
                }
            } catch {
                stop(message: String(describing: error), phase: .blocked)
            }
        }
    }

    private func incompleteTemperatureGroups(in sample: Telemetry) -> String {
        let groups: [String?] = [sample.cpu == nil ? "CPU" : nil, sample.gpu == nil ? "GPU" : nil]
        return groups.compactMap { $0 }.joined(separator: " 和 ")
    }

    private func checkProbe(_ sample: Telemetry, fan: FanReading) {
        guard let temperature = sample.controlTemperature else {
            stop(message: "\(incompleteTemperatureGroups(in: sample)) 温度读数不完整，自检已停止",
                 phase: .blocked, probeConditionsPending: true)
            return
        }
        guard var goal = probeTarget, let deadline = probeDeadline else {
            stop(message: "风扇自检状态不可用", phase: .blocked)
            return
        }
        let raisedGoal = max(goal, profile.rpm(at: temperature) ?? goal).rounded()
        if raisedGoal > goal {
            do {
                try apply(raisedGoal, fan: fan)
                goal = raisedGoal
                probeTarget = goal
                probeDeadline = max(deadline, now + max(10, min(16, 6 + abs(goal - fan.actual) / 350)))
            } catch {
                stop(message: String(describing: error), phase: .blocked)
                return
            }
        }
        if abs(fan.actual - goal) <= max(170, goal * 0.1) {
            stop(message: "风扇自检通过，已恢复系统自动")
            verified = phase == .automatic
            if verified {
                logger.notice("Fan probe passed at \(fan.actual, privacy: .public) RPM and automatic mode was confirmed.")
            }
        } else if now >= (probeDeadline ?? deadline) {
            stop(message: "自检期间实际转速未跟随目标", phase: .blocked)
        }
    }

    private func apply(_ rpm: Double, fan: FanReading) throws {
        guard let target = fan.target, let bounds = fan.bounds else { throw ControlError.invalidState }
        let boundedRPM = bounds.clamp(rpm)
        let needsModeChange = ownership == nil
        if needsModeChange {
            guard fan.isAutomaticMode, boundedRPM > max(fan.actual, target), boundedRPM >= 1400 else {
                throw ControlError.invalidState
            }
        }
        var next = ownership ?? FanOwnership(initialTarget: target)
        next.pendingTarget = boundedRPM
        try journal.save(next)
        ownership = next

        if needsModeChange {
            try hardware.setMode(1)
            guard confirm({ hardware.fanMode() == 1 }) else { throw ControlError.modeReadback }
        }
        try hardware.setTarget(boundedRPM)
        guard confirm({ hardware.fanMode() == 1 && abs((hardware.fanTarget() ?? 0) - boundedRPM) <= 30 }) else {
            throw ControlError.targetReadback
        }
        next.pendingTarget = nil
        next.lastTarget = boundedRPM
        try journal.save(next)
        ownership = next
        let delta = abs(boundedRPM - fan.actual)
        let timeout = max(8.0, min(16.0, 6.0 + delta / 350.0))
        // Another target during verification requires fresh fan motion or an emergency.
        let deadline = max(verification?.deadline ?? 0, now + timeout)
        verification = TargetVerification(deadline: deadline, initialRPM: fan.actual)
        logger.info("Verified target \(boundedRPM, privacy: .public) RPM.")
    }

    private func stop(
        message: String = "", phase requestedPhase: ControlPhase = .automatic, retry: Bool = false,
        probeConditionsPending: Bool = false, adaptiveConditionsPending: Bool = false
    ) {
        owner = nil
        ownerUID = nil
        probeTarget = nil
        probeDeadline = nil
        self.probeConditionsPending = false
        self.adaptiveConditionsPending = false
        verification = nil
        policy = ControlPolicy()
        lastTelemetry = nil
        temperatureWarning = nil
        if !retry { releaseAttempts = 0 }
        guard journalReady else { return }
        do {
            try release()
            phase = requestedPhase
            self.message = message
            self.probeConditionsPending = probeConditionsPending
            self.adaptiveConditionsPending = adaptiveConditionsPending
        } catch {
            self.phase = .recovery
            self.message = "尚未确认系统自动。\(error)"
            verified = false
            logger.error("Failed to confirm automatic mode: \(String(describing: error), privacy: .public)")
        }
    }

    private func release() throws {
        guard let ownership else { return }
        let mode = hardware.fanMode()
        let target = mode == 1 ? hardware.fanTarget() : nil
        switch ownership.recovery(for: mode, target: target) {
        case .restoreAutomatic:
            try hardware.setMode(0)
        case .alreadyAutomatic:
            break
        case .conflictingTarget:
            throw ControlError.foreignTarget
        case .unreadable:
            throw ControlError.modeReadback
        }
        guard confirm({ FanReading.isAutomaticMode(hardware.fanMode()) }) else { throw ControlError.modeReadback }
        try journal.clear()
        self.ownership = nil
        logger.notice("Automatic fan control confirmed.")
    }

    private func confirm(_ predicate: () -> Bool) -> Bool {
        for index in 0...8 {
            if index > 0 { Thread.sleep(forTimeInterval: 0.10) }
            if predicate() { return true }
        }
        return false
    }
}

protocol FanHardware {
    var identity: HardwareIdentity { get }
    func reopen()
    func telemetry() -> Telemetry
    func fanMode() -> UInt8?
    func fanTarget() -> Double?
    func verifyControlHardware(_ reading: FanReading) -> Bool
    func setMode(_ mode: UInt8) throws
    func setTarget(_ rpm: Double) throws
}

extension Hardware: FanHardware {}

private enum ControlError: Error, CustomStringConvertible {
    case invalidState, modeReadback, targetReadback, foreignTarget

    var description: String {
        switch self {
        case .invalidState: "风扇硬件状态不符合当前控制条件"
        case .modeReadback: "风扇模式回读失败"
        case .targetReadback: "目标转速回读失败"
        case .foreignTarget: "风扇目标已由其他控制器更改"
        }
    }
}
