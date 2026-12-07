import Darwin

actor ApplicationCPUReader {
    struct ProcessTime {
        let start: UInt64
        let cpuTicks: UInt64

        func delta(since previous: Self?) -> UInt64? {
            guard let previous, start == previous.start, cpuTicks >= previous.cpuTicks else { return nil }
            return cpuTicks - previous.cpuTicks
        }
    }

    private struct Snapshot {
        let uptime: UInt64
        let times: [pid_t: ProcessTime]
    }

    private var previous: Snapshot?

    /// Returns CPU use by bundle path, where 1.0 represents one fully busy logical core.
    func read(applications: [pid_t: String]) -> [String: Double]? {
        let pids = Set(userProcessIDs()).union(applications.keys)
        // Darwin reports process CPU time in Mach absolute-time units.
        let uptime = mach_absolute_time()
        var times: [pid_t: ProcessTime] = [:]
        for pid in pids {
            if Task.isCancelled { return nil }
            times[pid] = processTime(for: pid)
        }

        let prior = previous
        previous = Snapshot(uptime: uptime, times: times)
        guard let prior, uptime > prior.uptime else { return nil }

        let elapsed = Double(uptime - prior.uptime)
        let bundles = Set(applications.values)
            .map { path in (path: path, prefix: path.hasSuffix("/") ? path : path + "/") }
            .sorted { $0.prefix.count > $1.prefix.count }
        var cpuUse: [String: Double] = [:]
        for (pid, time) in times {
            if Task.isCancelled { return nil }
            guard let delta = time.delta(since: prior.times[pid]) else { continue }
            if let bundle = applications[pid] {
                cpuUse[bundle, default: 0] += Double(delta) / elapsed
            } else if delta > 0, let path = executablePath(for: pid),
                      let bundle = bundles.first(where: { path.hasPrefix($0.prefix) }) {
                // A helper can run from a nested bundle inside the main app (for example, Chromium renderers).
                cpuUse[bundle.path, default: 0] += Double(delta) / elapsed
            }
        }
        return cpuUse
    }

    private func userProcessIDs() -> [pid_t] {
        let uid = geteuid()
        let stride = MemoryLayout<pid_t>.stride
        let estimatedBytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard estimatedBytes > 0 else { return [] }

        var capacity = Int(estimatedBytes) / stride + 32
        while !Task.isCancelled {
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytes = pids.withUnsafeMutableBytes { buffer in
                proc_listpids(UInt32(PROC_UID_ONLY), uid, buffer.baseAddress, Int32(buffer.count))
            }
            guard bytes > 0 else { return [] }
            let count = Int(bytes) / stride
            if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
            capacity *= 2
        }
        return []
    }

    private func processTime(for pid: pid_t) -> ProcessTime? {
        var usage = rusage_info_v0()
        let status = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V0, $0)
            }
        }
        guard status == 0 else { return nil }
        return ProcessTime(start: usage.ri_proc_start_abstime, cpuTicks: usage.ri_user_time + usage.ri_system_time)
    }

    private func executablePath(for pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is a C expression that Swift does not import.
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = path.withUnsafeMutableBytes { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count))
        }
        guard count > 0 else { return nil }
        return String(decoding: path.prefix(Int(count)).prefix { $0 != 0 }, as: UTF8.self)
    }
}
