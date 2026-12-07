import Charts
import FanPilotCore
import SwiftUI

struct HistoryView: View {
    private typealias Metric = HistoryPlotData.Metric

    private enum TimeWindow: TimeInterval, CaseIterable, Identifiable, Hashable {
        case twoMinutes = 120
        case tenMinutes = 600
        case thirtyMinutes = 1800

        var id: Self { self }
        var label: String {
            switch self {
            case .twoMinutes: "2分"
            case .tenMinutes: "10分"
            case .thirtyMinutes: "30分"
            }
        }
    }

    private struct PlotRequest: Equatable {
        let revision: UInt64
        let metric: Metric
        let window: TimeWindow
    }

    let model: PilotModel
    var curveStartTemperature: Double = 65
    var expandable: Bool = false
    let isVisible: Bool

    @State private var metric = Metric.temperature
    @State private var timeWindow = TimeWindow.twoMinutes
    @State private var hoveredDate: Date?
    @State private var plot: HistoryPlotData?

    var body: some View {
        let request = isVisible ? PlotRequest(revision: model.historyRevision, metric: metric, window: timeWindow) : nil
        let hoveredSample = plot?.nearestSample(to: hoveredDate)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("温控趋势")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                LiquidGlassSlider(
                    title: "历史指标",
                    options: Metric.allCases,
                    selection: metric,
                    height: 27,
                    inset: 2.5,
                    onSelect: { next in metric = next }
                ) { option, highlighted in
                    Text(option.rawValue)
                        .font(.system(size: 11.5, weight: highlighted ? .semibold : .medium))
                        .foregroundStyle(highlighted ? .primary : .secondary)
                }
                .frame(width: 112)
            }

            HStack(spacing: 8) {
                if let hoveredSample {
                    hoverReadout(for: hoveredSample)
                } else {
                    legendView
                }
                Spacer()
                LiquidGlassSlider(
                    title: "历史时间范围",
                    options: TimeWindow.allCases,
                    selection: timeWindow,
                    height: 23,
                    inset: 2,
                    onSelect: { next in timeWindow = next }
                ) { option, highlighted in
                    Text(option.label)
                        .font(.system(size: 10.5, weight: highlighted ? .semibold : .medium, design: .rounded))
                        .foregroundStyle(highlighted ? .primary : .secondary)
                }
                .frame(width: 114)
            }
            .frame(minHeight: 23)

