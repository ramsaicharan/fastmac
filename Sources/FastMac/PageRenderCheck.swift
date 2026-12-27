import AppKit
import SwiftUI

/// Draws the pages with made-up data, in light and dark, so a change can be looked at without
/// opening the app. Nothing on this Mac is scanned, stopped or deleted.
@MainActor
enum PageRenderCheck {
    private static let gib: Int64 = 1 << 30
    private static let mib: Int64 = 1 << 20

    /// `scale` 2 makes Retina pictures for the README; the check uses 1.
    static func run(outputDirectory: String, scale: CGFloat = 1) -> [String] {
        let directory = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return ["FAIL page drawing folder: \(error.localizedDescription)"] }
        var lines: [String] = []
        func draw<V: View>(_ name: String, _ content: V, width: CGFloat = 960, height: CGFloat) {
            for dark in [false, true] {
                lines += Drawing.render(name: "\(name)-\(dark ? "dark" : "light")", content: content.frame(maxHeight: .infinity, alignment: .top).background(DS.Palette.canvas), dark: dark,
                                        directory: directory, width: width, height: height, scale: scale)
            }
        }
        func wait(_ what: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !what(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        let now = Date()

        // Overview, Memory
        let health = HealthMonitor(fixtureSample: Fixtures.health(at: now, diskFree: 19 * gib), isMonitoring: true)
        let ledger = LedgerMonitor(read: nil)
        ledger.seed(Fixtures.ledger(now: now))
        let items = Fixtures.cleanItems()
        let storage = StorageWatch(persists: false, startsTimers: false,
            engine: .init(look: { items }, clean: { _, _ in .init() }, free: { 0 }, profiles: { [] }))
        storage.cleaning.settle(CleanSummary(at: now, items: items))
        draw("overview", OverviewView(health: health, storage: storage, ledger: ledger).snapshotContent, height: 900)
        draw("memory", MemoryView(health: health, ledger: ledger, refreshes: false, open: ["\(ledger.ledger!.owners[0].kind)"]).snapshotContent, height: 900)

        // Over time
        let apps = [ActivityAppSnapshot(id: "fixture-browser", name: "Example Browser", cpuPercent: 120, rss: 2 * gib, processCount: 12, footprint: 3 * gib),
                    ActivityAppSnapshot(id: "fixture-editor", name: "Example Editor", cpuPercent: 8, rss: 512 * mib, processCount: 4, footprint: 900 * mib)]
        let samples: [ActivitySnapshot] = (0..<48).map { (i: Int) -> ActivitySnapshot in
            let at = now.addingTimeInterval(Double(i - 47) * 60)
            let cpu: Double = 24 + 14 * sin(Double(i) / 5)
            let swap = Int64(i) * 120 * mib + 2 * gib
            return ActivitySnapshot(sampledAt: at, sessionID: i < 20 ? "fixture-before-pause" : "fixture-after-pause",
                cpuPercent: cpu, memoryUsed: 11 * gib, memoryTotal: 16 * gib, swapUsed: swap,
                memoryPressure: "normal", diskFree: 40 * gib, diskTotal: 460 * gib, diskReadRate: 400_000, diskWriteRate: 40_000,
                networkDownloadRate: 300_000, networkUploadRate: 120_000, networkScope: "Fixture interface", batteryPercent: 78,
                gpuPercent: nil, thermalState: "Normal", readableProcesses: 64, listedProcesses: 90, apps: apps)
        }
        let activity = ActivityMonitor(allowsPersistence: false, initialHistory: samples,
            initialBookmarks: [ActivityBookmark(note: "The build got slow here", snapshot: samples[30])])
        draw("over-time", ActivityView(activity: activity).snapshotContent, height: 1_000)

        // Clean, and the sheet that asks
        let checks = WorthChecking(analyzers: Fixtures.worthChecking)
        checks.look(); wait { !checks.looking }
        storage.cleaning.open(.window); wait { storage.cleaning.phase == .ready }
        draw("clean", CleanScreen(center: storage.cleaning, checks: checks, startsAutomatically: false) { _ in }.snapshotContent, height: 900)
        lines += deleteSheets { draw($0, $1, width: $2, height: $3) }

        // AI models, Processes, Past scans, Startup, System
        draw("ai-models", AIStorageView(store: AppStore(), service: AIStorageService(home: "/fixture", report: Fixtures.models(now: now))).snapshotContent, height: 760)
        draw("processes", PerfView(service: Fixtures.processes(now: now)).snapshotContent, height: 900)
        let copies = AppStore()
        copies.duplicates = Fixtures.copies()
        draw("extra-copies", DuplicatesView(scrolls: false).environmentObject(copies), height: 420)
        draw("past-scans", HistoryView(entries: Fixtures.scans(now: now)).snapshotContent, height: 760)
        draw("startup", StartupView(service: Fixtures.startup(), automaticallyScans: false).snapshotContent, height: 700)
        draw("system", SystemView(model: Fixtures.system(), automaticallyReads: false).snapshotContent, height: 640)

        // The strip above a scan, and the access sheet
        let disk = DiskOverview(name: "Macintosh HD", capacity: 460 * gib, free: 29 * gib, purgeable: 10 * gib,
            volumes: [.init(name: "Preboot", role: "Preboot", used: 10 * gib), .init(name: "VM", role: "VM", used: 3 * gib)])
        func scanned(_ path: String, bytes: Int64, errors: Int) -> ScanResult {
            let root = FSNode(name: Scanner.displayName(forRoot: path), path: path, isDir: true)
            root.size = bytes
            return ScanResult(root: root, bytes: bytes, files: 3_100_000, dirs: 640_000, errors: errors, elapsed: 58, bigFiles: [], bySize: [:], disk: disk)
        }
        draw("disk-overview-whole", DiskOverviewBar(result: scanned("/", bytes: 347 * gib, errors: 953), disk: disk, onScanMac: {}), height: 90)
        draw("disk-overview-home", DiskOverviewBar(result: scanned(NSHomeDirectory(), bytes: 235 * gib, errors: 0), disk: disk, onScanMac: {}), height: 90)
        draw("welcome", OnboardingView(onDismiss: {}), width: 440, height: 330)
        for (reason, status) in [(FullDiskAccessPrompt.beforeScan, FullDiskAccess.Status.denied), (.afterScan, .denied), (.granted, .granted)] {
            draw("full-disk-access-\(reason.rawValue)", FullDiskAccessSheet(reason: reason, initialStatus: status, polls: false,
                onScan: {}, onScanWithout: {}, onClose: {}), width: 620, height: reason == .granted ? 260 : 520)
        }
        lines.append("NOTE pickers, text fields and scroll views are left out of drawings; --navigation-check hosts them in a real window")
        return lines
    }

    /// Real files are needed to make a request, so these are three empty ones in a folder of
    /// their own. Nothing is ever done with the answer.
    private static func deleteSheets(_ draw: (String, AnyView, CGFloat, CGFloat) -> Void) -> [String] {
        let folder = NSTemporaryDirectory() + "fastmac-page-drawing-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let names: [(String, Int64)] = [("node_modules", 1_900 * mib), ("Screen Recording.mov", 640 * mib), ("old-installer.dmg", 310 * mib)]
        for (index, one) in names.enumerated() {
            let path = folder + "/" + one.0
            if index == 0 { try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true) }
            else { FileManager.default.createFile(atPath: path, contents: nil) }
        }
        let targets = names.compactMap { Remover.Target(folder + "/" + $0.0, bytes: $0.1) }
        guard targets.count == 3 else { return ["FAIL the delete sheet's made-up files could not be made"] }
        func sheet(_ request: RemovalRequest) -> AnyView { AnyView(DeleteSheet(request: request, scrolls: false) { _ in }) }
        draw("delete-one", sheet(.init(targets: [targets[0]])), 480, 250)
        draw("delete-some", sheet(.init(targets: targets, refused: [("Photos Library.photoslibrary", "a photo, music or video library")])), 480, 380)
        let kept = folder + "/Documents/old-installer.dmg"
        let twins = [Remover.Target(folder + "/" + names[1].0, bytes: names[1].1, copyOf: folder + "/Screen Recording 2.mov"), Remover.Target(folder + "/" + names[2].0, bytes: names[2].1, copyOf: kept)].compactMap { $0 }
        draw("delete-copies", sheet(.init(targets: twins)), 480, 300)
        draw("delete-some-to-trash", sheet(.init(targets: targets, trashOnly: "“node_modules” can only go to the Trash. Leave it out to delete the rest right away.",
                                                 reasons: [targets[0].path: "“notes.key” inside it (a presentation)"])), 480, 340)
        draw("delete-trash-only", sheet(.init(targets: [targets[2]], trashOnly: "The data was matched by name, so an app goes to the Trash, where you can still put it back.")), 480, 250)
        draw("delete-bar", AnyView(VStack(spacing: 0) {
            RemovalBar(removing: Removing(forGood: true, count: 3, goal: 2_850 * mib, done: 1_700 * mib, isTaking: false), outcome: nil) {}
            RemovalBar(removing: nil, outcome: "Deleted 3 items, 2.8 GiB. 41.2 GiB free now.") {}
        }), 960, 90)
        return ["PASS the delete sheet was drawn, and never answered"]
    }

}

