import SwiftUI

let args = CommandLine.arguments
if let code = Command.run(args) { exit(code) }

// `swift run FastMac --bench <path>` measures the scanner without opening a window.
if args.count >= 2, args[1] == "--diagnose-apps" {
    do { try PerformanceDiagnostic.run(seconds: args.count > 2 ? Int(args[2]) ?? 60 : 60) }
    catch { fputs("Diagnosis failed: \(error.localizedDescription)\n", stderr); exit(1) }
    exit(0)
}
if args.count >= 2, args[1] == "--bench" {
    let target = args.count >= 3 ? args[2] : NSHomeDirectory()
    FolderReader.usesTheUsualWay = args.count >= 4 && args[3] == "stat"
    let p = ScanProgress()
    let s = Scanner(progress: p)
    let t0 = Date()
    let r = s.scan(root: target)
    let wall = Date().timeIntervalSince(t0)
    print("""
      root      \(r.root.path)
      bytes     \(fmt(r.bytes))
      files     \(fmtCount(r.files))
      dirs      \(fmtCount(r.dirs))
      errors    \(fmtCount(r.errors))
      shared    \(fmt(r.root.shared)) of the bytes above are shared with clones
      elapsed   \(String(format: "%.2f", wall))s  (\(fmtCount(Int(Double(r.files)/wall)))/s)
      big(50MB+) \(fmtCount(r.bigFiles.count))
      dup groups \(fmtCount(r.bySize.count))
      top:
    """)
    for c in r.root.children.prefix(8) {
        print("        \(fmt(c.size).padding(toLength: 10, withPad: " ", startingAt: 0))\(c.name)")
    }
    if let disk = DiskOverviewProbe.read() {
        print("      disk \(disk.name): \(fmt(disk.used)) used of \(fmt(disk.capacity)); purgeable \(fmt(disk.purgeable))")
        for s in disk.segments(scannedPath: r.root.path, scannedBytes: r.bytes) {
            print("        \(fmt(s.bytes).padding(toLength: 10, withPad: " ", startingAt: 0))\(s.kind.rawValue)")
        }
    }
    exit(0)
}

if args.count >= 2, args[1] == "--mem" {
    let m = MemoryProbe.sample()
    print("""
      total       \(fmt(m.total))
      app         \(fmt(m.app))
      wired       \(fmt(m.wired))
      compressor  \(fmt(m.compressor))  holds \(fmt(m.stored))  (\(String(format: "%.1f", m.ratio))x)
      free        \(fmt(m.free))
      swap        \(fmt(m.swapUsed)) of \(fmt(m.swapTotal))
      RAM estimate \(String(format: "%.0f", m.estimatedLoadPercent))%  — \(m.verdict)
      top:
    """)
    for p in MemoryProbe.processes(limit: 6) {
        print("        \(fmt(p.rss).padding(toLength: 10, withPad: " ", startingAt: 0))\(p.count) proc  \(p.name)")
    }
    exit(0)
}

if args.count >= 2, args[1] == "--e2e" {
    E2E.run(args.count >= 3 ? args[2] : nil)
    exit(0)
}

if args.count >= 2, args[1] == "--selftest" {
    SelfTest.run()
    exit(0)
}

// Headless entry points for the feature areas. Each prints PASS/FAIL lines and exits
// non-zero on failure, so the whole app stays verifiable without opening a window.
func runChecks(_ title: String, _ lines: [String]) -> Never {
    print("\n\(title)")
    for l in lines { print("  " + l) }
    let failed = lines.filter { $0.hasPrefix("FAIL") }.count
    print(failed == 0 ? "\nALL PASS (\(lines.count) checks)\n" : "\n\(failed) FAILED\n")
    exit(failed == 0 ? 0 : 1)
}

