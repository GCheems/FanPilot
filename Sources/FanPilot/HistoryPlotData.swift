import FanPilotCore
import Foundation

struct HistoryPlotData {
    // The hidden monitor samples every four seconds. Allow one late interval
    // while still breaking at missing sensor readings and longer interruptions.
    private static let maxContinuityGap: TimeInterval = 9
    enum Metric: String, CaseIterable, Identifiable {
        case temperature = "温度"
        case fan = "转速"

        var id: Self { self }
        var unit: String { self == .temperature ? "°C" : "RPM" }

        func primary(in sample: Telemetry) -> Double? {
            self == .temperature ? sample.cpu : sample.fan?.actual
        }

        func secondary(in sample: Telemetry) -> Double? {
            self == .temperature ? sample.gpu : sample.fan?.target
        }
    }

    struct Point {
        let date: Date
        let value: Double
        let segment: Int
    }

    let metric: Metric
    let duration: TimeInterval
    let samples: [Telemetry]
    let primary: [Point]
    let secondary: [Point]
    let xDomain: ClosedRange<Date>
    let yDomain: ClosedRange<Double>

    init?(history: [Telemetry], metric: Metric, duration: TimeInterval, historyBreaks: Set<Date> = []) {
        guard let end = history.last?.date else { return nil }
        self.metric = metric
        self.duration = duration
        let start = end.addingTimeInterval(-duration)
        xDomain = start...end.addingTimeInterval(1)
        // Keep a small margin for the line entering the left edge of the graph.
        let cutoff = start.addingTimeInterval(-4)
        var visible = history.filter { $0.date >= cutoff && $0.date <= end }
        if !zip(visible, visible.dropFirst()).allSatisfy({ $0.date <= $1.date }) {
            visible.sort { $0.date < $1.date }
        }
        samples = visible
        let rawPrimary = Self.points(from: visible, startingAfter: 0, historyBreaks: historyBreaks, value: metric.primary)
        let rawSecondary = Self.points(from: visible, startingAfter: rawPrimary.last?.segment ?? 0,
                                       historyBreaks: historyBreaks, value: metric.secondary)
        guard rawPrimary.count + rawSecondary.count > 2 else { return nil }
        let bucketWidth = (duration + 4) / 80
        primary = Self.renderingPoints(rawPrimary, startingAt: cutoff, bucketWidth: bucketWidth)
        secondary = Self.renderingPoints(rawSecondary, startingAt: cutoff, bucketWidth: bucketWidth)
        yDomain = Self.yRange(primary: rawPrimary, secondary: rawSecondary, metric: metric)
    }

    func nearestSample(to date: Date?) -> Telemetry? {
        guard let date else { return nil }
        var lower = 0
        var upper = samples.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if samples[middle].date < date { lower = middle + 1 } else { upper = middle }
        }
        if lower == 0 { return samples.first }
        if lower == samples.count { return samples.last }

        let before = samples[lower - 1]
        let after = samples[lower]
        return date.timeIntervalSince(before.date) <= after.date.timeIntervalSince(date) ? before : after
    }

    private static func points(from samples: [Telemetry], startingAfter firstSegment: Int,
                               historyBreaks: Set<Date>,
                               value: (Telemetry) -> Double?) -> [Point] {
        var points: [Point] = []
        points.reserveCapacity(samples.count)
        var last: Date?
        var segment = firstSegment
        for sample in samples {
            guard let value = value(sample) else {
                last = nil
                continue
            }
            if historyBreaks.contains(sample.date) || (last.map { sample.date.timeIntervalSince($0) > maxContinuityGap } ?? true) {
                segment += 1
            }
            points.append(Point(date: sample.date, value: value, segment: segment))
            last = sample.date
        }
        return points
    }

    private static func renderingPoints(_ points: [Point], startingAt start: Date, bucketWidth: TimeInterval) -> [Point] {
        guard points.count > 160 else { return points }

        func bucket(of point: Point) -> Int {
            Int(point.date.timeIntervalSince(start) / bucketWidth)
        }

        var result: [Point] = []
        result.reserveCapacity(164)
        var lastEmitted: Int?
        func append(_ index: Int) {
            guard index != lastEmitted else { return }
            result.append(points[index])
            lastEmitted = index
        }

        // Draw the two extrema in timestamp order. Keep both ends of each uninterrupted segment.
        var first = 0
        while first < points.count {
            let segment = points[first].segment
            let currentBucket = bucket(of: points[first])
            var low = first
            var high = first
            var end = first + 1
            while end < points.count && points[end].segment == segment && bucket(of: points[end]) == currentBucket {
                if points[end].value < points[low].value { low = end }
                if points[end].value > points[high].value { high = end }
                end += 1
            }
            if first == 0 || points[first - 1].segment != segment { append(first) }
            append(min(low, high))
            append(max(low, high))
            if end == points.count || points[end].segment != segment { append(end - 1) }
            first = end
        }
        return result
    }

    private static func yRange(primary: [Point], secondary: [Point], metric: Metric) -> ClosedRange<Double> {
        var minimum = Double.infinity
        var maximum = -Double.infinity
        for series in [primary, secondary] {
            for point in series {
                minimum = min(minimum, point.value)
                maximum = max(maximum, point.value)
            }
        }
        switch metric {
        case .temperature:
            let lower = min(minimum, max(20, floor((minimum - 4) / 5) * 5))
            let upper = ceil((maximum + 4) / 5) * 5
            let padding = max(0, (20 - (upper - lower)) / 2)
            return max(0, lower - padding)...(upper + padding)
        case .fan:
            let lower = max(0, min(1000, floor((minimum - 100) / 200) * 200))
            let upper = max(2200, ceil((maximum + 250) / 500) * 500)
            return lower...upper
        }
    }
}
