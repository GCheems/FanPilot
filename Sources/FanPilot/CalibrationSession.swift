import FanPilotCore
import Foundation
import Observation

@Observable @MainActor
final class CalibrationSession {
    enum Stage {
        case ready, running, enteringResult, summary, cancelled
    }

    enum Scope: String, CaseIterable, Identifiable {
        case quick, complete

        var id: Self { self }
        var label: String { self == .quick ? "快速 · 3 轮" : "完整 · 4 轮" }
    }

    private(set) var scope: Scope = .quick
    private(set) var repeatingMode: CalibrationMode?
    private(set) var stage: Stage = .ready
    private(set) var mode: CalibrationMode = .system
    private(set) var results: [TrialResult] = []
    private(set) var elapsed: TimeInterval = 0
    private(set) var error: String?
    private(set) var baselineStartTemperature: Double?
    private(set) var cooldownRemaining: TimeInterval?
    private(set) var validSampleCount: Int = 0
    var throughput: Double?
    var unitName: String = ""

    private var temperatures: [Double] = []
    private var gpuTemperatures: [Double] = []
    private var speeds: [Double] = []
    private var startedAt: TimeInterval = 0
    private var boundaryStart: TimeInterval?
    private var lastCooldownReadingAt: TimeInterval?

    var recommendation: TrialResult? { TrialResult.recommendation(from: results) }
    var progress: Double { min(1, elapsed / 360) }
    var warmupProgress: Double { min(1, elapsed / 180) }
    var measureProgress: Double { max(0, min(1, (elapsed - 180) / 180)) }
    var isWarmupPhase: Bool { stage == .running && elapsed < 180 }
    var cooldownTargetTemperature: Double? { baselineStartTemperature.map { $0 + 3 } }
    var hasProgress: Bool { stage == .running || stage == .enteringResult || !results.isEmpty }
    var totalRounds: Int { scope == .quick ? 3 : 4 }
    var nearLimitModes: [CalibrationMode] {
        guard let baseline = results.first else { return [] }
        return results.filter { $0.isNearLimit(relativeTo: baseline) }.map(\.mode)
    }

    var roundIndex: Int {
        stage == .summary ? totalRounds + 1 : min(totalRounds, results.count + 1)
    }

    func selectScope(_ next: Scope) {
        guard stage == .ready, !hasProgress else { return }
        scope = next
    }

    func reset() {
        stage = .ready
        mode = .system
        repeatingMode = nil
        results = []
        error = nil
        elapsed = 0
        baselineStartTemperature = nil
        resetCooldown()
        unitName = ""
        clearRound()
    }

    func begin(_ sample: Telemetry, now: TimeInterval) -> Bool {
        guard stage == .ready else { return false }
        guard let temperature = sample.controlTemperature,
              let fan = sample.fan, fan.isAutomaticMode,
              sample.thermalState == .nominal || sample.thermalState == .fair else {
            resetCooldown()
            error = "等待读数有效且风扇处于系统自动模式。"
            return false
        }
        if let baselineStartTemperature {
            guard temperature <= baselineStartTemperature + 3 else {
                resetCooldown()
                error = "请先暂停负载，等待 CPU 和 GPU 恢复到基线起始温度附近。"
                return false
            }
            observeCooldown(sample, now: now)
            guard cooldownRemaining == 0 else {
                error = "温度已接近基线，需连续稳定 30 秒。"
                return false
            }
        } else {
            baselineStartTemperature = temperature
        }
        error = nil
        resetCooldown()
        clearRound()
        startedAt = now
        stage = .running
        return true
    }

    func observeCooldown(_ sample: Telemetry, now: TimeInterval) {
        guard stage == .ready, !results.isEmpty, let target = cooldownTargetTemperature,
              let temperature = sample.controlTemperature, temperature <= target,
              sample.fan?.isAutomaticMode == true,
              sample.thermalState == .nominal || sample.thermalState == .fair else {
            resetCooldown()
            return
        }
        let gap = lastCooldownReadingAt.map { now - $0 }
        if let gap, gap < 0 || gap > 6 { resetCooldown() }
        let start = boundaryStart ?? now
        boundaryStart = start
        lastCooldownReadingAt = now
        cooldownRemaining = max(0, 30 - (now - start))
    }

