import AppKit
import FanPilotCore
import SwiftUI

struct MonitorView: View {
    private enum ControlSelection: Hashable {
        case automatic, adaptive
    }

    @Environment(\.openWindow) private var openWindow
    let model: PilotModel
    var isPopover: Bool = false

    @State private var showCurvePreview = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            telemetryCards
            controlDeck
            HistoryView(
                samples: model.history,
                curveStartTemperature: model.profile.startTemperature,
                expandable: !isPopover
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
        .onAppear { model.refreshApproval() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.07))
                        .frame(width: 28, height: 28)
                    Image(systemName: model.status.phase == .controlling ? "fan.fill" : "fan")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(model.isAdaptiveActive ? Color.primary : Color.secondary)
                        .symbolEffect(.rotate, options: .repeating.speed(0.5), isActive: model.status.phase == .controlling)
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
                        text: model.modeText,
                        tint: statusTint,
                        pulsing: model.status.phase == .probing || model.status.phase == .controlling
                    )

                    if isPopover {
                        Button {
                            openWindow(id: "monitor")
                            NSApp.activate()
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
            return "正在核对 1,800 RPM 响应"
        }
        if model.isAdaptiveActive {
            return "\(model.profile.name)曲线 · \(Int(model.profile.startTemperature))° 起转"
        }
        if let identity = model.sample?.identity, !identity.model.isEmpty {
            return identity.verified ? "\(identity.model) · 温控就绪" : "\(identity.model) · 只读监测"
        }
        return "实时硬件遥测"
    }

    private var telemetryCards: some View {
        HStack(spacing: 12) {
            temperatureCard
            fanCard
        }
    }

    private var temperatureCard: some View {
        let cpu = model.sample?.cpu
        let gpu = model.sample?.gpu
        let peak = model.sample?.controlTemperature
        let tempRatio = peak.map { clampRatio(($0 - 35) / 65) } ?? 0
        let badge = thermalBadge(for: peak)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "thermometer.medium")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(badge?.color ?? Color.secondary)
                Text("CPU 热点")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let badge {
                    Text(badge.label)
                        .font(.system(size: 10.5, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(badge.color.opacity(0.14), in: Capsule())
                        .foregroundStyle(badge.color)
                }
            }

            if let cpu {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(degrees(cpu))
                        .font(.system(size: 31, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(PilotTheme.temperatureColor(cpu))
                        .contentTransition(.numericText(value: cpu))
                        .animation(.snappy(duration: 0.35), value: cpu)
                    Text("°C")
                        .font(.system(size: 14, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("不可用")
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(height: 37, alignment: .leading)
            }

            NeutralLevelBar(
                ratio: tempRatio,
                markerRatio: nil,
                fillColor: badge?.color ?? Color.primary.opacity(0.62)
            )

            HStack(alignment: .firstTextBaseline) {
                Text("GPU 热点")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let gpu {
                    Text("\(degrees(gpu)) °C")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(PilotTheme.temperatureColor(gpu))
                        .contentTransition(.numericText(value: gpu))
                        .animation(.snappy(duration: 0.35), value: gpu)
                } else {
                    Text("不可用")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(temperatureAccessibilityLabel(cpu: cpu, gpu: gpu))
    }

    private var fanCard: some View {
        let actual = model.sample?.fan?.actual
        let target = model.status.phase == .probing ? 1800.0 : model.sample?.fan?.target
        let bounds = model.sample?.fan?.bounds ?? RPMBounds(minimum: 1000, maximum: 4900)!
        let loadRatio = actual.map { clampRatio(($0 - bounds.minimum) / (bounds.maximum - bounds.minimum)) } ?? 0
        let targetRatio = target.map { clampRatio(($0 - bounds.minimum) / (bounds.maximum - bounds.minimum)) }

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: model.status.phase == .controlling ? "wind" : "fan")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("风扇转速")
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
                        .contentTransition(.numericText(value: actual))
                        .animation(.snappy(duration: 0.35), value: actual)
                    Text("RPM")
                        .font(.system(size: 12, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("不可用")
                    .font(.system(size: 18, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(height: 37, alignment: .leading)
            }

            NeutralLevelBar(
                ratio: loadRatio,
                markerRatio: targetRatio,
                fillColor: model.status.phase == .probing ? PilotTheme.warningAmber : Color.primary.opacity(0.72)
            )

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
                        .contentTransition(.numericText(value: target))
                        .animation(.snappy(duration: 0.35), value: target)
                } else {
                    Text("不可用")
                        .font(.system(size: 12))
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pilotCard(cornerRadius: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fanAccessibilityLabel(actual: actual, target: target))
    }

    private var controlDeck: some View {
        let adaptiveSelected = model.isAdaptiveActive
        let currentSelection: ControlSelection = adaptiveSelected ? .adaptive : .automatic
        let controlsLocked = model.busy || model.calibration.stage == .running

        return VStack(alignment: .leading, spacing: 12) {
            // Draggable Ultra-Clear Liquid Glass Mode Slider
            LiquidGlassSlider(
                options: [ControlSelection.automatic, ControlSelection.adaptive],
                selection: currentSelection,
                height: 40,
                inset: 3.5,
                isOptionDisabled: { option in
                    switch option {
                    case .automatic:
                        return controlsLocked && (adaptiveSelected || model.destructiveState)
                    case .adaptive:
                        return !adaptiveSelected && (!model.canRequestControl || model.calibration.stage == .running)
                    }
                },
                onSelect: { next in
                    switch next {
                    case .automatic:
                        Task { await model.stopControl() }
                    case .adaptive:
                        Task { await model.enableAdaptive() }
                    }
                }
            ) { option, highlighted in
                HStack(spacing: 6) {
                    Image(systemName: option == .automatic ? "applelogo" : "waveform.path.ecg")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(
                            highlighted && option == .adaptive
                                ? (model.status.phase == .probing ? PilotTheme.warningAmber : Color.accentColor)
                                : (highlighted ? Color.primary : Color.secondary)
                        )
                    Text(option == .automatic ? "系统自动" : (model.status.phase == .probing ? "正在自检…" : "自适应控制"))
                        .font(.system(size: 13, weight: highlighted ? .semibold : .medium))
                        .foregroundStyle(highlighted ? .primary : .secondary)
                }
            }
            .accessibilityLabel("风扇控制模式")

            if model.status.phase == .probing {
                probeProgressStrip
            }

            // Draggable Curve Profile Slider + Ultra-Clear Curve Preview Toggle
            HStack(spacing: 8) {
                LiquidGlassSlider(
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
                .disabled(model.calibration.stage == .running || model.busy)
                .accessibilityLabel("温控曲线档位")

                Button {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.80)) {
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
                    sample: model.sample,
                    isAdaptiveActive: adaptiveSelected
                )
                .transition(.opacity.combined(with: .scale(scale: 0.98, anchor: .top)))
            }
        }
        .padding(14)
        .pilotCard(cornerRadius: 22)
    }

    private var probeProgressStrip: some View {
        let actual = model.sample?.fan?.actual ?? 1000
        let progress = clampRatio((actual - 1000) / 800)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("风扇自检中 · 目标 1,800 RPM", systemImage: "gauge.with.dots.needle.67percent")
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
            HStack(alignment: .center, spacing: 9) {
                Image(systemName: model.destructiveState ? "exclamationmark.triangle.fill" : "info.circle")
                    .font(.system(size: 13))
                    .foregroundStyle(model.destructiveState ? PilotTheme.alertRed : Color.secondary)
                Text(model.activeMessage)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(model.destructiveState ? PilotTheme.alertRed : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                if !model.destructiveState && !model.message.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) { model.dismissMessage() }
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
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .pilotCard(cornerRadius: 16, tint: model.destructiveState ? PilotTheme.alertRed : nil)
        }

        if !model.hardwareVerified, let summary = model.sample?.identity.mismatchSummary {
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
                    openWindow(id: "calibration")
                    NSApp.activate()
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
                .disabled(!model.hardwareVerified)

                Spacer()

                Menu {
                    if isPopover {
                        Button("在独立窗口中打开") {
                            openWindow(id: "monitor")
                            NSApp.activate()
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
        PilotTheme.statusTint(phase: model.status.phase, fanMode: model.sample?.fan?.mode)
    }

    private func thermalBadge(for peak: Double?) -> (label: String, color: Color)? {
        guard let peak else { return nil }
        if peak >= 88 { return ("高温", PilotTheme.alertRed) }
        if peak >= 80 { return ("温热", PilotTheme.warningAmber) }
        return nil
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

    private func temperatureAccessibilityLabel(cpu: Double?, gpu: Double?) -> String {
        let cpuText = cpu.map { "CPU 热点 \(degrees($0)) 摄氏度" } ?? "CPU 热点不可用"
        let gpuText = gpu.map { "GPU 热点 \(degrees($0)) 摄氏度" } ?? "GPU 热点不可用"
        return "\(cpuText)，\(gpuText)"
    }

    private func fanAccessibilityLabel(actual: Double?, target: Double?) -> String {
        let actualText = actual.map { "实际转速 \(rpm($0)) 转每分" } ?? "实际转速不可用"
        let targetText = target.map { "目标转速 \(rpm($0)) 转每分" } ?? "目标转速不可用"
        return "\(actualText)，\(targetText)"
    }
}

private struct StatusCapsule: View {
    let text: String
    let tint: Color
    let pulsing: Bool

    @State private var pulse = false

    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                if pulsing {
                    Circle()
                        .fill(tint.opacity(0.42))
                        .frame(width: 12, height: 12)
                        .scaleEffect(pulse ? 1.35 : 0.7)
                        .opacity(pulse ? 0 : 0.9)
                }
                Circle()
                    .fill(tint)
                    .frame(width: 6.5, height: 6.5)
            }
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
        .onAppear { updatePulse() }
        .onChange(of: pulsing) { updatePulse() }
    }

    private func updatePulse() {
        if pulsing {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: false)) {
                pulse = true
            }
        } else {
            pulse = false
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
                    .animation(.snappy(duration: 0.4), value: ratio)

                if let markerRatio {
                    Capsule()
                        .fill(Color.primary.opacity(0.68))
                        .frame(width: 2.5, height: 10)
                        .offset(x: min(width - 2.5, max(0, width * min(1, max(0, markerRatio)) - 1.25)))
                        .animation(.snappy(duration: 0.3), value: markerRatio)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 11)
    }
}