            if isVisible, let plot, plot.metric == metric, plot.duration == timeWindow.rawValue {
                Chart {
                    if metric == .temperature, plot.yDomain.contains(curveStartTemperature) {
                        RuleMark(y: .value("起转温度", curveStartTemperature))
                            .foregroundStyle(Color(nsColor: .systemOrange).opacity(0.28))
                            .lineStyle(StrokeStyle(lineWidth: 0.85, dash: [3, 3]))
                    }

                    AreaPlot(plot.primary, x: .value("时间", \.date),
                             yStart: .value("基线", plot.yDomain.lowerBound),
                             yEnd: .value(metric.unit, \.value), series: .value("时间段", \.segment))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(LinearGradient(
                            colors: [metric.colors[0].opacity(metric.areaTopOpacity), metric.colors[0].opacity(0)],
                            startPoint: .top, endPoint: .bottom
                        ))
                        .accessibilityHidden(true)

                    LinePlot(plot.primary, x: .value("时间", \.date),
                             y: .value(metric.series[0], \.value), series: .value("时间段", \.segment))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(metric.colors[0])
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .accessibilityLabel(metric.series[0])

                    LinePlot(plot.secondary, x: .value("时间", \.date),
                             y: .value(metric.series[1], \.value), series: .value("时间段", \.segment))
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(metric.colors[1])
                        .lineStyle(StrokeStyle(lineWidth: metric == .temperature ? 1.55 : 1.35,
                                               lineCap: .round, dash: metric == .temperature ? [] : [4, 3]))
                        .accessibilityLabel(metric.series[1])

                    if let hoveredSample {
                        RuleMark(x: .value("悬停", hoveredSample.date))
                            .foregroundStyle(Color.primary.opacity(0.24))
                            .lineStyle(StrokeStyle(lineWidth: 0.9, dash: [2, 2]))

                        if let primary = metric.primary(in: hoveredSample) {
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, primary))
                                .symbolSize(48)
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, primary))
                                .symbolSize(24)
                                .foregroundStyle(metric.colors[0])
                        }
                        if let secondary = metric.secondary(in: hoveredSample) {
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, secondary))
                                .symbolSize(36)
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, secondary))
                                .symbolSize(18)
                                .foregroundStyle(metric.colors[1])
                        }
                    }
                }
                .chartXScale(domain: plot.xDomain)
                .chartYScale(domain: plot.yDomain)
                .chartYAxis {
                    AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                            .foregroundStyle(Color.primary.opacity(0.075))
                        AxisValueLabel {
                            if let numeric = value.as(Double.self) {
                                Text(yAxisLabel(numeric))
                                    .font(.system(size: 10, weight: .medium, design: .rounded))
                                    .foregroundStyle(.tertiary)
                                    .monospacedDigit()
                            }
                        }
                    }
                }
                .chartXAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) {
                        if timeWindow == .twoMinutes {
                            AxisValueLabel(format: .dateTime.minute().second())
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                        } else {
                            AxisValueLabel(format: .dateTime.hour().minute())
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                        }
                    }
                }
                .chartLegend(.hidden)
                .chartOverlay { proxy in
                    GeometryReader { geometry in
                        Rectangle()
                            .fill(.clear)
                            .contentShape(Rectangle())
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let location):
                                    guard let plotFrame = proxy.plotFrame else { return }
                                    let frame = geometry[plotFrame]
                                    let x = location.x - frame.origin.x
                                    guard x >= 0, x <= frame.width else {
                                        hoveredDate = nil
                                        return
                                    }
                                    let date = plot.nearestSample(to: proxy.value(atX: x, as: Date.self))?.date
                                    if date != hoveredDate { hoveredDate = date }
                                case .ended:
                                    hoveredDate = nil
                                }
                            }
                    }
                }
                .frame(minHeight: expandable ? 140 : 116, maxHeight: expandable ? .infinity : 116)
            } else {
                Group {
                    if isVisible {
                        Text("正在采集\(metric.rawValue)趋势…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.secondary)
                    } else {
                        Color.clear
                    }
                }
                .frame(maxWidth: .infinity, minHeight: expandable ? 140 : 116, maxHeight: expandable ? .infinity : 116)
            }
        }
        .onChange(of: request, initial: true) { previous, current in
            if previous?.window != current?.window || previous?.metric != current?.metric || current == nil {
                hoveredDate = nil
            }
            plot = current.flatMap {
                HistoryPlotData(history: model.history, metric: $0.metric, duration: $0.window.rawValue,
                                historyBreaks: model.historyBreaks)
            }
        }
    }

    private var legendView: some View {
        HStack(spacing: 10) {
            HStack(spacing: 4) {
                Capsule()
                    .fill(metric.colors[0])
                    .frame(width: 10, height: 2.2)
                Text(metric.series[0])
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                if metric == .temperature {
                    Capsule()
                        .fill(metric.colors[1])
                        .frame(width: 10, height: 2.0)
                } else {
                    HStack(spacing: 2) {
                        Capsule().fill(metric.colors[1]).frame(width: 4, height: 1.8)
                        Capsule().fill(metric.colors[1]).frame(width: 4, height: 1.8)
                    }
                }
                Text(metric.series[1])
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            if metric == .temperature {
                Text("· \(Int(curveStartTemperature))° 起转")
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private func hoverReadout(for sample: Telemetry) -> some View {
        let timeText = sample.date.formatted(.dateTime.hour().minute().second())
        return HStack(spacing: 7) {
            Text(timeText)
                .font(.system(size: 10.5, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            if metric == .temperature {
                if let cpu = sample.cpu {
                    Text("CPU \(cpu.formatted(.number.precision(.fractionLength(1))))°")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(metric.colors[0])
                        .monospacedDigit()
                } else if sample.cpuSensors.isPartial {
                    Text("CPU 缺读").font(.system(size: 11)).foregroundStyle(.secondary)
                }
                if let gpu = sample.gpu {
                    Text("GPU \(gpu.formatted(.number.precision(.fractionLength(1))))°")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(metric.colors[1])
                        .monospacedDigit()
                } else if sample.gpuSensors.isPartial {
                    Text("GPU 缺读").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            } else {
                if let actual = sample.fan?.actual {
                    Text("实际 \(Int(actual.rounded()).formatted())")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                }
                if let target = sample.fan?.target {
                    Text("目标 \(Int(target.rounded()).formatted())")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 2.5)
        .glassEffect(.clear, in: .capsule)
    }

    private func yAxisLabel(_ value: Double) -> String {
        switch metric {
        case .temperature:
            return "\(Int(value.rounded()))°"
        case .fan:
            return value >= 1000 ? String(format: "%.1fk", value / 1000) : "\(Int(value.rounded()))"
        }
    }
}

private extension HistoryPlotData.Metric {
    var series: [String] {
        self == .temperature ? ["CPU", "GPU"] : ["实际", "目标"]
    }

    var colors: [Color] {
        switch self {
        case .temperature: [Color(nsColor: .systemOrange), Color(nsColor: .systemBlue).opacity(0.85)]
        case .fan: [Color.primary.opacity(0.88), Color.secondary.opacity(0.55)]
        }
    }

    var areaTopOpacity: Double { self == .temperature ? 0.16 : 0.10 }
}