/// Made-up readings shared by the drawings. No real app, project or path appears in them.
@MainActor
enum Fixtures {
    private static let gib: Int64 = 1 << 30
    private static let mib: Int64 = 1 << 20

    static func health(at: Date, pressure: HealthMemoryPressure = .normal, diskFree: Int64 = 128 << 30) -> HealthSample {
        HealthSample(memory: MemorySample(total: 16 * gib, app: 10 * gib, wired: 2 * gib, compressor: 2 * gib, free: 2 * gib, fileBacked: 3 * gib,
                                          purgeable: 300 * mib, swapUsed: 3 * gib, swapTotal: 4 * gib, at: at),
                     memoryPressure: pressure, diskFree: diskFree, diskTotal: 512 * gib, thermalState: .nominal, sampledAt: at)
    }

    static func cleanItems() -> [CleanItem] {
        [
            CleanItem(id: "tests", kind: .testCache, title: "Old test cache in Game", detail: "Made for files that no longer exist, mostly in removed project copies. No test can use it again.",
                      place: "/fixture", bytes: 13 * gib, count: 270_000, ticked: true, work: .folders([])),
            CleanItem(id: "profiles", kind: .browserProfiles, title: "474 browser profiles left by tests", detail: "Throwaway profiles in your temporary folders. No browser has them open.",
                      place: "/fixture", bytes: 21 * gib, count: 474, estimated: true, ticked: true, work: .folders([])),
            CleanItem(id: "chrome", kind: .cache, title: "Chrome cache", detail: "Changed today.", place: "/fixture", bytes: 2 * gib, count: 1,
                      ticked: true, blocked: "Quit Google Chrome first", work: .folders([])),
            CleanItem(id: "npm", kind: .cache, title: "npm downloads", detail: "Changed today. The next install downloads packages again.", place: "/fixture",
                      bytes: 800 * mib, count: 1, ticked: false, work: .folders([])),
        ]
    }

