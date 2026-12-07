import FanPilotCore
import SwiftUI

struct CalibrationView: View {
    let model: PilotModel
    private var session: CalibrationSession { model.calibration }
    @State private var confirmAbortAll = false
    @FocusState private var throughputFocused: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                stepper
                liveTelemetryStrip
                stageCard
                if !session.results.isEmpty { resultsCard }
                errorBanners
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 34)
            .padding(.bottom, 24)
        }
        .frame(minWidth: 580, minHeight: 500)
        .background { WindowVisibilityReader(onChange: model.setCalibrationVisible) }
        .onDisappear {
            model.setCalibrationVisible(false)
            if session.stage == .running {
                Task {
                    await model.retryCalibrationRound("校准窗口已关闭，本轮采样已停止，已完成轮次已保留。")
                }
            }
        }
        .confirmationDialog(
            "放弃本次全部校准进度？",
            isPresented: $confirmAbortAll,
            titleVisibility: .visible
        ) {
            Button("放弃全部校准", role: .destructive) {
                Task { await model.cancelCalibration() }
            }
            Button("继续保留", role: .cancel) {}
        } message: {
            Text("这将清空已完成的 \(session.results.count) 轮采样记录，之后需要从系统自动基线重新开始。")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("本机校准")
                .font(.system(size: 26, weight: .bold, design: .rounded))
            Text("用同一项工作负载对比温度、完成量和实际转速。每轮采样 6 分钟。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            if session.stage == .ready, !session.hasProgress {
                Picker("校准范围", selection: Binding(get: { session.scope }, set: { session.selectScope($0) })) {
                    ForEach(CalibrationSession.Scope.allCases) { scope in
                        Text(scope.label).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .help("快速模式由均衡结果决定第三轮，完整模式会测系统自动和全部三档曲线。")
                .padding(.top, 5)
            }
        }
    }

    private var stepper: some View {
        let thirdLabel: String = {
            if session.results.count >= 2 {
                if let third = session.results.dropFirst(2).first {
                    return third.mode.name
                }
                return session.mode.name
            }
            return "自动对比档"
        }()

        let modes = session.scope == .complete ? ["静音", "狂暴"] : [thirdLabel]
        let titles = ["系统自动", "均衡"] + modes + ["对比推荐"]
        let items = titles.enumerated().map { index, title in
            let step = index + 1
            let completed = step <= session.results.count ||
                (step > session.totalRounds && session.stage == .summary && session.recommendation != nil)
            let isRetest = session.repeatingMode != nil && session.results.indices.contains(index) &&
                session.results[index].mode == session.repeatingMode
            return (step: step, title: title, completed: completed && !isRetest,
                    active: isRetest || (session.repeatingMode == nil && session.stage != .cancelled && step == session.roundIndex))
        }

        return HStack(spacing: 8) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .fill(
                                item.completed
                                    ? Color.primary
                                    : (item.active ? Color.primary.opacity(0.14) : Color.primary.opacity(0.06))
                            )
                            .frame(width: 24, height: 24)
                        if item.completed {
                            Image(systemName: "checkmark")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        } else {
                            Text("\(item.step)")
                                .font(.system(size: 11, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(item.active ? .primary : .secondary)
                        }
                    }
                    Text(item.title)
                        .font(.system(size: 12, weight: item.active || item.completed ? .semibold : .medium))
                        .foregroundStyle(item.active || item.completed ? .primary : .secondary)
                        .lineLimit(1)
                }
                if index < items.count - 1 {
                    Capsule()
                        .fill(item.completed ? Color.primary.opacity(0.35) : Color.primary.opacity(0.10))
                        .frame(height: 1.5)
                        .frame(maxWidth: .infinity)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 14)
        .pilotCard(cornerRadius: 20)
    }

    private var liveTelemetryStrip: some View {
        let cpu = model.sample?.cpuSensors
        let gpu = model.sample?.gpuSensors
        let rpm = model.sample?.fan?.actual

        return HStack(spacing: 16) {
            telemetryChip(
                label: temperatureLabel("CPU 温度", reading: cpu),
                value: cpu?.hottest.map { "\($0.formatted(.number.precision(.fractionLength(1)))) °C" } ?? "不可用",
                color: cpu?.hottest.map { PilotTheme.cpuTemperatureColor(TemperatureBand(celsius: $0)) } ?? .secondary
            )
            Divider().frame(height: 22).opacity(0.45)
            telemetryChip(
                label: temperatureLabel("GPU 热点", reading: gpu),
                value: gpu?.hottest.map { "\($0.formatted(.number.precision(.fractionLength(1)))) °C" } ?? "不可用",
                color: gpu?.hottest.map(PilotTheme.temperatureColor) ?? .secondary
            )
            Divider().frame(height: 22).opacity(0.45)
            telemetryChip(
                label: "实际转速",
                value: rpm.map { "\(Int($0.rounded()).formatted()) RPM" } ?? "不可用",
                color: .primary
            )
            Spacer()
            Text(model.modeText)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.85))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .glassEffect(.clear, in: .capsule)
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.65)
                        .allowsHitTesting(false)
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .pilotCard(cornerRadius: 18)
    }

    private func temperatureLabel(_ label: String, reading: TemperatureReading?) -> String {
        guard let reading, reading.isPartial else { return label }
        return "\(label) · \(reading.available)/\(reading.total)"
    }

    private func telemetryChip(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 13.5, weight: .semibold, design: .rounded))
                .foregroundStyle(color)
                .monospacedDigit()
        }
    }

    private var stageCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch session.stage {
            case .ready:
                readyStage
            case .running:
                runningStage
            case .enteringResult:
                throughputInput
            case .summary:
                summaryStage
            case .cancelled:
                cancelledStage
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22)
    }

    @ViewBuilder
    private var readyStage: some View {
        let needsProbe = session.mode.profile != nil && !model.status.verified
        let cooldownStatus = evaluateCooldownStatus()

        HStack(alignment: .firstTextBaseline) {
            Text(session.repeatingMode == nil ? "第 \(session.roundIndex) 轮 · \(session.mode.name)" : "复测 · \(session.mode.name)")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
            Spacer()
            if let profile = session.mode.profile {
                Text(profile.summary)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                Text("建立性能和温度基线")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
        }

        if session.results.isEmpty {
            Text("请保持机器处于空闲状态。点击「开始采样」后，立即运行你选定的固定工作负载，持续 6 分钟。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
        } else {
            Text("请暂停工作负载，等待机器回到基线起始温度附近并连续稳定 30 秒，再开始本轮采样。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            cooldownChecklist(cooldownStatus)
        }

        if model.status.phase == .probing {
            let actual = model.sample?.fan?.actual ?? 1000
            let goal = model.status.requestedRPM ?? 1800
            let progress = min(1, max(0, (actual - 1000) / max(1, goal - 1000)))
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Label("正在执行风扇自检 · 目标 \(Int(goal.rounded()).formatted()) RPM", systemImage: "gauge.with.dots.needle.67percent")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PilotTheme.warningAmber)
                    Spacer()
                    Text("\(Int(actual.rounded()).formatted()) RPM")
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                ProgressView(value: progress)
                    .tint(PilotTheme.warningAmber)
            }
            .padding(12)
            .background(PilotTheme.warningAmber.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }

        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if needsProbe {
                    Button("运行风扇自检") { Task { await model.prepareCalibration() } }
                        .buttonStyle(ClearGlassButtonStyle(prominent: true))
                        .font(.system(size: 13, weight: .semibold))
                        .disabled(!model.canRequestControl || model.status.phase == .probing)
                } else {
                    Button("开始采样") { Task { await model.beginTrial() } }
                        .buttonStyle(ClearGlassButtonStyle(prominent: true))
                        .font(.system(size: 13, weight: .semibold))
                        .disabled(model.busy || !cooldownStatus.allReady)
                }

                if session.repeatingMode != nil {
                    Button("取消复测") { session.cancelRetest() }
                        .buttonStyle(ClearGlassButtonStyle())
                        .font(.system(size: 13, weight: .medium))
                        .disabled(model.busy || model.status.phase == .probing)
                } else if !session.results.isEmpty {
                    Button("放弃校准") { confirmAbortAll = true }
                        .buttonStyle(ClearGlassButtonStyle())
                        .font(.system(size: 13, weight: .medium))
                }
            }
        }
    }

    private struct CooldownStatus {
        let autoModeOK: Bool
        let tempOK: Bool
        let stableOK: Bool
        let currentTemp: Double?
        let targetTemp: Double?
        let remainingSeconds: Double?

        var allReady: Bool { autoModeOK && tempOK && stableOK }
    }

    private func evaluateCooldownStatus() -> CooldownStatus {
        let autoModeOK = model.sample?.fan?.isAutomaticMode == true
        let current = model.sample?.controlTemperature
        guard !session.results.isEmpty, let target = session.cooldownTargetTemperature else {
            return CooldownStatus(
                autoModeOK: autoModeOK,
                tempOK: current != nil,
                stableOK: true,
                currentTemp: current,
                targetTemp: nil,
                remainingSeconds: nil
            )
        }
        let tempOK = current.map { $0 <= target } ?? false
        let remaining = session.cooldownRemaining
        let stableOK = tempOK && autoModeOK && remaining != nil && (remaining ?? 1) <= 0
        return CooldownStatus(
            autoModeOK: autoModeOK,
            tempOK: tempOK,
            stableOK: stableOK,
            currentTemp: current,
            targetTemp: target,
            remainingSeconds: remaining
        )
    }

    private func cooldownChecklist(_ status: CooldownStatus) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            checkRow(
                done: status.autoModeOK,
                title: "风扇处于系统自动模式",
                detail: status.autoModeOK ? "就绪" : "等待恢复系统自动"
            )
            checkRow(
                done: status.tempOK,
                title: "热点温度回落至基线附近",
                detail: {
                    if let current = status.currentTemp, let target = status.targetTemp {
                        return "当前 \(current.formatted(.number.precision(.fractionLength(1)))) °C · 目标 ≤ \(target.formatted(.number.precision(.fractionLength(1)))) °C"
                    }
                    return "等待温度读数"
                }()
            )
            checkRow(
                done: status.stableOK,
                title: "温度稳定维持 30 秒",
                detail: {
                    if status.stableOK { return "已稳定，可以开始" }
                    if let remaining = status.remainingSeconds, status.tempOK && status.autoModeOK {
                        return "稳定倒计时 \(Int(ceil(remaining))) 秒"
                    }
                    return "降温达标后自动开始计时"
                }()
            )

            if let remaining = status.remainingSeconds, !status.stableOK, status.tempOK && status.autoModeOK {
                ProgressView(value: min(1, max(0, (30 - remaining) / 30)))
                    .tint(.primary)
                    .padding(.top, 2)
            }
        }
        .padding(13)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func checkRow(done: Bool, title: String, detail: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: done ? "checkmark.circle.fill" : "clock")
                .font(.system(size: 12.5))
                .foregroundStyle(done ? PilotTheme.nominalGreen : .secondary)
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
            Spacer()
            Text(detail)
                .font(.system(size: 12, weight: .medium, design: .rounded))
                .foregroundStyle(done ? .primary : .secondary)
                .monospacedDigit()
        }
    }

    private var runningStage: some View {
        let remaining = max(0, Int(ceil(360 - session.elapsed)))

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("正在采样 · \(session.mode.name)")
                        .font(.system(size: 18, weight: .semibold, design: .rounded))
                    Text(session.isWarmupPhase ? "阶段 1/2：预热稳态期（前 3 分钟不计入统计）" : "阶段 2/2：有效采样期（正在记录 P95 与平均转速）")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(session.isWarmupPhase ? PilotTheme.warningAmber : Color.primary)
                }
                Spacer()
                Text("\(remaining / 60):\(String(format: "%02d", remaining % 60))")
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(remaining)))
                    .animation(.snappy(duration: 0.3), value: remaining)
            }

            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("预热期").font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Text("0–3 分").font(.system(size: 10.5, design: .rounded)).foregroundStyle(.tertiary)
                    }
                    ProgressView(value: session.warmupProgress)
                        .tint(Color.primary.opacity(0.55))
                }
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("有效采集").font(.system(size: 11, weight: .semibold))
                        Spacer()
                        Text("\(session.validSampleCount) 点")
                            .font(.system(size: 10.5, weight: .medium, design: .rounded))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    ProgressView(value: session.measureProgress)
                        .tint(.accentColor)
                }
            }

            Text(
                session.isWarmupPhase
                    ? "请运行并保持你的基准任务持续工作。3 分钟后将自动进入有效统计窗口。"
                    : "请继续保持基准任务运行，倒计时结束后暂停负载并填写本轮完成量。"
            )
            .font(.system(size: 12.5))
            .foregroundStyle(.secondary)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("重测本轮") {
                        Task { await model.retryCalibrationRound("已停止本轮采样，可冷却后重新开始本轮。") }
                    }
                    .buttonStyle(ClearGlassButtonStyle())
                    .font(.system(size: 12.5, weight: .medium))

                    if !session.results.isEmpty {
                        Button("放弃全部校准", role: .destructive) { confirmAbortAll = true }
                            .buttonStyle(ClearGlassButtonStyle(tint: PilotTheme.alertRed))
                            .font(.system(size: 12.5, weight: .medium))
                    } else {
                        Button("取消校准") { Task { await model.cancelCalibration() } }
                            .buttonStyle(ClearGlassButtonStyle())
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
            }
        }
    }

    private var throughputInput: some View {
        @Bindable var bindable = model.calibration
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("记录任务完成量 · \(session.mode.name)")
                    .font(.system(size: 18, weight: .semibold, design: .rounded))
                Spacer()
                Text("有效采样 \(session.validSampleCount) 点")
                    .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .glassEffect(.clear, in: .capsule)
            }

            Text("采样已完成，请先暂停工作负载，然后填写刚才 6 分钟内的完成总量。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                TextField("完成量（数字）", value: $bindable.throughput, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .focused($throughputFocused)
                    .onSubmit { model.recordCalibrationThroughput() }

                TextField("单位（可选，如 帧 / 次）", text: $bindable.unitName)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 180)
                    .onSubmit { model.recordCalibrationThroughput() }
            }

            Text("所有轮次请保持同一任务和同一计量单位，按回车即可保存。")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("保存本轮结果", action: model.recordCalibrationThroughput)
                        .buttonStyle(ClearGlassButtonStyle(prominent: true))
                        .font(.system(size: 13, weight: .semibold))
                        .disabled(model.busy || model.destructiveState)
                    Button("丢弃并重测本轮") {
                        Task { await model.retryCalibrationRound("已丢弃本轮采样，可冷却后重测。") }
                    }
                    .buttonStyle(ClearGlassButtonStyle())
                    .font(.system(size: 12.5, weight: .medium))
                    if !session.results.isEmpty {
                        Button("放弃校准") { confirmAbortAll = true }
                            .buttonStyle(ClearGlassButtonStyle())
                            .font(.system(size: 12.5, weight: .medium))
                    }
                }
            }
        }
        .onAppear { throughputFocused = true }
    }

    @ViewBuilder
    private var summaryStage: some View {
        if let selected = session.recommendation,
           let baseline = session.results.first(where: { $0.mode == .system }) {
            let ratio = selected.throughput / baseline.throughput * 100
            let rpmDiff = Int((selected.averageRPM - baseline.averageRPM).rounded())

            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(Color.primary.opacity(0.08))
                            .frame(width: 36, height: 36)
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("推荐配置 · \(selected.mode.name)")
                            .font(.system(size: 18, weight: .semibold, design: .rounded))
                        Text(
                            "CPU 温度 P95 为 \(selected.p95.formatted(.number.precision(.fractionLength(1)))) °C，吞吐达基线 \(ratio.formatted(.number.precision(.fractionLength(1))))%，平均转速 \(Int(selected.averageRPM.rounded()).formatted()) RPM（较基线 \(rpmDiff >= 0 ? "+\(rpmDiff)" : "\(rpmDiff)") RPM）。"
                        )
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                }

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        Button("应用推荐") { Task { await model.applyRecommendation() } }
                            .buttonStyle(ClearGlassButtonStyle(prominent: true))
                            .font(.system(size: 13, weight: .semibold))
                            .disabled(!model.canApplyRecommendation)
                        retestMenu
                        Button("重新校准") { model.resetCalibration() }
                            .buttonStyle(ClearGlassButtonStyle())
                            .font(.system(size: 13, weight: .medium))
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Label("本次未产生同时达标的推荐档位", systemImage: "exclamationmark.triangle")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(PilotTheme.warningAmber)
                Text("没有任何一轮同时满足「CPU 温度 P95 ≤ 85 °C」与「吞吐 ≥ 基线 97%」。建议确认散热环境一致后重新校准。")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    retestMenu
                    Button("重新校准") { model.resetCalibration() }
                        .buttonStyle(ClearGlassButtonStyle(prominent: true))
                        .font(.system(size: 13, weight: .semibold))
                }
            }
        }
    }

    private var retestMenu: some View {
        let nearLimit = session.nearLimitModes
        return Menu("复测一轮") {
            ForEach(session.results) { entry in
                let title = nearLimit.contains(entry.mode) ? "\(entry.mode.name) · 接近门槛" : entry.mode.name
                Button(title) { Task { await model.prepareCalibrationRetest(entry.mode) } }
            }
        }
        .fixedSize()
        .disabled(model.busy || model.destructiveState)
        .help("复测成功后更新该轮结果，其他轮次保持有效。")
    }

    private var cancelledStage: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("校准已结束")
                .font(.system(size: 18, weight: .semibold, design: .rounded))
            Text("可以重新选择校准范围并开始采样。")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            Button("重新校准") { model.resetCalibration() }
                .buttonStyle(ClearGlassButtonStyle(prominent: true))
                .font(.system(size: 13, weight: .semibold))
        }
    }

    private var resultsCard: some View {
        let baseline = session.results.first(where: { $0.mode == .system })
        let recommendedMode = session.recommendation?.mode
        let unitSuffix = session.unitName.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 12) {
            Text("已记录轮次对比")
                .font(.system(size: 14, weight: .semibold))

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("模式")
                    Text("热点 P95")
                    Text("平均转速")
                    Text("完成量")
                    Text("评估")
                }
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)

                Divider().opacity(0.45)

                ForEach(session.results) { entry in
                    resultRow(
                        entry: entry,
                        baseline: baseline,
                        recommendedMode: recommendedMode,
                        unitSuffix: unitSuffix
                    )
                }
            }
            .accessibilityElement(children: .contain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22)
    }

    private func resultRow(
        entry: TrialResult,
        baseline: TrialResult?,
        recommendedMode: CalibrationMode?,
        unitSuffix: String
    ) -> some View {
        let isRecommended = session.stage == .summary && entry.mode == recommendedMode
        let tempPass = entry.p95 <= TrialResult.maximumCPUP95
        let throughputRatio = baseline.map { entry.throughput / $0.throughput }
        let qualifies = baseline.map { entry.qualifies(relativeTo: $0) } ?? false
        let rpmDelta = baseline.map { Int((entry.averageRPM - $0.averageRPM).rounded()) }
        let throughputText = entry.throughput.formatted(.number.precision(.fractionLength(0...2))) +
            (unitSuffix.isEmpty ? "" : " \(unitSuffix)")

        return GridRow {
            HStack(spacing: 5) {
                Text(entry.mode.name)
                    .font(.system(size: 13, weight: isRecommended ? .semibold : .medium))
                if isRecommended {
                    Text("推荐")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: tempPass ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(tempPass ? PilotTheme.nominalGreen : PilotTheme.warningAmber)
                    Text("CPU \(entry.p95.formatted(.number.precision(.fractionLength(1)))) °C")
                        .font(.system(size: 13, design: .rounded))
                        .monospacedDigit()
                }
                if let gpu = entry.gpuP95 {
                    Text("GPU \(gpu.formatted(.number.precision(.fractionLength(1)))) °C")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 4) {
                Text("\(Int(entry.averageRPM.rounded()).formatted())")
                    .font(.system(size: 13, design: .rounded))
                    .monospacedDigit()
                if entry.mode != .system, let rpmDelta {
                    Text(rpmDelta >= 0 ? "(+\(rpmDelta))" : "(\(rpmDelta))")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }

            HStack(spacing: 4) {
                Text(throughputText)
                    .font(.system(size: 13, design: .rounded))
                    .monospacedDigit()
                if entry.mode != .system, let throughputRatio {
                    Text("(\((throughputRatio * 100).formatted(.number.precision(.fractionLength(0))))%)")
                        .font(.system(size: 11, design: .rounded))
                        .foregroundStyle(throughputRatio >= TrialResult.minimumThroughputRatio ? Color.secondary : PilotTheme.warningAmber)
                        .monospacedDigit()
                }
            }

            Group {
                if entry.mode == .system {
                    Text("基线").foregroundStyle(.secondary)
                } else if qualifies {
                    Text("达标").foregroundStyle(.primary)
                } else {
                    Text("未达标").foregroundStyle(PilotTheme.warningAmber)
                }
            }
            .font(.system(size: 12, weight: .semibold))
        }
    }

    @ViewBuilder
    private var errorBanners: some View {
        if let error = session.error, !error.isEmpty {
            Label(error, systemImage: "exclamationmark.circle.fill")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(PilotTheme.alertRed)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .pilotCard(cornerRadius: 16, tint: PilotTheme.alertRed)
        }
        if model.destructiveState {
            VStack(alignment: .leading, spacing: 8) {
                Label(model.activeMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12.5, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                AutomaticRecoveryButton(model: model)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .pilotCard(cornerRadius: 16, tint: PilotTheme.alertRed)
        } else if !model.message.isEmpty && session.error != model.message {
            Text(model.message)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
        }
        if model.approval == .requiresApproval {
            HStack {
                Text("需要先在系统设置的「登录项与扩展」中允许 FanPilot。")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("打开系统设置并授权") { model.openApprovalSettings() }
                    .buttonStyle(ClearGlassButtonStyle(prominent: true))
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .padding(14)
            .pilotCard(cornerRadius: 18, tint: PilotTheme.warningAmber)
        }
    }
}
