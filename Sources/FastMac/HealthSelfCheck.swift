import Foundation

enum HealthSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ title: String, _ pass: Bool, _ detail: String = "") {
            lines.append("\(pass ? "PASS" : "FAIL")  \(title)\(detail.isEmpty ? "" : ": \(detail)")")
        }
        let gb: Int64 = 1_073_741_824
        let memory = MemorySample(total: 16 * gb, app: 12 * gb, wired: 2 * gb,
                                  compressor: gb, free: gb, swapUsed: 4 * gb)
        let healthy = HealthSample(memory: memory, memoryPressure: .normal,
                                   diskFree: 200 * gb, diskTotal: 1000 * gb, thermalState: .nominal)
        check("comfortable status uses macOS pressure rather than RAM occupancy", healthy.status == .comfortable)
        check("existing swap does not claim active pressure", healthy.memoryStatus == .comfortable)
        check("normal kernel dispatch flag maps to normal", HealthMemoryPressure.fromKernelFlag(1) == .normal)
        check("warning kernel dispatch flag maps to warning", HealthMemoryPressure.fromKernelFlag(2) == .warning)
        check("critical kernel dispatch flag maps to critical", HealthMemoryPressure.fromKernelFlag(4) == .critical)
        check("unknown flags stay unavailable", HealthMemoryPressure.fromKernelFlag(0) == .unknown
              && HealthMemoryPressure.fromKernelFlag(7) == .unknown)

        var pressured = healthy
        pressured.memoryPressure = .critical
        check("critical OS pressure raises health status", pressured.status == .critical)
        let pressureActions = HealthRecommendations.make(sample: pressured)
        check("critical pressure recommends memory inspection",
              pressureActions.contains { $0.id == "memory-pressure" && $0.destination == .projects })
        var warning = healthy
        warning.memoryPressure = .warning
        check("warning OS pressure recommends review", warning.status == .attention)

        // Heavy swap: a small Mac paging constantly can still read "normal" pressure.
        func swapping(total: Int64, swap: Int64) -> HealthSample {
            var sample = healthy
            sample.memory = MemorySample(total: total, app: total / 2, wired: total / 8, compressor: total / 8, free: gb, swapUsed: swap)
            return sample
        }
        func heavySwap(_ sample: HealthSample) -> HealthRecommendation? {
            HealthRecommendations.make(sample: sample).first { $0.id == "heavy-swap" }
        }
        check("swap at a quarter of RAM raises nothing", heavySwap(healthy) == nil && healthy.swapLoad == .comfortable)
        let busy = swapping(total: 8 * gb, swap: Int64(4.8 * Double(gb)))
        check("swap above half of RAM recommends inspecting memory",
              busy.swapLoad == .attention && heavySwap(busy)?.destination == .projects && heavySwap(busy)?.urgency == .attention)
        check("heavy swap alone does not claim OS pressure or change the verdict", busy.memoryStatus == .comfortable && busy.status == .comfortable)
        check("swap beyond all of RAM is urgent", swapping(total: 8 * gb, swap: 9 * gb).swapLoad == .critical
              && heavySwap(swapping(total: 8 * gb, swap: 9 * gb))?.urgency == .critical)
        check("under 2 GB of swap is never reported, however small the RAM", swapping(total: 2 * gb, swap: Int64(1.9 * Double(gb))).swapLoad == .comfortable)
        check("a large Mac with modest swap is left alone", swapping(total: 64 * gb, swap: 20 * gb).swapLoad == .comfortable)
        var noSwapReading = busy
        noSwapReading.swapAvailable = false
        check("an unavailable swap reading is unknown, not a problem", noSwapReading.swapLoad == .unknown && heavySwap(noSwapReading) == nil)
        check("the swap recommendation states the measured figure", heavySwap(busy)?.detail.contains("60%") == true)

        var disk = healthy
        disk.diskFree = 4 * gb
        check("under 5 GB is urgent storage headroom", disk.storageStatus == .critical)
        disk.diskFree = 19 * gb; disk.diskTotal = 100 * gb
        check("absolute storage headroom threshold triggers", disk.storageStatus == .attention)
        disk.diskFree = 80 * gb; disk.diskTotal = 1000 * gb
        check("relative storage headroom threshold triggers", disk.storageStatus == .attention)
        disk.diskFree = 200 * gb; disk.diskTotal = 0
        check("failed volume reading stays unknown", disk.storageStatus == .unknown && disk.status == .unknown)

        var hot = healthy
        hot.thermalState = .serious
        check("serious thermal state recommends performance inspection",
              hot.status == .attention && HealthRecommendations.make(sample: hot).contains {
                  $0.id == "thermal" && $0.destination == .performance
              })
        hot.thermalState = .critical
        check("critical thermal state raises status", hot.status == .critical)

        var unavailable = healthy
        unavailable.memoryPressure = .unknown
        check("unavailable pressure never reports a fully comfortable Mac", unavailable.status == .unknown)
        check("unavailable pressure does not fabricate a memory problem",
              !HealthRecommendations.make(sample: unavailable).contains { $0.id == "memory-pressure" })
        unavailable.memoryAvailable = false
        unavailable.memoryPressure = .normal
        check("failed VM counters remain unknown despite a pressure signal", unavailable.memoryStatus == .unknown)
        unavailable.memoryPressure = .critical
        check("actual critical pressure wins over a failed VM counter read", unavailable.status == .critical)

        check("nothing is recommended before anything is measured", HealthRecommendations.make(sample: nil).isEmpty)
        check("a comfortable Mac gets no recommendations", HealthRecommendations.make(sample: healthy).isEmpty)
        var everything = pressured
        everything.memory = busy.memory; everything.thermalState = .critical; everything.diskFree = 4 * gb
        let all = HealthRecommendations.make(sample: everything)
        check("each measured problem is named once", all.count == 4 && Set(all.map(\.id)).count == 4, all.map(\.id).joined(separator: ", "))
        check("low storage leads to what can be cleaned", all.first { $0.id == "storage-headroom" }?.destination == .cleanup)
        check("statuses rank from comfortable to critical",
              [HealthStatus.comfortable, .unknown, .attention, .critical].map(\.priority) == [0, 1, 2, 3])
        check("monitor interval leaves idle headroom", HealthMonitor.interval == 15 && HealthMonitor.tolerance >= 3)

        // A single fixed-cost live sample exercises actual OS counters; unavailable
        // pressure is a supported outcome in sandboxes and on restricted versions.
        let before = ProcessInfo.processInfo.systemUptime
        let live = HealthProbe.sample()
        let milliseconds = (ProcessInfo.processInfo.systemUptime - before) * 1000
        check("cheap probe returns a recent timestamp", abs(live.sampledAt.timeIntervalSinceNow) < 5)
        check("cheap probe uses nonnegative memory and disk counters",
              live.memory.total >= 0 && live.memory.swapUsed >= 0 && live.diskFree >= 0 && live.diskTotal >= 0)
        // As read on a Mac with 8 GB, in hundredths. macOS counts 746 of the 800: the rest it set aside at startup.
        let small = MemorySample(total: 800, app: 339, wired: 149, compressor: 251, free: 7, fileBacked: 136)
        check("cached files are available, not in use", small.apps == 203 && small.available == 143 && small.used == 657, "\(small.used)")
        check("what macOS sets aside counts as its own", small.system == 203, "\(small.system)")
        for (name, one) in [("made-up", small), ("live", live.memory)] where one.wired > 0 {
            check("the parts of the \(name) memory bar add up to all of it", one.apps + one.system + one.compressor + one.available == one.total,
                  "\(fmt(one.used)) in use of \(fmt(one.total))")
        }
        check("cheap probe finishes within a generous idle budget", milliseconds < 200,
              String(format: "%.2f ms", milliseconds))
        lines.append(contentsOf: MainActor.assumeIsolated { monitorChecks() })
        return lines
    }

    @MainActor
    private static func monitorChecks() -> [String] {
        var lines: [String] = []
        func check(_ title: String, _ pass: Bool) { lines.append("\(pass ? "PASS" : "FAIL")  \(title)") }
        let monitor = HealthMonitor()
        check("constructing monitor performs no probe", monitor.sample == nil && !monitor.isMonitoring)
        monitor.start()
        check("start publishes one cheap initial reading", monitor.sample != nil && monitor.isMonitoring)
        monitor.start()
        check("repeated start remains active", monitor.isMonitoring)
        monitor.stop()
        check("stop disables background monitoring and preserves the last reading", !monitor.isMonitoring && monitor.sample != nil)
        monitor.refresh()
        check("manual refresh does not resume a paused monitor", !monitor.isMonitoring)
        return lines
    }
}
