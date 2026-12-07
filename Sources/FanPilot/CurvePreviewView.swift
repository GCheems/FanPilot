import Charts
import FanPilotCore
import SwiftUI

struct CurvePreviewView: View {
    let profile: Profile
    let sample: Telemetry?
    let isAdaptiveActive: Bool

    private struct CurvePoint: Identifiable {
        let profile: Profile
        let temperature: Double
        let rpm: Double
        var id: String { "\(profile.rawValue)-\(Int(temperature))" }
    }

    var body: some View {
        let bounds = sample?.fan?.bounds ?? RPMBounds(minimum: 1000, maximum: 4900)!
        let activePoints = points(for: profile, bounds: bounds)
        let comparisonPoints = Profile.ordered
            .filter { $0 != profile }
            .flatMap { points(for: $0, bounds: bounds) }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(profile.name) · \(profile.summary)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let temp = sample?.controlTemperature {
                    let target = profile.rpm(at: temp).map(bounds.clamp)
                    Text(target.map { "参考 \(Int($0.rounded()).formatted()) RPM" } ?? "待命（<\(Int(profile.startTemperature))°）")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(target != nil ? Color.primary : Color.secondary)
                        .monospacedDigit()
                } else if sample?.adaptiveTemperature != nil {
                    Text("温度读数不完整")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Chart {
                ForEach(comparisonPoints) { point in
                    LineMark(
                        x: .value("温度", point.temperature),
                        y: .value("转速", point.rpm),
                        series: .value("曲线", point.profile.rawValue)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.secondary.opacity(0.24))
                    .lineStyle(StrokeStyle(lineWidth: 1.0, dash: [3, 3]))
                }

                ForEach(activePoints) { point in
                    AreaMark(
                        x: .value("温度", point.temperature),
                        yStart: .value("下限", bounds.minimum),
                        yEnd: .value("转速", point.rpm)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color.primary.opacity(0.11), Color.primary.opacity(0.0)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("温度", point.temperature),
                        y: .value("转速", point.rpm),
                        series: .value("曲线", "active")
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round, lineJoin: .round))
                }

                if let temp = sample?.adaptiveTemperature, let rpm = sample?.fan?.actual {
                    let x = min(98, max(55, temp))
                    let y = min(bounds.maximum, max(bounds.minimum, rpm))
                    let dotColor: Color = isAdaptiveActive ? .accentColor : .primary
                    PointMark(x: .value("温度", x), y: .value("转速", y))
                        .symbolSize(120)
                        .foregroundStyle(dotColor.opacity(0.20))
                    PointMark(x: .value("温度", x), y: .value("转速", y))
                        .symbolSize(44)
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                    PointMark(x: .value("温度", x), y: .value("转速", y))
                        .symbolSize(24)
                        .foregroundStyle(dotColor)
                }
            }
            .chartXScale(domain: 55...98)
            .chartYScale(domain: bounds.minimum...(bounds.maximum + 120))
            .chartXAxis {
                AxisMarks(values: [60, 70, 80, 90, 97]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let temp = value.as(Int.self) {
                            Text("\(temp)°")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [1000, 2000, 3000, 4000, 4900]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.08))
                    AxisValueLabel {
                        if let rpm = value.as(Int.self) {
                            Text(rpm >= 1000 ? String(format: "%.1fk", Double(rpm) / 1000) : "\(rpm)")
                                .font(.system(size: 10, weight: .medium, design: .rounded))
                                .foregroundStyle(.tertiary)
                                .monospacedDigit()
                        }
                    }
                }
            }
            .frame(height: 108)
        }
        .padding(.top, 6)
    }

    private func points(for profile: Profile, bounds: RPMBounds) -> [CurvePoint] {
        var temps = Array(stride(from: 55.0, through: 98.0, by: 1.0))
        if !temps.contains(profile.startTemperature) {
            temps.append(profile.startTemperature)
            temps.sort()
        }
        return temps.map { temp in
            let rpm = profile.rpm(at: temp).map(bounds.clamp) ?? bounds.minimum
            return CurvePoint(profile: profile, temperature: temp, rpm: rpm)
        }
    }
}