if args.count >= 2, args[1] == "--render-check" {
    _ = NSApplication.shared
    let output = args.count >= 3 ? args[2] : ".verification/pages"
    runChecks("PAGES", MainActor.assumeIsolated { PageRenderCheck.run(outputDirectory: output) })
}
if args.count >= 2, args[1] == "--quick-actions-check" {
    runChecks("QUICK ACTIONS", QuickActionsSelfCheck.run())
}
if args.count >= 2, args[1] == "--layout-check" {
    runChecks("BOUNDED LAYOUT", LayoutSelfCheck.run())
}
if args.count >= 2, args[1] == "--navigation-check" {
    _ = NSApplication.shared
    exit(Int32(MainActor.assumeIsolated { NavigationSelfCheck.run(only: args.count >= 3 ? args[2] : nil, pictures: args.count >= 4 ? args[3] : nil) }))
}
if args.count >= 2, args[1] == "--quick-panel-check" {
    runChecks("QUICK ACTIONS PLACEMENT", QuickActionsPanelSelfCheck.run())
}
if args.count >= 3, args[1] == "--quick-panel-native-check" {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    Task { @MainActor in
        runChecks("QUICK ACTIONS FULL SCREEN", await QuickActionsPanelSelfCheck.runNative(
            fixtureExecutable: URL(fileURLWithPath: args[2])))
    }
    application.run()
}
if args.count >= 2, args[1] == "--quick-actions-render-check" {
    _ = NSApplication.shared
    let output = args.count >= 3 ? args[2] : ".verification/quick-actions"
    runChecks("QUICK ACTIONS RENDERING", MainActor.assumeIsolated { QuickActionsRenderCheck.run(outputDirectory: output) })
}
if args.count >= 2, args[1] == "--menu-check" {
    _ = NSApplication.shared
    let output = args.count >= 3 ? args[2] : ".verification/menu"
    runChecks("MENU APPEARANCE", MainActor.assumeIsolated { MenuBarSelfCheck.run(outputDirectory: output) })
}
// Retina renders of fixture data for docs/screenshots. No personal data is read.
if args.count >= 3, args[1] == "--readme-screenshots" {
    _ = NSApplication.shared
    runChecks("README SCREENSHOTS", MainActor.assumeIsolated {
        QuickActionsRenderCheck.run(outputDirectory: args[2], scale: 2)
            + PageRenderCheck.run(outputDirectory: args[2], scale: 2)
    })
}
if args.count >= 2, args[1] == "--priv-check"    { runChecks("PRIVILEGED ACTIONS", PrivilegedSelfCheck.run()) }
if args.count >= 2, args[1] == "--risk-check"    { runChecks("RISK VOCABULARY", RiskSelfCheck.run()) }
if args.count >= 2, args[1] == "--helpers-check" { runChecks("HELPERS AND HISTORY PROTECTION", AppHelpersSelfCheck.run()) }
if args.count >= 2, args[1] == "--startup-check" { runChecks("STARTUP", StartupSelfCheck.run()) }
if args.count >= 2, args[1] == "--perf-check"    { runChecks("PERFORMANCE", PerfSelfCheck.run()) }
if args.count >= 2, args[1] == "--category-check" { runChecks("CATEGORIES", CategorySelfCheck.run()) }
if args.count >= 2, args[1] == "--maint-check"   { runChecks("MAINTENANCE", MaintSelfCheck.run()) }
if args.count >= 2, args[1] == "--shell-check"   { runChecks("APP SHELL", ShellSelfCheck.run()) }
if args.count >= 2, args[1] == "--health-check"  { runChecks("MAC HEALTH", HealthSelfCheck.run()) }
if args.count >= 2, args[1] == "--ai-storage-check" { runChecks("AI STORAGE", AIStorageSelfCheck.run()) }
if args.count >= 2, args[1] == "--process-action-check" { runChecks("PROCESS ACTIONS", ProcessActionSelfCheck.run()) }
if args.count >= 2, args[1] == "--history-check" { runChecks("SCAN HISTORY", HistorySelfCheck.run()) }
if args.count >= 2, args[1] == "--activity-check" { runChecks("ACTIVITY HISTORY", ActivityHistorySelfCheck.run()) }
if args.count >= 2, args[1] == "--activity-trends-check" { runChecks("ACTIVITY TRENDS", ActivityTrendsSelfCheck.run()) }
if args.count >= 2, args[1] == "--alert-check" { runChecks("ALERTS", MainActor.assumeIsolated { AlertSelfCheck.run() }) }
if args.count >= 2, args[1] == "--resource-check" { runChecks("RESOURCES", ResourceSelfCheck.run()) }
if args.count >= 2, args[1] == "--advanced-check" { runChecks("ADVANCED TOOLS", AdvancedResourcesSelfCheck.run()) }
// One synchronous pass of every storage-watch tier against this Mac, with timings.
// Read-only: it prints findings and persists nothing.
if args.count >= 2, args[1] == "--storage-watch-now" {
    func ms(_ start: Date) -> String { String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000) }
    var t = Date()
    let disk = MemoryProbe.diskFree()
    let temp = TempBrowserProfiles.read()
    print("  frequent tier: \(ms(t))  (temp folder: \(temp.idle.count) idle, \(temp.active) in use)")
    t = Date()
    let clean = CleanSummary(at: Date(), items: Cleaner.look())
    print("  daily clean:   \(ms(t))  (\(clean.lines.count) lines, \(fmt(clean.offered)) on offer)")
    t = Date()
    let apps = DormantApps.inventory(previous: [:])
    print("  daily apps:    \(ms(t))  (\(apps.count) apps, first pass — later passes reuse unchanged sizes)")
    t = Date()
    let leftovers = ProjectLeftovers.read()
    print("  daily leftovers: \(ms(t))  (\(leftovers.projectsSeen) projects, \(leftovers.items.count) items, \(fmt(leftovers.bytes))\(leftovers.truncated ? ", time limit reached" : ""))")
    let history = History.loadAll()
    MainActor.assumeIsolated {
        let watch = StorageWatch.inert
        let sample = HealthProbe.sample()
        watch.diskStatus = { sample.storageStatus }
        watch.seed(clean: clean, apps: apps, history: history, leftovers: leftovers, free: disk.free)
        print("\n  \(watch.findings.count) finding(s) · \(watch.popupFindings.count) for the popup · disk \(sample.storageStatus.rawValue)")
        for f in watch.findings {
            print("    [\(f.urgency.rawValue)] \(f.title)\(f.sizeText.map { " — " + $0 } ?? "")")
            print("        \(f.detail)")
        }
    }
    exit(0)
}
if args.count >= 2, args[1] == "--storage-watch-check" { runChecks("STORAGE WATCH", StorageWatchSelfCheck.run()) }
if args.count >= 2, args[1] == "--ledger-check" {
    runChecks("LEDGER (MEMORY BY PROJECT, IDLE SERVERS)", LedgerSelfCheck.run())
}
if args.count >= 2, args[1] == "--command-check" { runChecks("COMMANDS", CommandSelfCheck.run()) }
if args.count >= 2, args[1] == "--clean-check"   { runChecks("DELETING", CleanerSelfCheck.run() + RemovalSelfCheck.run()) }
if args.count >= 2, args[1] == "--reader-check"  { runChecks("FOLDER READER", FolderReaderSelfCheck.run()) }
if args.count >= 2, args[1] == "--leftovers-check" { runChecks("PROJECT LEFTOVERS", ProjectLeftoversSelfCheck.run()) }
if args.count >= 2, args[1] == "--activity-export-check" { runChecks("ACTIVITY EXPORT", ActivityExportSelfCheck.run()) }
if args.count >= 2, args[1] == "--activity-monitor-check" {
    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)
    Task { @MainActor in runChecks("ACTIVITY MONITOR", await ActivityMonitorSelfCheck.run()) }
    // The production Timer needs the native run loop, not dispatchMain alone.
    application.run()
}