    static func copies() -> [DupeGroup] {
        [
            DupeGroup(size: 1_300 * mib, paths: ["/Users/example/Movies/Trip.mov", "/Users/example/Downloads/Trip.mov", "/Users/example/Downloads/Trip (1).mov"]),
            DupeGroup(size: 210 * mib, paths: ["/Users/example/Game/assets/map.bin", "/Users/example/Site/assets/map.bin"],
                      stays: ["/Users/example/Game/assets/map.bin", "/Users/example/Site/assets/map.bin"]),
        ]
    }

    static func ledger(now: Date) -> Ledger {
        func process(_ pid: pid_t, _ name: String, hours: Double, bytes: Int64, folder: String, ports: [Int] = [], connected: [Int] = []) -> Ledger.Process {
            Ledger.Process(identity: ProcessIdentity(pid: pid, uid: getuid(), startedSeconds: UInt64(now.timeIntervalSince1970 - hours * 3_600), startedMicroseconds: 0, path: "/usr/local/bin/" + name),
                           parent: 1, folder: folder, bytes: bytes, ports: ports, links: connected.map { .init(kind: .here, own: UInt64($0), other: 60_000) })
        }
        let game = "/Users/example/Game", copies = game + "/.claude/worktrees/"
        var ledger = Ledger.build([
            process(1_001, "node", hours: 26, bytes: 931 * mib, folder: copies + "bicycles", ports: [5406]),
            process(1_002, "node", hours: 4, bytes: 855 * mib, folder: copies + "motorbikes", ports: [5414]),
            process(1_003, "node", hours: 1, bytes: 1_020 * mib, folder: game, ports: [5290], connected: [5290]),
            process(1_004, "claude", hours: 9, bytes: 1_400 * mib, folder: game), process(1_005, "claude", hours: 2, bytes: 700 * mib, folder: copies + "bicycles"),
            process(1_006, "esbuild", hours: 9, bytes: 90 * mib, folder: game),
        ], home: "/Users/example", now: now, project: { _ in game }, isGone: { _ in false })
        for index in ledger.servers.indices { ledger.servers[index].quietSince = now.addingTimeInterval(-3 * 3_600) }
        return ledger
    }

