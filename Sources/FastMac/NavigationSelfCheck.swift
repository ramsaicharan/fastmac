import AppKit
import SwiftUI

/// Hidden-window checks against the production ContentView and destinations.
/// All models are synthetic; scans, persistence, onboarding and app actions stay off.
@MainActor
enum NavigationSelfCheck {
    /// `only` runs one of the two window sizes, so both can be checked side by side.
    /// `pictures` also saves each window as it was laid out, to look at.
    static func run(only: String? = nil, pictures: String? = nil) -> Int {
        var checks = 0
        var failures: [String] = []
        func check(_ condition: Bool, _ message: String) {
            checks += 1
            if !condition { failures.append(message); print("FAIL: \(message)") }
        }
        let health = HealthMonitor(fixtureSample: nil, isMonitoring: false)
        let activity = ActivityMonitor(allowsPersistence: false)
        let aiStorage = AIStorageService(home: "/fixture")
        let storage = StorageWatch.inert, ledger = LedgerMonitor.inert
        let cases: [(ViewKind, Int, Bool)] = ViewKind.allCases.map { ($0, 0, false) } + [
            (.startup, 0, true), (.startup, 2, false), (.startup, 80, false), (.apps, 4, false), (.apps, 0, true),
            (.folders, 40, false), (.treemap, 40, false), (.top, 40, false), (.dupes, 40, false), (.history, 40, false)
        ]
        let sizes = ["small": NSSize(width: 900, height: 692), "large": NSSize(width: 1160, height: 800)]
        for size in only.map({ [sizes[$0]].compactMap { $0 } }) ?? [sizes["small"]!, sizes["large"]!] {
            for dark in [false, true] {
                for (route, count, loading) in cases {
                    let store = AppStore()
                    store.view = route
                    store.analysing = route == .apps && loading ? .apps : nil
                    if route == .apps {
                        store.apps = (0..<count).map { index in
                            AppFootprint(name: "Fixture app \(index)", path: "/fixture/App\(index).app",
                                bundleID: "test.fixture.\(index)", bundleSize: 104_857_600,
                                leftovers: [], leftoverSize: 0, lastUsed: nil)
                        }
                    }
                    if route.place == .disk, count > 0 { store.result = scanned(count); store.current = store.result?.root; store.crumbs = [store.result!.root] }
                    let startup = StartupService()
                    startup.isScanning = loading
                    startup.items = (0..<count).map { index in
                        StartupItem(label: "com.fixture.orphan\(index)",
                            domain: index.isMultiple(of: 2) ? .globalAgent : .userAgent,
                            plistPath: "/fixture/com.fixture.orphan\(index).plist", programPath: nil,
                            programArguments: [], runAtLoad: false, keepAlive: false, startInterval: nil,
                            watchesPaths: false, legacyDisabledKey: false, unreadable: false,
                            owner: "Fixture app \(index)")
                    }
                    let host = NSHostingView(rootView:
                        ContentView(health: health, aiStorage: aiStorage, activity: activity, storage: storage, ledger: ledger,
                            allowsOnboarding: false, startsAutomaticWork: false, startupService: startup)
                            .environmentObject(store)
                            .environment(\.colorScheme, dark ? .dark : .light))
                    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                        backing: .buffered, defer: false)
                    window.isReleasedWhenClosed = false
                    window.contentView = host
                    settle(host)
                    let label = "\(route.rawValue)/\(count)/\(loading ? "loading" : "ready")/\(Int(size.width))x\(Int(size.height))/\(dark ? "dark" : "light")"
                    print("FIXTURE: \(label)")
                    if let pictures, let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                        host.cacheDisplay(in: host.bounds, to: bitmap)
                        try? FileManager.default.createDirectory(atPath: pictures, withIntermediateDirectories: true)
                        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: pictures + "/" + label.replacingOccurrences(of: "/", with: "-") + ".png"))
                    }
                    verifyBounds(host: host, label: label, check: check)
                    check(window.title == route.place.title, "\(label): title \(window.title)")
                    if count > 0 && route == .apps {
                        let table = descendants(host).compactMap { $0 as? NSTableView }
                            .first { $0.numberOfRows == count && $0.numberOfColumns >= 5 }
                        check(table != nil, "\(label): populated native table is present")
                        if let table, let scroll = table.enclosingScrollView {
                            let viewport = host.convert(scroll.contentView.bounds, from: scroll.contentView)
                            print("  tableRows=\(table.numberOfRows), columns=\(table.numberOfColumns), viewport=\(viewport), tableWidth=\(table.bounds.width)")
                            check(viewport.height >= 120, "\(label): table retains usable height")
                            check(viewport.intersection(host.bounds).height >= viewport.height - 1,
                                  "\(label): table viewport stays on screen")
                            check(table.bounds.width <= scroll.contentSize.width + 2,
                                  "\(label): table columns fit the viewport")
                        }
                    }
                    check(!store.progress.running && !store.refreshing && !activity.isMonitoring && !health.isMonitoring,
                          "\(label): no scans or monitoring started")
                    check(startup.isScanning == loading, "\(label): startup auto-scan stayed suppressed")
                    check(store.removal == nil && store.removing == nil && ledger.ledger == nil, "\(label): nothing is being removed or read")

