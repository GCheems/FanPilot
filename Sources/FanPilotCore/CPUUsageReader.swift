import Darwin

struct CPUUsageAccumulator {
    struct Ticks: Sendable {
        let user: UInt32
        let system: UInt32
        let idle: UInt32
        let nice: UInt32
    }

    private var previous: Ticks?

    mutating func percent(sinceLastSample ticks: Ticks?) -> Int? {
        let previous = self.previous
        self.previous = ticks
        guard let ticks, let previous else { return nil }

        let busy = UInt64(ticks.user &- previous.user) + UInt64(ticks.system &- previous.system)
            + UInt64(ticks.nice &- previous.nice)
        let total = busy + UInt64(ticks.idle &- previous.idle)
        guard total > 0 else { return nil }
        return Int((Double(busy) / Double(total) * 100).rounded())
    }
}

final class CPUUsageReader {
    private let host = mach_host_self()
    private var accumulator = CPUUsageAccumulator()
    private var epoch: UInt64?

    deinit { mach_port_deallocate(mach_task_self_, host) }

    func read(epoch: UInt64) -> Int? {
        if self.epoch != epoch {
            self.epoch = epoch
            accumulator = CPUUsageAccumulator()
        }

        typealias LoadInfo = host_cpu_load_info_data_t
        var info = LoadInfo()
        var count = mach_msg_type_number_t(MemoryLayout<LoadInfo>.size / MemoryLayout<integer_t>.size)
        let expectedCount = count
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(expectedCount)) { buffer in
                host_statistics(host, HOST_CPU_LOAD_INFO, buffer, &count)
            }
        }
        guard result == KERN_SUCCESS, count == expectedCount else {
            return accumulator.percent(sinceLastSample: nil)
        }
        let (user, system, idle, nice) = info.cpu_ticks
        return accumulator.percent(sinceLastSample: .init(user: user, system: system, idle: idle, nice: nice))
    }
}
