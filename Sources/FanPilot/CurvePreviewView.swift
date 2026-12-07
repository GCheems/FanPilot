import Charts
import FanPilotCore
import SwiftUI

struct CurvePreviewView: View {
    let profile: Profile
    let sample: Telemetry?
    let controlTemperature: Double?

    private struct CurvePoint {
        let temperature: Double
        let speed: Double
    }

    var body: some View {
        let bounds = sample?.fan?.bounds ?? FanSpeedTier.displayBounds
        let temperature = controlTemperature ?? sample?.controlTemperature

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(profile.name) · \(profile.summary)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if let temperature {
                    let label = controlTemperature == nil ? "当前热点" : "控制温度"
                    let value = temperature.formatted(.number.precision(.fractionLength(1)))
                    Text("\(label) \(value) °C")
                        .font(.system(size: 11.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                } else if sample?.adaptiveTemperature != nil {
                    Text("温度读数不完整")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
            }

            Chart {
                ForEach(points(for: profile, bounds: bounds), id: \.temperature) { point in
                    AreaMark(
                        x: .value("温度", point.temperature),
                        yStart: .value("下限", 0.0),
                        yEnd: .value("相对转速", point.speed)
                    )
                    .interpolationMethod(.linear)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [color(for: profile).opacity(0.12), .clear],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .accessibilityHidden(true)
                }

                if let temperature, (55...98).contains(temperature) {
                    RuleMark(x: .value("当前温度", temperature))
                        .foregroundStyle(Color.secondary.opacity(0.44))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        .accessibilityHidden(true)
                }

                ForEach(Profile.ordered.filter { $0 != profile } + [profile]) { candidate in
                    ForEach(points(for: candidate, bounds: bounds), id: \.temperature) { point in
                        LineMark(
                            x: .value("温度", point.temperature),
                            y: .value("相对转速", point.speed),
                            series: .value("档位", candidate.name)
                        )
                        .interpolationMethod(.linear)
                        .foregroundStyle(color(for: candidate))
                        .lineStyle(stroke(for: candidate))
                    }
                }

                if let temperature, (55...98).contains(temperature),
                   let target = profile.rpm(at: temperature) {
                    PointMark(x: .value("当前温度", temperature),
                              y: .value("相对转速", relativeSpeed(target, bounds: bounds)))
                        .symbolSize(34)
                        .foregroundStyle(color(for: profile))
                        .accessibilityHidden(true)
                }
            }
            .chartXScale(domain: 55...98)
            .chartYScale(domain: -0.04...1.04)
            .chartXAxis {
                AxisMarks(values: [60, 70, 80, 90, 97]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
                        .foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel {
                        if let temp = value.as(Int.self) {
                            Text("\(temp)°")
                                .font(.system(size: 11, weight: .medium, design: .rounded))
                                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.78))
                                .monospacedDigit()
                        }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .leading, values: [0.0, 0.5, 1.0]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        .foregroundStyle(Color.primary.opacity(0.1))
                    AxisValueLabel {
                        if let speed = value.as(Double.self) {
                            Text(speed == 0 ? "低" : speed == 1 ? "高" : "中")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.78))
                        }
                    }
                }
            }
            .frame(height: 116)

            HStack(spacing: 16) {
                ForEach(Profile.ordered) { candidate in
                    HStack(spacing: 5) {
                        Path { path in
                            path.move(to: CGPoint(x: 1, y: 3))
                            path.addLine(to: CGPoint(x: 19, y: 3))
                        }
                        .stroke(color(for: candidate), style: stroke(for: candidate))
                        .frame(width: 20, height: 6)
                        .accessibilityHidden(true)
                        Text(candidate.name)
                            .font(.system(size: 11, weight: candidate == profile ? .semibold : .medium))
                            .foregroundStyle(candidate == profile ? .primary : .secondary)
                    }
                    .accessibilityAddTraits(candidate == profile ? [.isSelected] : [])
                }
            }
        }
        .padding(.top, 6)
    }

    private func color(for candidate: Profile) -> Color {
        switch candidate {
        case .quieter: Color(nsColor: .systemTeal)
        case .balanced: Color.primary.opacity(candidate == profile ? 0.94 : 0.68)
        case .cooler: PilotTheme.warningAmber
        }
    }

    private func stroke(for candidate: Profile) -> StrokeStyle {
        let dash: [CGFloat] = switch candidate {
        case .quieter: [2, 4]
        case .balanced: []
        case .cooler: [6, 4]
        }
        return StrokeStyle(lineWidth: candidate == profile ? 2.2 : 1.45, lineCap: .round, lineJoin: .round, dash: dash)
    }

    private func relativeSpeed(_ rpm: Double, bounds: RPMBounds) -> Double {
        (bounds.clamp(rpm) - bounds.minimum) / (bounds.maximum - bounds.minimum)
    }

    private func points(for profile: Profile, bounds: RPMBounds) -> [CurvePoint] {
        ([55] + profile.curveBreakpoints + [98]).map { temp in
            let rpm = profile.rpm(at: temp) ?? bounds.minimum
            return CurvePoint(temperature: temp, speed: relativeSpeed(rpm, bounds: bounds))
        }
    }
}
