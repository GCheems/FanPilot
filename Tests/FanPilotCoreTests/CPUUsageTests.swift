import Testing
@testable import FanPilotCore

struct CPUUsageTests {
    @Test func usageIncludesUserSystemAndNiceTime() {
        var usage = CPUUsageAccumulator()
        #expect(usage.percent(sinceLastSample: .init(user: 10, system: 20, idle: 60, nice: 10)) == nil)
        #expect(usage.percent(sinceLastSample: .init(user: 30, system: 30, idle: 120, nice: 20)) == 40)
        #expect(usage.percent(sinceLastSample: .init(user: 30, system: 30, idle: 220, nice: 20)) == 0)
        #expect(usage.percent(sinceLastSample: .init(user: 30, system: 130, idle: 220, nice: 20)) == 100)
    }

    @Test func rolloverKeepsDeltasValidAndReadFailureResetsTheBaseline() {
        var usage = CPUUsageAccumulator()
        let before = CPUUsageAccumulator.Ticks(user: .max - 9, system: 0, idle: 20, nice: 0)
        let after = CPUUsageAccumulator.Ticks(user: 10, system: 0, idle: 100, nice: 0)
        #expect(usage.percent(sinceLastSample: before) == nil)
        #expect(usage.percent(sinceLastSample: after) == 20)
        #expect(usage.percent(sinceLastSample: after) == nil)
        #expect(usage.percent(sinceLastSample: nil) == nil)
        #expect(usage.percent(sinceLastSample: before) == nil)
        #expect(usage.percent(sinceLastSample: after) == 20)
    }
}