    func resetCooldown() {
        boundaryStart = nil
        lastCooldownReadingAt = nil
        cooldownRemaining = nil
    }

    func prepareRetest(_ selected: CalibrationMode) {
        guard stage == .summary, results.contains(where: { $0.mode == selected }) else { return }
        repeatingMode = selected
        mode = selected
        stage = .ready
        error = nil
        resetCooldown()
    }

    func cancelRetest() {
        guard repeatingMode != nil, stage == .ready else { return }
        repeatingMode = nil
        stage = .summary
        error = nil
        resetCooldown()
    }

    func sample(_ sample: Telemetry, now: TimeInterval, controlPhase: ControlPhase) -> Bool {
        guard stage == .running else { return false }
        guard (sample.thermalState == .nominal || sample.thermalState == .fair),
              (sample.highestObservedTemperature ?? 0) < ControlPolicy.emergencyTemperature else {
            retryCurrentRound("达到温度或热压力保护条件，本轮已中止。冷却后可重测本轮。")
            return false
        }
        if mode == .system {
            guard sample.fan?.isAutomaticMode == true else {
                let reason = sample.fan?.mode == 1
                    ? "其他控制器接管了风扇，无法记录系统自动基线。"
                    : "无法确认风扇处于系统自动模式，请在读数恢复后重测基线。"
                retryCurrentRound(reason)
                return false
            }
        } else if !controlPhase.isAdaptiveControl {
            retryCurrentRound("无法确认本轮的自适应控制仍在运行，请在风扇恢复后重测。")
            return false
        }
        elapsed = min(360, max(0, now - startedAt))
        if elapsed >= 180, let temperature = sample.cpu, let gpu = sample.gpu, let speed = sample.fan?.actual {
            temperatures.append(temperature)
            gpuTemperatures.append(gpu)
            speeds.append(speed)
            validSampleCount = temperatures.count
        }
        if elapsed >= 360 {
            stage = .enteringResult
            return true
        }
        return false
    }

    func recordThroughput() {
        guard stage == .enteringResult, let throughput, throughput.isFinite, throughput > 0 else {
            error = "请输入大于 0 的本轮完成量，所有轮次请使用同一单位。"
            return
        }
        guard let trial = TrialResult(mode: mode, temperatures: temperatures, speeds: speeds,
                                      throughput: throughput, gpuTemperatures: gpuTemperatures) else {
            error = "有效采样点不足，请在读数稳定后重测本轮。"
            stage = .ready
            resetCooldown()
            if results.isEmpty { baselineStartTemperature = nil }
            clearRound()
            return
        }
        error = nil
        resetCooldown()
        if repeatingMode != nil, let index = results.firstIndex(where: { $0.mode == trial.mode }) {
            results[index] = trial
            repeatingMode = nil
            stage = .summary
            clearRound()
            return
        }
        results.append(trial)
        switch mode {
        case .system:
            mode = .balanced
            stage = .ready
        case .balanced:
            mode = scope == .complete ? .quieter : CalibrationMode.followUp(baseline: results[0], balanced: trial)
            stage = .ready
        case .quieter where scope == .complete:
            mode = .cooler
            stage = .ready
        case .quieter, .cooler:
            stage = .summary
        }
        clearRound()
    }

    func retryCurrentRound(_ reason: String? = nil) {
        guard stage == .running || stage == .enteringResult else { return }
        stage = .ready
        error = reason
        resetCooldown()
        if results.isEmpty { baselineStartTemperature = nil }
        clearRound()
    }

    func cancel(_ reason: String? = nil) {
        reset()
        stage = .cancelled
        error = reason
    }

    private func clearRound() {
        temperatures = []
        gpuTemperatures = []
        speeds = []
        validSampleCount = 0
        throughput = nil
        elapsed = 0
    }
}