                    // Reuse the same hosting/window tree: stale route titles and oversized
                    // split views must recover through ordinary state changes.
                    if route == .cleanup {
                        for destination in [ViewKind.maintenance, .startup, .health] {
                            store.view = destination
                            settle(host)
                            verifyBounds(host: host, label: "\(label) → \(destination.rawValue)", check: check)
                            check(window.title == destination.place.title,
                                  "\(label) → \(destination.rawValue): route title updates")
                        }
                    }
                    window.contentView = nil
                    window.close()
                }
            }
        }
        print("Navigation checks: \(checks - failures.count)/\(checks) passed; \(failures.count) failed")
        return failures.isEmpty ? 0 : 1
    }

    /// A made-up scan of a made-up folder with a long name, and the disk it sits on.
    private static func scanned(_ count: Int) -> ScanResult {
        let root = FSNode(name: "A folder with quite a long name", path: "/fixture/A folder with quite a long name", isDir: true)
        root.children = (0..<count).map { i in
            let node = FSNode(name: "Folder number \(i)", path: root.path + "/Folder number \(i)", isDir: true)
            node.parent = root; node.size = Int64(count - i) << 30; node.logical = node.size; node.files = 12
            return node
        }
        root.size = root.children.reduce(0) { $0 + $1.size }; root.logical = root.size
        let disk = DiskOverview(name: "Macintosh HD", capacity: 994 << 30, free: 29 << 30, purgeable: 10 << 30,
                                volumes: [.init(name: "Preboot", role: "Preboot", used: 10 << 30), .init(name: "VM", role: "VM", used: 3 << 30)])
        let files = (0..<count).map { BigFile(path: root.path + "/Large file \($0).mov", size: Int64(count - $0) << 28, mtime: 1_700_000_000) }
        return ScanResult(root: root, bytes: root.size, files: 900_000, dirs: 120_000, errors: 3, elapsed: 14, bigFiles: files, bySize: [:], disk: disk)
    }

    private static func settle(_ host: NSView) {
        for _ in 0..<3 {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
    }

    private static func verifyBounds(host: NSView, label: String, check: (Bool, String) -> Void) {
        guard let split = descendants(host).compactMap({ $0 as? NSSplitView }).first else {
            check(false, "\(label): navigation split view exists")
            return
        }
        let frame = host.convert(split.bounds, from: split)
        print("  split=\(frame), host=\(host.bounds)")
        check(frame.minY >= -1 && frame.maxY <= host.bounds.height + 1,
              "\(label): navigation remains within host height")
        check(frame.minX >= -1 && frame.maxX <= host.bounds.width + 1,
              "\(label): navigation remains within host width")
    }

    private static func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }
}