if args.count >= 2, args[1] == "--disk-overview-check" { runChecks("DISK OVERVIEW", DiskOverviewSelfCheck.run()) }
if args.count >= 2, args[1] == "--details-check" { runChecks("DETAILS", DetailsSelfCheck.run()) }
if args.count >= 2, args[1] == "--details-async-check" {
    Task { runChecks("DETAILS, ASYNC", await DetailsSelfCheck.asyncChecks()) }
    dispatchMain()
}
if args.count >= 2, args[1] == "--clone-check" { runChecks("CLONE SIZE", CloneSizeSelfCheck.run()) }

if args.count >= 2, args[1] == "--checkall" {
    var all: [String] = []
    all += DetailsSelfCheck.run()
    all += LedgerSelfCheck.run()
    all += DiskOverviewSelfCheck.run()
    all += StartupSelfCheck.run()
    all += PerfSelfCheck.run()
    all += CategorySelfCheck.run()
    all += MaintSelfCheck.run()
    all += ShellSelfCheck.run()
    all += HealthSelfCheck.run()
    all += AIStorageSelfCheck.run()
    all += AppHelpersSelfCheck.run()
    all += RiskSelfCheck.run()
    all += PrivilegedSelfCheck.run()
    all += ProcessActionSelfCheck.run()
    all += QuickActionsSelfCheck.run()
    all += LayoutSelfCheck.run()
    all += QuickActionsPanelSelfCheck.run()
    all += HistorySelfCheck.run()
    all += ActivityHistorySelfCheck.run()
    all += ActivityTrendsSelfCheck.run()
    all += MainActor.assumeIsolated { AlertSelfCheck.run() }
    all += ResourceSelfCheck.run()
    all += AdvancedResourcesSelfCheck.run()
    all += ActivityExportSelfCheck.run()
    all += StorageWatchSelfCheck.run()
    all += CloneSizeSelfCheck.run()
    all += FolderReaderSelfCheck.run()
    all += CleanerSelfCheck.run()
    all += RemovalSelfCheck.run()
    all += CommandSelfCheck.run()
    all += ProjectLeftoversSelfCheck.run()
    runChecks("ALL FEATURE CHECKS", all)
}

