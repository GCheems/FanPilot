import AppKit
import FanPilotCore
import SwiftUI

struct MonitorView: View {
    private enum ControlSelection: Hashable {
        case automatic, adaptive
    }

    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: PilotModel
    var isPopover: Bool = false
    var openPanelWindow: ((String) -> Void)?

    @State private var showCurvePreview = false
    @State private var showApplicationCPU = false
    @State private var temperatureCardHovered = false
    @State private var monitorID = UUID()
    @State private var monitorVisible: Bool?
    @State private var hiddenSample: Telemetry?
    @State private var hiddenModeText: String?

    private var displayedSample: Telemetry? { monitorVisible == false ? hiddenSample : model.sample }
    private var unavailableText: String { displayedSample == nil ? "等待读数" : "不可用" }
    private var badgeModeText: String { model.status.phase.isAdaptiveControl ? "自适应" : model.modeText }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            telemetryCards
            controlDeck
            HistoryView(
                model: model,
                curveStartTemperature: model.profile.startTemperature,
                expandable: !isPopover,
                isVisible: monitorVisible == true
            )
            .padding(16)
            .pilotCard(cornerRadius: 22)
            banners
            footer
        }
        .padding(.horizontal, 16)
        .padding(.top, isPopover ? 14 : 32)
        .padding(.bottom, 16)
        .frame(
            minWidth: isPopover ? 420 : 444,
            idealWidth: isPopover ? 420 : 464,
            maxWidth: isPopover ? 420 : .infinity,
            minHeight: isPopover ? nil : 530,
            maxHeight: isPopover ? nil : .infinity,
            alignment: .top
        )
        .background {
            WindowVisibilityReader(onChange: updateVisibility)
        }
        .onExitCommand(perform: showApplicationCPU ? { showApplicationCPU = false } : nil)
        .onAppear { model.refreshApproval() }
        .onDisappear { updateVisibility(false) }
    }

    private func updateVisibility(_ visible: Bool) {
        if !visible && monitorVisible != false {
            hiddenSample = model.sample
            hiddenModeText = model.sample == nil ? nil : badgeModeText
        }
        monitorVisible = visible
        model.setMonitorVisible(visible, id: monitorID)
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 28, height: 28)
                    FanRotorIcon(tier: monitorVisible == true && !reduceMotion ? model.fanSpeedTier : nil,
                                 emphasized: model.isAdaptiveActive)
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                        .allowsHitTesting(false)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("FanPilot")
                        .font(.system(size: 15, weight: .semibold))
                    Text(headerSubtitle)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    StatusCapsule(
                        text: model.destructiveState || monitorVisible != false
                            ? (displayedSample == nil && model.status.phase == .automatic ? "等待读取风扇状态" : badgeModeText)
                            : (hiddenModeText ?? "等待读取风扇状态"),
                        tint: statusTint
                    )

                    if isPopover {
                        Button {
                            showWindow("monitor")
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.system(size: 11, weight: .semibold))
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(ClearGlassButtonStyle(isCircular: true))
                        .foregroundStyle(.secondary)
                        .help("在独立窗口中打开")
                        .accessibilityLabel("在独立窗口中打开")
                    }
                }
            }
        }
    }

    private var headerSubtitle: String {
        if model.status.phase == .probing {
            return "正在核对风扇响应"
        }
        if model.isAdaptiveActive {
            return "\(model.profile.name)曲线"
        }
        if let sample = displayedSample, !sample.identity.model.isEmpty {
            let identity = sample.identity
            if !identity.verified { return "\(identity.model) · 只读监测" }
            return sample.controlTemperature == nil ? identity.model : "\(identity.model) · 温控就绪"
        }
        return "实时硬件遥测"
    }

    private var telemetryCards: some View {
        HStack(spacing: 12) {
            Button {
                showApplicationCPU.toggle()
            } label: {
                temperatureCard
            }
            .buttonStyle(.plain)
            .onHover { temperatureCardHovered = $0 }
            .help("查看应用 CPU 占用")
            .accessibilityHint("显示各应用当前的 CPU 占用")
            .accessibilityInputLabels([Text("查看应用 CPU 占用")])
            .popover(isPresented: $showApplicationCPU, arrowEdge: .leading) {
                ApplicationCPUPopover()
            }
            fanCard
        }
    }

    private var temperatureCard: some View {
        let cpuSensors = displayedSample?.cpuSensors
        let gpuSensors = displayedSample?.gpuSensors
        let cpu = cpuSensors?.hottest
        let gpu = gpuSensors?.hottest
        let partialReadings = [partialCount("CPU", cpuSensors), partialCount("GPU", gpuSensors)].compactMap { $0 }
        let partialSummary = partialReadings.isEmpty ? nil : "读数不完整 · " + partialReadings.joined(separator: " · ")
        let tempRatio = cpu.map { clampRatio(($0 - 35) / 65) } ?? 0
        let band = cpu.map(TemperatureBand.init(celsius:))
        let usage = monitorVisible == true ? model.cpuUsagePercent.map { (Double($0) / 100).formatted(.percent) } : nil
        let numberColor = band.map(PilotTheme.cpuTemperatureColor) ?? .primary

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(band == .normal || band == nil ? Color.secondary : numberColor)
                Text("CPU 温度")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                Text("使用率 \(usage ?? "—")")
                    .font(.system(size: 10.5, weight: .semibold))
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2.5)
                    .background(Color.primary.opacity(0.065), in: Capsule())
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }

            if let cpu {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(degrees(cpu))
                        .font(.system(size: 31, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(numberColor)
                    Text("°C")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                    if let band, band.showsLabel {
                        Text(band.label)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(numberColor)
                            .padding(.leading, 3)
                    }
                }
            } else {
                Text(unavailableText)
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(height: 37, alignment: .leading)
            }

            NeutralLevelBar(
                ratio: tempRatio,
                markerRatio: nil,
                fillColor: band == .normal || band == nil ? Color.primary.opacity(0.62) : numberColor
            )

            HStack(alignment: .firstTextBaseline) {
                Text(gpuSensors?.isPartial == true ? "GPU 温度" : "GPU 热点")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let gpu {
                    Text("\(degrees(gpu)) °C")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(PilotTheme.temperatureColor(gpu))
                } else {
                    Text(unavailableText)
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }
            if let partialSummary {
                Text(partialSummary)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22, tint: temperatureCardHovered || showApplicationCPU ? .primary : nil)
        .contentShape(.interaction, RoundedRectangle(cornerRadius: 22))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(temperatureAccessibilityLabel(
            cpu: cpu, gpu: gpu, band: band, usage: usage, partialSummary: partialSummary,
            gpuPartial: gpuSensors?.isPartial == true
        ))
    }

    private var fanCard: some View {
        let fan = displayedSample?.fan
        let actual = fan?.actual
        let target = model.status.requestedRPM ?? fan?.target
        let controlTemperature = model.controlTemperature
        let bounds = fan?.bounds ?? FanSpeedTier.displayBounds
        let loadRatio = actual.map { clampRatio(($0 - bounds.minimum) / (bounds.maximum - bounds.minimum)) } ?? 0
        let targetRatio = target.map { clampRatio(($0 - bounds.minimum) / (bounds.maximum - bounds.minimum)) }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: model.status.phase == .controlling ? "wind" : "fan")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("实际转速")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if actual != nil {
                    Text("\(Int((loadRatio * 100).rounded()))%")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.065), in: Capsule())
                        .foregroundStyle(.secondary)
                }
            }

            if let actual {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(rpm(actual))
                        .font(.system(size: 31, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                    Text("RPM")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(unavailableText)
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(height: 37, alignment: .leading)
            }

            NeutralLevelBar(
                ratio: loadRatio,
                markerRatio: targetRatio,
                fillColor: model.status.phase == .probing ? PilotTheme.warningAmber : Color.primary.opacity(0.72)
            )

            VStack(spacing: 4) {
                HStack(alignment: .firstTextBaseline) {
                    Text(model.status.phase == .probing ? "自检目标" : "目标转速")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let target {
                        Text("\(rpm(target)) RPM")
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(model.status.phase == .probing ? PilotTheme.warningAmber : .primary)
                    } else {
                        Text(unavailableText)
                            .font(.system(size: 12))
                            .foregroundStyle(.tertiary)
                    }
                }
                if let controlTemperature {
                    HStack(alignment: .firstTextBaseline) {
                        Text("控制温度")
                        Spacer()
                        Text("\(degrees(controlTemperature)) °C")
                            .monospacedDigit()
                    }
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fanAccessibilityLabel(actual: actual, target: target, controlTemperature: controlTemperature))
    }

    private var controlDeck: some View {
        let adaptiveSelected = model.isAdaptiveActive
        let currentSelection: ControlSelection? = if model.destructiveState {
            nil
        } else if adaptiveSelected {
            .adaptive
        } else {
            displayedSample?.fan?.isAutomaticMode == true ? .automatic : nil
        }
        let controlsLocked = monitorVisible != true || model.busy || model.calibration.stage == .running || model.destructiveState

        return VStack(alignment: .leading, spacing: 12) {
            // Draggable Ultra-Clear Liquid Glass Mode Slider
            LiquidGlassSlider(
                title: "风扇控制模式",
                options: [ControlSelection.automatic, ControlSelection.adaptive],
                selection: currentSelection,
                height: 40,
                inset: 3.5,
                isOptionDisabled: { option in
                    switch option {
                    case .automatic:
                        return controlsLocked
                    case .adaptive:
                        return controlsLocked || (!adaptiveSelected && !model.canRequestControl)
                    }
                },
                allowsReselect: { $0 == .automatic },
                onSelect: { next in
                    switch next {
                    case .automatic:
                        Task { await model.selectSystemAutomatic() }
                    case .adaptive:
                        Task { await model.enableAdaptive() }
                    }
                }
            ) { option, highlighted in
                let title: LocalizedStringKey = switch option {
                case .automatic: "系统自动"
                case .adaptive: model.status.phase == .probing ? "正在自检…" : "FanPilot 自适应控制"
                }
                HStack(spacing: 6) {
                    Image(systemName: option == .automatic ? "applelogo" : "waveform.path.ecg")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(
                            highlighted && option == .adaptive
                                ? (model.status.phase == .probing ? PilotTheme.warningAmber : Color.accentColor)
                                : (highlighted ? Color.primary : Color.secondary)
                        )
                    Text(title)
                        .font(.system(size: 13, weight: highlighted ? .semibold : .medium))
                        .foregroundStyle(highlighted ? .primary : .secondary)
                }
            }

            if model.status.phase == .probing {
                probeProgressStrip
            }

            // Draggable Curve Profile Slider + Ultra-Clear Curve Preview Toggle
            HStack(spacing: 8) {
                LiquidGlassSlider(
                    title: "温控曲线档位",
                    options: Profile.ordered,
                    selection: model.profile,
                    height: 32,
                    inset: 3,
                    onSelect: { next in
                        Task { await model.selectProfile(next) }
                    }
                ) { item, highlighted in
                    HStack(spacing: 4) {
                        Text(item.name)
                            .font(.system(size: 12, weight: highlighted ? .semibold : .medium))
                            .foregroundStyle(highlighted ? .primary : .secondary)
                        if model.recommendedProfile == item {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 4.5, height: 4.5)
                        }
                    }
                }
                .disabled(controlsLocked || model.status.phase == .probing)

                Button {
                    withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.80)) {
                        showCurvePreview.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "point.topleft.down.to.point.bottomright.curvepath")
                            .font(.system(size: 11, weight: .semibold))
                        Text("曲线")
                            .font(.system(size: 12, weight: .medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .bold))
                            .rotationEffect(.degrees(showCurvePreview ? 180 : 0))
                    }
                    .foregroundStyle(showCurvePreview ? .primary : .secondary)
                }
                .buttonStyle(ClearGlassButtonStyle())
                .help("展开或收起温度-转速曲线预览")
            }

            if showCurvePreview {
                CurvePreviewView(
                    profile: model.profile,
                    sample: displayedSample,
                    controlTemperature: model.controlTemperature
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .padding(14)
        .pilotCard(cornerRadius: 22)
    }

    private var probeProgressStrip: some View {
        let actual = displayedSample?.fan?.actual ?? 1000
        let goal = model.status.requestedRPM ?? 1800
        let progress = clampRatio((actual - 1000) / max(1, goal - 1000))
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("风扇自检中 · 目标 \(rpm(goal)) RPM", systemImage: "gauge.with.dots.needle.67percent")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(PilotTheme.warningAmber)
                Spacer()
                Text("\(rpm(actual)) RPM")
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: progress)
                .tint(PilotTheme.warningAmber)
        }
        .padding(11)
        .background(PilotTheme.warningAmber.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private var banners: some View {
        if model.approval == .requiresApproval {
            HStack(spacing: 12) {
                Image(systemName: "lock.shield")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(PilotTheme.warningAmber)
                VStack(alignment: .leading, spacing: 2) {
                    Text("需要后台控制授权")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("在「系统设置 → 登录项与扩展」允许 FanPilot，返回即自动生效。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("去授权") { model.openApprovalSettings() }
                    .buttonStyle(ClearGlassButtonStyle(prominent: true))
                    .font(.system(size: 12, weight: .semibold))
            }
            .padding(12)
            .pilotCard(cornerRadius: 18, tint: PilotTheme.warningAmber)
        }

        if !model.activeMessage.isEmpty && model.status.phase != .probing {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 9) {
                    Image(systemName: model.destructiveState ? "exclamationmark.triangle.fill" : "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(model.destructiveState ? PilotTheme.alertRed : Color.secondary)
                        .accessibilityHidden(true)
                    Text(model.activeMessage)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(model.destructiveState ? Color.primary : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if model.isWaitingForAdaptive {
                        Button("取消等待", action: model.cancelPendingAdaptive)
                            .buttonStyle(.plain)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                    } else if !model.destructiveState && !model.message.isEmpty {
                        Button {
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { model.dismissMessage() }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.tertiary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                }
                if model.destructiveState {
                    AutomaticRecoveryButton(model: model)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .pilotCard(cornerRadius: 16, tint: model.destructiveState ? PilotTheme.alertRed : nil)
        }

        if let summary = displayedSample?.identity.mismatchSummary {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "eye")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .padding(.top, 1.5)
                Text(summary)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 9)
            .pilotCard(cornerRadius: 14)
        }
    }

    private var footer: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                Button {
                    showWindow("calibration")
                } label: {
                    HStack(spacing: 6) {
                        if model.calibration.stage == .running {
                            Circle()
                                .fill(Color.accentColor)
                                .frame(width: 6.5, height: 6.5)
                            Text("校准进行中…")
                        } else {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 12, weight: .semibold))
                            Text("本机校准…")
                        }
                    }
                    .font(.system(size: 12.5, weight: .medium))
                }
                .buttonStyle(ClearGlassButtonStyle())
                .disabled(displayedSample?.identity.verified != true)

                Spacer()

                Menu {
                    if isPopover {
                        Button("在独立窗口中打开") {
                            showWindow("monitor")
                        }
                        Divider()
                    }
                    Picker("菜单栏显示", selection: Binding(
                        get: { model.menuBarDisplay },
                        set: { model.menuBarDisplay = $0 }
                    )) {
                        ForEach(MenuBarDisplay.allCases) { option in
                            Text(option.rawValue).tag(option)
                        }
                    }
                    if model.approval == .enabled || model.approval == .requiresApproval {
                        Divider()
                        Button("移除后台授权") { Task { await model.unregisterHelper() } }
                            .disabled(model.busy || model.calibration.stage == .running || model.destructiveState)
                    }
                    Divider()
                    Button("退出 FanPilot", role: .destructive) { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 30, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .padding(.horizontal, 3)
                .padding(.vertical, 3)
                .glassEffect(.clear.interactive(), in: .capsule)
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.65)
                        .allowsHitTesting(false)
                }
                .help("更多操作")
                .accessibilityLabel("更多操作")
            }
        }
    }

    private var statusTint: Color {
        PilotTheme.statusTint(phase: model.status.phase, fanMode: displayedSample?.fan?.mode)
    }

    private func showWindow(_ id: String) {
        if let openPanelWindow { openPanelWindow(id) } else {
            openWindow(id: id)
            NSApp.activate()
        }
    }

    private func clampRatio(_ value: Double) -> Double {
        min(1, max(0, value))
    }

    private func degrees(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(1)))
    }

    private func rpm(_ value: Double) -> String {
        Int(value.rounded()).formatted()
    }

    private func partialCount(_ chip: String, _ reading: TemperatureReading?) -> String? {
        guard let reading, reading.isPartial else { return nil }
        return "\(chip) \(reading.available)/\(reading.total)"
    }

    private func temperatureAccessibilityLabel(
        cpu: Double?, gpu: Double?, band: TemperatureBand?, usage: String?, partialSummary: String?, gpuPartial: Bool
    ) -> String {
        let cpuText = cpu.map { "CPU 温度 \(degrees($0)) 摄氏度" } ?? "CPU 温度不可用"
        let gpuLabel = gpuPartial ? "GPU 温度" : "GPU 热点"
        let gpuText = gpu.map { "\(gpuLabel) \(degrees($0)) 摄氏度" } ?? "GPU 温度不可用"
        let thermalText = band.map { "，\($0.label)" } ?? ""
        let usageText = usage.map { "CPU 使用率 \($0)" } ?? "CPU 使用率不可用"
        let coverageText = partialSummary.map { "，\($0)" } ?? ""
        return "\(cpuText)\(thermalText)，\(usageText)，\(gpuText)\(coverageText)"
    }

    private func fanAccessibilityLabel(actual: Double?, target: Double?, controlTemperature: Double?) -> String {
        let actualText = actual.map { "实际转速 \(rpm($0)) 转每分" } ?? "实际转速不可用"
        let targetText = target.map { "目标转速 \(rpm($0)) 转每分" } ?? "目标转速不可用"
        let temperature = controlTemperature.map { "，控制温度 \(degrees($0)) 摄氏度" } ?? ""
        return "\(actualText)，\(targetText)\(temperature)"
    }
}

private struct StatusCapsule: View {
    let text: String
    let tint: Color

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(tint)
                .frame(width: 6.5, height: 6.5)
            Text(text)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(.primary.opacity(0.85))
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 6)
        .glassEffect(.clear, in: .capsule)
        .overlay {
            Capsule()
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.65)
                .allowsHitTesting(false)
        }
    }
}

private struct NeutralLevelBar: View {
    let ratio: Double
    let markerRatio: Double?
    let fillColor: Color

    var body: some View {
        GeometryReader { proxy in
            let width = max(12, proxy.size.width)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.09))
                    .frame(height: 5)

                Capsule()
                    .fill(fillColor)
                    .frame(width: max(6, width * min(1, max(0, ratio))), height: 5)

                if let markerRatio {
                    Capsule()
                        .fill(Color.primary.opacity(0.68))
                        .frame(width: 2.5, height: 10)
                        .offset(x: min(width - 2.5, max(0, width * min(1, max(0, markerRatio)) - 1.25)))
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 11)
    }
}