    nonisolated static let worthChecking: [Categories.Analyzer] = [
        ("phones", { CategoryGroup(id: "phones", name: "Phone backups", icon: "iphone", explanation: "Often the only copy of a phone's data.",
            findings: [.init(id: "p", title: "Example iPhone", detail: "Backed up 4 months ago.", paths: ["/fixture/backup"], size: 38 << 30)], unreadablePaths: [], elapsed: 0) }),
        ("copies", { CategoryGroup(id: "copies", name: "Old project files", icon: "folder", explanation: "Test runs, captures and copies agents left behind.",
            findings: [.init(id: "a", title: "Game: 12 older test runs", detail: "The newest 3 stay.", paths: ["/fixture/runs"], size: 6 << 30)], unreadablePaths: [], elapsed: 0) }),
        ("installers", { CategoryGroup(id: "installers", name: "Installers in Downloads", icon: "shippingbox", explanation: "Disk images of apps you already installed.",
            findings: [.init(id: "i", title: "Example Editor.dmg", detail: "The app is installed.", paths: ["/fixture/a.dmg"], size: 900 << 20)], unreadablePaths: [], elapsed: 0) }),
    ]

    static func models(now: Date) -> AIStorageReport {
        func footprint(_ id: String, _ bytes: Int64, files: Int, items: [(String, Int64)] = []) -> AIStorageFootprint? {
            guard let source = AIStorageSource.defaults.first(where: { $0.id == id }) else { return nil }
            let path = "/fixture/" + source.relativePath
            return AIStorageFootprint(source: source, path: path, status: .complete, allocated: bytes, logical: bytes, transientBytes: 0, files: files, skippedLinks: 0, issues: [],
                items: items.map { AIStorageItem(sourceID: id, path: path + "/" + $0.0, name: $0.0, kind: source.kind, allocated: $0.1, logical: $0.1, device: 1, inode: 1,
                                                 containsDownload: false, complete: true, eligible: true, explanation: "") })
        }
        let sources = [footprint("lmstudio", 9 * gib, files: 3, items: [("example-7b-q4.gguf", 5 * gib), ("example-4b-q8.gguf", 4 * gib)]),
                       footprint("ollama", 6 * gib, files: 9), footprint("claude-history", 2 * gib, files: 4_210), footprint("codex-sessions", 700 * mib, files: 900)]
        return AIStorageReport(sources: sources.compactMap { $0 }, scannedAt: now, elapsed: 1, cancelled: false, reachedLimit: false)
    }

