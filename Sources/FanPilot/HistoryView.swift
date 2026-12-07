import Charts
import FanPilotCore
import SwiftUI

struct HistoryView: View {
    private enum Metric: String, CaseIterable, Identifiable, Hashable {
        case temperature = "温度"
        case fan = "转速"
        var id: Self { self }
        var unit: String { self == .temperature ? "°C" : "RPM" }
        var series: [String] {
            switch self {
            case .temperature: ["CPU", "GPU"]
            case .fan: ["实际", "目标"]
            }
        }
        var colors: [Color] {
            switch self {
            case .temperature:
                [Color(nsColor: .systemOrange), Color(nsColor: .systemBlue).opacity(0.85)]
            case .fan:
                [Color.primary.opacity(0.88), Color.secondary.opacity(0.55)]
            }
        }
        var areaTopOpacity: Double {
            self == .temperature ? 0.16 : 0.10
        }
    }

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

    private struct Point: Identifiable {
        let date: Date
        let value: Double
        let name: String
        let segment: Int
        let primary: Bool
        var id: String { "\(name)/\(date.timeIntervalSinceReferenceDate)" }
    }

    let samples: [Telemetry]
    var curveStartTemperature: Double = 65
    var expandable: Bool = false

    @State private var metric = Metric.temperature
    @State private var timeWindow = TimeWindow.twoMinutes
    @State private var hoveredDate: Date?

