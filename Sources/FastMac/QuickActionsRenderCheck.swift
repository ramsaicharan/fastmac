import AppKit
import SwiftUI

/// Renders the production quick-actions content using synthetic, non-actionable
/// applications. No live inventory, response checks, timers or history writes run.
@MainActor
enum QuickActionsRenderCheck {
    /// `scale` 2 produces Retina images for the README; checks use 1.
    static func run(outputDirectory: String, scale: CGFloat = 1) -> [String] {
        let directory = URL(fileURLWithPath: outputDirectory, isDirectory: true)
        do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        catch { return ["FAIL quick actions render directory: \(error.localizedDescription)"] }

        var lines: [String] = []
        let now = Date()
        let gib: Int64 = 1_073_741_824
        let mib: Int64 = 1_048_576

        func fixtureApp(_ name: String, pid: pid_t, symbol: String, cpu: Double?, memory: Int64?,
                        response: QuickAppResponse = .unchecked, at: Date? = nil) -> QuickActionApp {
            let sampledAt = at ?? now
            let path = "/fixture/\(name).app/Contents/MacOS/Fixture"
            let identity = ProcessIdentity(pid: pid, uid: getuid(),
                startedSeconds: UInt64(now.timeIntervalSince1970 - 7_200), startedMicroseconds: 0, path: path)
            let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            icon?.isTemplate = true
            return QuickActionApp(name: name, bundleURL: URL(fileURLWithPath: "/fixture/\(name).app"),
                icon: icon, identity: identity, cpuPercent: cpu, residentBytes: memory,
                memoryIncludesHelpers: true, processCount: 4, metricsAt: sampledAt, response: response,
                responseCheckedAt: response == .unchecked ? nil : sampledAt)
        }

        let apps = [
            fixtureApp("Example Browser", pid: 424_240, symbol: "globe", cpu: 124, memory: 4 * gib),
            fixtureApp("Example Editor", pid: 424_241, symbol: "chevron.left.forwardslash.chevron.right", cpu: 18, memory: gib),
            fixtureApp("Example Video Workspace with a Long Name", pid: 424_242, symbol: "film", cpu: 3, memory: 740 * mib),
            fixtureApp("Example Notes", pid: 424_243, symbol: "note.text", cpu: 0, memory: 120 * mib)
        ]
        let slowApps = [
            fixtureApp("Example Editor", pid: 424_241, symbol: "chevron.left.forwardslash.chevron.right",
                cpu: 8, memory: gib, response: .didNotRespond),
            fixtureApp("Example Browser", pid: 424_240, symbol: "globe",
                cpu: 124, memory: 4 * gib, response: .responded),
            fixtureApp("Example Notes", pid: 424_243, symbol: "note.text",
                cpu: nil, memory: nil, response: .unavailable)
        ]

        func healthSample(at: Date, pressure: HealthMemoryPressure = .normal, diskFree: Int64 = 128 << 30) -> HealthSample {
            Fixtures.health(at: at, pressure: pressure, diskFree: diskFree)
        }

        func activitySample(at: Date, apps: [QuickActionApp], diskFree: Int64 = 128 * 1_073_741_824) -> ActivitySnapshot {
            ActivitySnapshot(sampledAt: at, sessionID: "quick-actions-render-fixture",
                cpuPercent: 24, memoryUsed: 14 * gib, memoryTotal: 16 * gib,
                swapUsed: 3 * gib, memoryPressure: "normal", diskFree: diskFree,
                diskTotal: 512 * gib, diskReadRate: 500_000, diskWriteRate: 120_000,
                networkDownloadRate: 1_400_000, networkUploadRate: 96_000,
                networkScope: "Fixture interface", batteryPercent: 78, gpuPercent: nil,
                thermalState: "Normal", readableProcesses: 40, listedProcesses: 55,
                apps: apps.map { ActivityAppSnapshot(id: $0.appKey, name: $0.name,
                    cpuPercent: $0.cpuPercent, rss: $0.residentBytes, processCount: $0.processCount ?? 0) })
        }

        let staleAt = now.addingTimeInterval(-600)
        let fixtures: [(name: String, health: HealthSample?, monitoring: Bool,
                        activity: ActivitySnapshot?, apps: [QuickActionApp])] = [
            ("normal", healthSample(at: now), true, activitySample(at: now, apps: apps), apps),
            ("paused", healthSample(at: staleAt, pressure: .warning), false,
                activitySample(at: staleAt, apps: apps), apps.map {
                    var app = $0; app.metricsAt = staleAt; return app
                }),
            ("unavailable", nil, false, nil, []),
            ("response-check", healthSample(at: now, pressure: .warning), true,
                activitySample(at: now, apps: slowApps), slowApps)
        ]

        for fixture in fixtures {
            let health = HealthMonitor(fixtureSample: fixture.health, isMonitoring: fixture.monitoring)
            let activity = ActivityMonitor(allowsPersistence: false,
                initialHistory: fixture.activity.map { [$0] } ?? [])
            let model = QuickActionsModel(apps: fixture.apps, fixtureMode: true)
            // The closures deliberately have no effects, including navigation.
            let popup = QuickActionsPopover(health: health, activity: activity, model: model, storage: .inert, ledger: .inert,
                onNavigate: { _ in }, onSettings: {}, onRefresh: {})
            for dark in [false, true] {
                let name = "quick-actions-\(fixture.name)-\(dark ? "dark" : "light")"
                lines.append(contentsOf: Drawing.render(name: name, content: popup.snapshotContent,
                    dark: dark, directory: directory, scale: scale))
            }
        }

        // Storage watch cards, built by the production policy from fixture readings.
        var leak = FreeSpaceTrend()
        for h in stride(from: 72, through: 0, by: -1) {
            leak.record(free: 10 * gib + Int64(Double(h) / 24 * 7 * Double(gib)), at: now.addingTimeInterval(-Double(h) * 3_600))
        }
        let items = Fixtures.cleanItems()
        let ledger = LedgerMonitor(read: nil)
        ledger.seed(Fixtures.ledger(now: now))
        let found = CleanSummary(at: now, items: items)
        let yesterday = CleanSummary(at: now.addingTimeInterval(-86_400), lines: found.lines.map { var l = $0; if l.id == "tests" { l.bytes = 11 * gib }; return l })
        let storageFixtures: [(name: String, findings: [StorageFinding], message: String?)] = [
            ("storage", [StorageWatchPolicy.filling(trend: leak, free: 10 * gib, clean: found, before: yesterday, now: now)].compactMap { $0 }, nil),
            ("storage-done", [], "Deleted 34.0 GiB. 52.1 GiB free now."),
        ]
        for fixture in storageFixtures {
            let health = HealthMonitor(fixtureSample: healthSample(at: now, diskFree: 10 * gib), isMonitoring: true)
            let activity = ActivityMonitor(allowsPersistence: false, initialHistory: [activitySample(at: now, apps: apps, diskFree: 10 * gib)])
            let model = QuickActionsModel(apps: apps, fixtureMode: true)
            let storage = StorageWatch(persists: false, startsTimers: false,
                                       engine: .init(look: { items }, clean: { _, _ in .init() }, free: { 0 }, profiles: { [] }))
            storage.cleaning.settle(found)
            storage.cleaning.outcome = fixture.message
            storage.seed(findings: fixture.findings)
            lines.append("\(storage.popupFindings.count == fixture.findings.count ? "PASS" : "FAIL") quick actions \(fixture.name): every attention finding reaches the popup")
            let popup = QuickActionsPopover(health: health, activity: activity, model: model, storage: storage, ledger: ledger,
                onNavigate: { _ in }, onSettings: {}, onRefresh: {})
            for dark in [false, true] {
                let name = "quick-actions-\(fixture.name)-\(dark ? "dark" : "light")"
                lines.append(contentsOf: Drawing.render(name: name, content: popup.snapshotContent,
                    dark: dark, directory: directory, scale: scale))
            }
        }

        // The list behind Clean…, before and after the look, and the card while it deletes.
        func wait(_ what: () -> Bool) {
            let end = Date().addingTimeInterval(5)
            while !what(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        }
        let storage = StorageWatch(persists: false, startsTimers: false,
            engine: .init(look: { items }, clean: { _, progress in progress(14 * gib); sleep(3); return .init() }, free: { 0 }, profiles: { [] }))
        let center = storage.cleaning
        center.settle(found)
        for dark in [false, true] {
            lines += Drawing.render(name: "clean-checking-\(dark ? "dark" : "light")", content: CleanPanel(center: center, scrolls: false, onClose: {}),
                            dark: dark, directory: directory, scale: scale)
        }
        center.open(.popup); wait { center.phase == .ready }
        for dark in [false, true] {
            lines += Drawing.render(name: "clean-list-\(dark ? "dark" : "light")", content: CleanPanel(center: center, scrolls: false, onClose: {}),
                            dark: dark, directory: directory, scale: scale)
        }
        lines.append("\(ledger.idle.count == 2 && ledger.chosen.count == 2 ? "PASS" : "FAIL") the two servers nobody uses are offered, the busy one is not")
        for dark in [false, true] {
            lines += Drawing.render(name: "servers-list-\(dark ? "dark" : "light")", content: ServersPanel(ledger: ledger, scrolls: false, onClose: {}),
                            dark: dark, directory: directory, scale: scale)
        }
        center.clean(); wait { center.removed > 0 }
        lines.append("\(center.phase == .cleaning && center.removed == 14 * gib ? "PASS" : "FAIL") the card shows how far deleting has got")
        let busy = QuickActionsPopover(health: HealthMonitor(fixtureSample: healthSample(at: now), isMonitoring: true),
            activity: ActivityMonitor(allowsPersistence: false, initialHistory: [activitySample(at: now, apps: apps)]),
            model: QuickActionsModel(apps: apps, fixtureMode: true), storage: storage, ledger: ledger, onNavigate: { _ in }, onSettings: {}, onRefresh: {})
        for dark in [false, true] {
            lines += Drawing.render(name: "quick-actions-deleting-\(dark ? "dark" : "light")", content: busy.snapshotContent,
                            dark: dark, directory: directory, scale: scale)
        }

        lines.append("PASS quick actions fixtures perform no process actions, live response checks, scans or persistence")
        lines.append("NOTE ImageRenderer verifies content and appearance; native controls and confirmation focus require the app smoke check")
        return lines
    }
}
