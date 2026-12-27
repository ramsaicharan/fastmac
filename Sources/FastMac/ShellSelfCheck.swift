import Foundation

/// Saving and comparing past scans, including damaged files, and the cost of one background reading.
enum ShellSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        checkHistory(&lines)
        checkFDA(&lines)
        checkMenuBarCost(&lines)
        return lines
    }

    private static func record(_ lines: inout [String], _ ok: Bool, _ label: String, _ detail: String = "") {
        let tag = ok ? "PASS" : "FAIL"
        lines.append("\(tag) \(label)" + (detail.isEmpty ? "" : " — \(detail)"))
    }

    // MARK: History

    private static func checkHistory(_ lines: inout [String]) {
        // Exercise the production persistence code in an isolated temporary repository.
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("fastmac-history-selfcheck-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            record(&lines, false, "history: creates an isolated test repository", error.localizedDescription)
            return
        }
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = HistoryEntry(id: "selftest-a", root: "/tmp/selftest", bytes: 1000, files: 10,
                             dirs: 2, elapsed: 1, scannedAt: Date(timeIntervalSince1970: 1000),
                             diskFreeAtScan: 500, diskTotalAtScan: 2000,
                             children: [HistoryChild(name: "x", path: "/tmp/selftest/x", bytes: 600),
                                        HistoryChild(name: "y", path: "/tmp/selftest/y", bytes: 400)])
        let b = HistoryEntry(id: "selftest-b", root: "/tmp/selftest", bytes: 1500, files: 12,
                             dirs: 2, elapsed: 1, scannedAt: Date(timeIntervalSince1970: 2000),
                             diskFreeAtScan: 300, diskTotalAtScan: 2000,
                             children: [HistoryChild(name: "x", path: "/tmp/selftest/x", bytes: 900),
                                        HistoryChild(name: "z", path: "/tmp/selftest/z", bytes: 600)])
        History.write(a, directory: directory)
        History.write(b, directory: directory)
        let loaded = History.loadAll(directory: directory)
        let gotA = loaded.first { $0.id == "selftest-a" }
        let gotB = loaded.first { $0.id == "selftest-b" }
        record(&lines, loaded.count == 2 && gotA?.bytes == 1000 && gotB?.bytes == 1500,
               "history: round-trips saved entries")
        record(&lines, loaded.map(\.id) == [a.id, b.id], "history: loads oldest scan first")

        let diff = History.diff(a, b)
        let x = diff.first { $0.path == "/tmp/selftest/x" }
        let y = diff.first { $0.path == "/tmp/selftest/y" }
        let z = diff.first { $0.path == "/tmp/selftest/z" }
        record(&lines, x?.status == .grew && x?.delta == 300, "history diff: grew folder detected")
        record(&lines, y?.status == .vanished, "history diff: vanished folder detected")
        record(&lines, z?.status == .appeared, "history diff: appeared folder detected")

        // Malformed / truncated file must be skipped, never crash loadAll().
        let garbageURL = directory.appendingPathComponent("selftest-garbage.json")
        do {
            try Data("{ not json".utf8).write(to: garbageURL, options: .atomic)
            try Data().write(to: directory.appendingPathComponent("selftest-empty.json"), options: .atomic)
        } catch {
            record(&lines, false, "history: writes malformed test fixtures", error.localizedDescription)
            return
        }
        let survivedLoad = History.loadAll(directory: directory)
        record(&lines, survivedLoad.count == 2 && survivedLoad.contains { $0.id == a.id },
               "history: skips malformed and empty files alongside good ones")

        var future = a
        future.id = "selftest-future"
        future.version = HistoryEntry.currentVersion + 1
        History.write(future, directory: directory)
        record(&lines, History.loadAll(directory: directory).count == 2,
               "history: skips future-version entries")
        History.delete(a, directory: directory)
        let afterDelete = History.loadAll(directory: directory)
        record(&lines, afterDelete.count == 1 && afterDelete.first?.id == b.id,
               "history: deletes only the selected entry")
    }

    // MARK: FDA

    private static func checkFDA(_ lines: inout [String]) {
        // Can only confirm it runs to completion without crashing or throwing — the
        // true/false answer is a property of this machine's actual TCC grant, which
        // a headless check cannot control.
        _ = FullDiskAccess.check()
        record(&lines, true, "onboarding: FDA probe completes without crashing")
    }

    // MARK: Menu bar cost

    private static func checkMenuBarCost(_ lines: inout [String]) {
        let iterations = 50
        var total: Double = 0
        var minV = Double.greatestFiniteMagnitude
        var maxV: Double = 0
        for _ in 0..<iterations {
            let t0 = DispatchTime.now()
            _ = HealthProbe.sample()
            let dt = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
            total += dt
            minV = min(minV, dt); maxV = max(maxV, dt)
        }
        let avg = total / Double(iterations)
        // Generous bound: this is two syscalls (host_statistics64 + statfs) with no
        // filesystem walk. A regression into real I/O would blow well past this.
        record(&lines, avg < 20, "menubar: per-tick sample cost is cheap",
              String(format: "avg %.3fms  min %.3fms  max %.3fms  over %d ticks", avg, minV, maxV, iterations))
    }
}