    static func processes(now: Date) -> PerfService {
        let service = PerfService()
        service.system = SystemSnapshot(coreCount: 8, loadAvg1: 5.2, loadAvg5: 4.1, loadAvg15: 3.9, uptime: 3 * 86_400 + 7_200,
                                        systemUserPercent: 38, systemSystemPercent: 12, systemIdlePercent: 50, cpuAvailable: true)
        service.cpuHistory = (0..<60).map { (i: Int) -> Double in 45 + 20 * sin(Double(i) / 7) }
        service.advisories = ["Example Browser has kept more than one core busy for a while."]
        let rows: [(String, String, Double, Int64)] = [("Example Browser Helper", "Example Browser", 124, 1_900 * mib), ("node", "Terminal", 61, 930 * mib),
                                                       ("Example Editor", "Example Editor", 18, 1_020 * mib), ("mds_stores", "mds_stores", 4, 210 * mib)]
        service.procs = rows.enumerated().map { (index: Int, one: (String, String, Double, Int64)) -> PerfProcSample in
            PerfProcSample(pid: pid_t(900 + index), ppid: 1, comm: one.0, appName: one.1, path: "/fixture/" + one.0, uid: getuid(), owned: index < 3, rss: one.3,
                           cpuPercent: one.2, cpuCores: one.2 / 100, lifetimeCPUSeconds: 90, diskRead: nil, diskWrite: nil, appKey: one.1)
        }
        service.groups = rows.enumerated().map { (index: Int, one: (String, String, Double, Int64)) -> PerfAppGroup in
            let pids: [pid_t] = index == 0 ? [900, 910, 911] : [pid_t(900 + index)]
            return PerfAppGroup(name: one.1, pids: pids, cpuPercent: one.2, rss: one.3, diskRead: nil, diskWrite: nil, lifetimeCPUSeconds: 90, appKey: one.1)
        }
        service.lastUpdated = now
        return service
    }

    static func scans(now: Date) -> [HistoryEntry] {
        (0..<6).map { i in
            let step = Int64(i)
            return HistoryEntry(id: "fixture-\(i)", root: "/Users/example", bytes: (180 + 6 * step) * gib, files: 900_000, dirs: 120_000, elapsed: 14,
                scannedAt: now.addingTimeInterval(Double(i - 5) * 86_400 * 2), diskFreeAtScan: (60 - 8 * step) * gib, diskTotalAtScan: 460 * gib,
                children: [HistoryChild(name: "Documents", path: "/Users/example/Documents", bytes: (70 + 5 * step) * gib),
                           HistoryChild(name: "Library", path: "/Users/example/Library", bytes: (52 + step) * gib),
                           HistoryChild(name: "Movies", path: "/Users/example/Movies", bytes: (30 - step) * gib)])
        }
    }

    static func startup() -> StartupService {
        let service = StartupService()
        func item(_ label: String, _ owner: String, _ domain: StartupDomain, program: String?) -> StartupItem {
            StartupItem(label: label, domain: domain, plistPath: "/fixture/\(label).plist", programPath: program, programArguments: [], runAtLoad: true, keepAlive: false,
                        startInterval: nil, watchesPaths: false, legacyDisabledKey: false, unreadable: false, owner: owner)
        }
        service.items = [item("com.example.updater", "Example Updater", .userAgent, program: "/bin/ls"), item("com.example.sync", "Example Sync", .globalAgent, program: "/bin/ls"),
                         item("com.removed.helper", "Removed App", .userAgent, program: nil), item("com.gone.daemon", "Gone App", .daemon, program: nil)]
        return service
    }

    static func system() -> SystemModel {
        SystemModel(network: .init(downloadBytesPerSecond: 2_000_000, uploadBytesPerSecond: 120_000, status: ""),
                    battery: .init(present: true, percent: 78, isCharging: false, isOnBattery: true, healthPercent: 92, cycleCount: 140, detail: ""),
                    gpu: .init(utilizationPercent: 12, deviceCount: 1, detail: ""),
                    sleep: .init(available: true, assertions: [.init(pid: 1, processName: "Example Video", assertionID: "0x1", kind: "PreventUserIdleDisplaySleep", duration: "00:42:10")], message: ""),
                    docker: .init(contextName: "example", containers: [
                        .init(id: "a", name: "example-api", image: "example:local", state: "running", status: "Up 1 hour", ports: "", cpuPercent: 12, memoryUsage: "128 MiB / 2 GiB"),
                        .init(id: "b", name: "example-db", image: "postgres:17", state: "exited", status: "Exited 2 days ago", ports: "")], message: ""))
    }
}