    var body: some View {
        let visibleSamples = filteredSamples()
        let points = buildPoints(from: visibleSamples)
        let hoveredSample = nearestSample(to: hoveredDate, in: visibleSamples)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("温控趋势")
                    .font(.system(size: 13.5, weight: .semibold))
                Spacer()
                LiquidGlassSlider(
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
                .accessibilityLabel("历史指标")
            }

            HStack(spacing: 8) {
                if let hoveredSample {
                    hoverReadout(for: hoveredSample)
                } else {
                    legendView
                }
                Spacer()
                LiquidGlassSlider(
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
                .accessibilityLabel("历史时间范围")
            }
            .frame(minHeight: 23)

            if points.count > 2, let last = visibleSamples.last {
                let left = last.date.addingTimeInterval(-timeWindow.rawValue)
                let yDomain = yRange(for: points)

                Chart {
                    if metric == .temperature, yDomain.contains(curveStartTemperature) {
                        RuleMark(y: .value("起转温度", curveStartTemperature))
                            .foregroundStyle(Color(nsColor: .systemOrange).opacity(0.28))
                            .lineStyle(StrokeStyle(lineWidth: 0.85, dash: [3, 3]))
                    }

                    ForEach(points) { point in
                        if point.primary {
                            AreaMark(
                                x: .value("时间", point.date),
                                yStart: .value("基线", yDomain.lowerBound),
                                yEnd: .value(metric.unit, point.value),
                                series: .value("区域", "\(point.name) \(point.segment)")
                            )
                            .interpolationMethod(.catmullRom)
                            .foregroundStyle(
                                LinearGradient(
                                    colors: [metric.colors[0].opacity(metric.areaTopOpacity), metric.colors[0].opacity(0.0)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                        }

                        LineMark(
                            x: .value("时间", point.date),
                            y: .value(metric.unit, point.value),
                            series: .value("时间段", "\(point.name) \(point.segment)")
                        )
                        .interpolationMethod(.catmullRom)
                        .foregroundStyle(by: .value("读数", point.name))
                        .lineStyle(StrokeStyle(
                            lineWidth: point.primary ? 2.0 : (metric == .temperature ? 1.55 : 1.35),
                            lineCap: .round,
                            dash: point.primary || metric == .temperature ? [] : [4, 3]
                        ))
                        .accessibilityLabel(point.name)
                        .accessibilityValue("\(point.value.formatted(.number.precision(.fractionLength(0)))) \(metric.unit)")
                    }

                    if let hoveredSample {
                        RuleMark(x: .value("悬停", hoveredSample.date))
                            .foregroundStyle(Color.primary.opacity(0.24))
                            .lineStyle(StrokeStyle(lineWidth: 0.9, dash: [2, 2]))

                        if let primary = primaryValue(in: hoveredSample) {
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, primary))
                                .symbolSize(48)
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, primary))
                                .symbolSize(24)
                                .foregroundStyle(metric.colors[0])
                        }
                        if let secondary = secondaryValue(in: hoveredSample) {
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, secondary))
                                .symbolSize(36)
                                .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                            PointMark(x: .value("时间", hoveredSample.date), y: .value(metric.unit, secondary))
                                .symbolSize(18)
                                .foregroundStyle(metric.colors[1])
                        }
                    }
                }
                .chartXScale(domain: left...last.date.addingTimeInterval(1))
                .chartYScale(domain: yDomain)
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
                .chartForegroundStyleScale(domain: metric.series, range: metric.colors)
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
                                    hoveredDate = proxy.value(atX: x, as: Date.self)
                                case .ended:
                                    hoveredDate = nil
                                }
                            }
                    }
                }
                .frame(minHeight: expandable ? 140 : 116, maxHeight: expandable ? .infinity : 116)
            } else {
                VStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在采集\(metric.rawValue)趋势…")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: expandable ? 140 : 116, maxHeight: expandable ? .infinity : 116)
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
                }
                if let gpu = sample.gpu {
                    Text("GPU \(gpu.formatted(.number.precision(.fractionLength(1))))°")
                        .font(.system(size: 11, weight: .semibold, design: .rounded))
                        .foregroundStyle(metric.colors[1])
                        .monospacedDigit()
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

    private func filteredSamples() -> [Telemetry] {
        guard let last = samples.last else { return [] }
        let cutoff = last.date.addingTimeInterval(-timeWindow.rawValue - 4)
        return samples.filter { $0.date >= cutoff }
    }

    private func buildPoints(from source: [Telemetry]) -> [Point] {
        var output: [Point] = []
        output.reserveCapacity(source.count * 2)
        for (index, name) in metric.series.enumerated() {
            var last: Date?
            var segment = 0
            for sample in source {
                let value = index == 0 ? primaryValue(in: sample) : secondaryValue(in: sample)
                guard let value else {
                    last = nil
                    continue
                }
                if last == nil || sample.date.timeIntervalSince(last ?? sample.date) > 6 { segment += 1 }
                output.append(Point(date: sample.date, value: value, name: name, segment: segment, primary: index == 0))
                last = sample.date
            }
        }
        return output
    }

    private func primaryValue(in sample: Telemetry) -> Double? {
        metric == .temperature ? sample.cpu : sample.fan?.actual
    }

    private func secondaryValue(in sample: Telemetry) -> Double? {
        metric == .temperature ? sample.gpu : sample.fan?.target
    }

    private func nearestSample(to date: Date?, in source: [Telemetry]) -> Telemetry? {
        guard let date, !source.isEmpty else { return nil }
        return source.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
    }

    private func yRange(for points: [Point]) -> ClosedRange<Double> {
        let values = points.map(\.value)
        guard let minValue = values.min(), let maxValue = values.max() else {
            return metric == .temperature ? 40...85 : 1000...2500
        }
        switch metric {
        case .temperature:
            var lower = max(20, floor((minValue - 4) / 5) * 5)
            var upper = min(110, ceil((maxValue + 4) / 5) * 5)
            if upper - lower < 20 {
                let padding = (20 - (upper - lower)) / 2
                lower = max(20, floor((lower - padding) / 5) * 5)
                upper = min(110, lower + 20)
            }
            return lower...upper
        case .fan:
            let lower = max(0, min(1000, floor((minValue - 100) / 200) * 200))
            let upper = min(5200, max(2200, ceil((maxValue + 250) / 500) * 500))
            return lower...upper
        }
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