// Live performance snapshot. Two sweeps, because CPU% is a delta and one reading has
// nothing to subtract from.
if args.count >= 2, args[1] == "--live" {
    let first = PerfProbe.sweep(previous: PerfProbe.CPUState())
    usleep(600_000)
    let r = PerfProbe.sweep(previous: first.newState)
    let s = r.system
    print("""
      cores         \(s.coreCount)
      load avg      \(String(format: "%.2f", s.loadAvg1)) / \(String(format: "%.2f", s.loadAvg5)) / \(String(format: "%.2f", s.loadAvg15))
      cpu busy      \(String(format: "%.1f", s.systemUserPercent + s.systemSystemPercent))% of the whole machine
      thermal       \(s.thermalLabel)
      sweep cost    \(String(format: "%.2f", r.sweepMs)) ms
      visibility    \(r.pidsReadable) of \(r.pidsListed) processes readable\(r.hiddenCount > 0 ? "; \(r.hiddenCount) belong to other users and need admin rights to inspect" : "")
    """)
    print("      top consumers (% of one core, your processes only):")
    for g in r.groups.prefix(8) {
        let pct = String(format: "%.1f", g.cpuPercent)
        print("        \(pct.padding(toLength: 6, withPad: " ", startingAt: 0))%  \(g.count) proc  \(fmt(g.rss).padding(toLength: 10, withPad: " ", startingAt: 0))\(g.name)")
    }
    for a in PerfProbe.advisories(groups: r.groups, system: r.system).prefix(5) { print("        - \(a)") }
    exit(0)
}

// A mistyped flag must say so. It used to open the app, which looks like a check that hangs.
let appFlags: Set<String> = ["--dashboard", "--app-smoke", "--smoke-popup", "--smoke-hold", "--smoke-dark"]
if let unknown = args.dropFirst().first(where: { $0.hasPrefix("--") && !appFlags.contains($0) }) {
    FileHandle.standardError.write(Data("FastMac does not know \(unknown).\n".utf8))
    exit(64)
}

FastMacApp.launch()
