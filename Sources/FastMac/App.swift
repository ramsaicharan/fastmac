import SwiftUI
import Combine

enum FastMacApp {
    static func launch() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = MainActor.assumeIsolated { AppDelegate() }
        app.delegate = delegate
        objc_setAssociatedObject(app, "delegate", delegate, .OBJC_ASSOCIATION_RETAIN)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private(set) var window: NSWindow?
    private var settingsWindow: NSWindow?
    private var commandShortcut: CommandShortcut?
    private var menuBar: MenuBarController?
    private var subscriptions: Set<AnyCancellable> = []
    let store = AppStore()
    let health = HealthMonitor()
    let aiStorage = AIStorageService()
    let activity = ActivityMonitor(allowsPersistence: !CommandLine.arguments.contains("--app-smoke"))
    /// Smoke runs exercise the real lifecycle but must not read or write the user's state.
    let storage = CommandLine.arguments.contains("--app-smoke") ? StorageWatch.inert : StorageWatch()
    let ledger = CommandLine.arguments.contains("--app-smoke") ? LedgerMonitor.inert : LedgerMonitor()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppMenu.install()
        MenuActions.shared.store = store
        if !CommandLine.arguments.contains("--app-smoke") {
            commandShortcut = CommandShortcut { MenuActions.shared.openCommandPalette() }
            store.commandShortcutRegistered = commandShortcut?.registered == true
        }
        MenuActions.shared.onOpenDashboard = { [weak self] in self?.showDashboard() }
        MenuActions.shared.onOpenSettings = { [weak self] in self?.showSettings() }
        MenuActions.shared.onOpenQuickActions = { [weak self] in self?.menuBar?.showPopover() }

        Settings.shared.$healthMonitoringEnabled.sink { [weak self] enabled in
            guard let self else { return }
            if enabled { self.health.start(); self.activity.start(); self.ledger.start() }
            else { self.health.stop(); self.activity.stop(); self.ledger.stop() }
            self.configureAlerts(Settings.shared.notificationsEnabled)
        }.store(in: &subscriptions)
        Settings.shared.$notificationsEnabled.sink { [weak self] enabled in
            guard let self else { return }
            self.configureAlerts(enabled)
        }.store(in: &subscriptions)
        storage.diskStatus = { [weak self] in self?.health.sample?.storageStatus ?? .unknown }
        storage.onRise = { AlertManager.shared.notifyStorage($0) }
        storage.cleansByItself = { Settings.shared.cleanDeadDaily }
        if !CommandLine.arguments.contains("--app-smoke") {
            // Finish emptying what an earlier run was still deleting when it quit.
            Task.detached(priority: .utility) { [store] in
                Remover.finishEarlierWork()
                guard let one = Remover.strays().first else { return }
                let name = (one as NSString).lastPathComponent
                await MainActor.run { store.banner = "“\(name)” changed while FastMac was deleting it, so it was kept. It is in ~/.fastmac/deleting." }
            }
        }
        Settings.shared.$storageWatchEnabled.sink { [weak self] enabled in
            guard let self else { return }
            if enabled { self.storage.start() } else { self.storage.stop() }
        }.store(in: &subscriptions)
        Settings.shared.$activityRetentionDays.sink { [weak self] days in
            self?.activity.applyRetention(days: days)
        }.store(in: &subscriptions)

        menuBar = MenuBarController(health: health, store: store, activity: activity, storage: storage, ledger: ledger,
            onNavigate: { [weak self] view in self?.showDashboard(view: view) },
            onSettings: { [weak self] in self?.showSettings() },
            onUnavailable: { [weak self] in self?.showDashboard() })

        if CommandLine.arguments.contains("--app-smoke") {
            runSmokeChecks()
        } else if CommandLine.arguments.contains("--dashboard")
                    || !Settings.shared.startInMenuBar || menuBar?.isInstalled != true {
            showDashboard()
        }
        resumeFullDiskAccessFlow()
    }

    /// System Settings relaunches FastMac through "Quit & Reopen" after Full Disk
    /// Access is turned on. Only when the user started that flow, confirm access
    /// and offer the rescan they were after.
    private func resumeFullDiskAccessFlow() {
        guard !CommandLine.arguments.contains("--app-smoke"),
              UserDefaults.standard.bool(forKey: FullDiskAccess.pendingRescanKey),
              FullDiskAccess.check() == .granted else { return }
        UserDefaults.standard.removeObject(forKey: FullDiskAccess.pendingRescanKey)
        showDashboard(view: .folders)
        store.fullDiskAccessPrompt = .granted
    }

    func showDashboard(view: ViewKind? = nil) {
        if let view { store.view = view }
        store.dashboardActive = true
        NSApp.setActivationPolicy(.regular)
        if window == nil {
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 1160, height: 800),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered, defer: false)
            created.title = "FastMac"
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.setFrameAutosaveName("FastMacMain")
            created.contentView = NSHostingView(rootView:
                ContentView(health: health, aiStorage: aiStorage, activity: activity, storage: storage, ledger: ledger,
                            allowsOnboarding: !CommandLine.arguments.contains("--app-smoke"))
                    .environmentObject(store))
            window = created
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func showSettings() {
        NSApp.setActivationPolicy(.regular)
        if settingsWindow == nil {
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: 660),
                styleMask: [.titled, .closable], backing: .buffered, defer: false)
            created.title = "FastMac Settings"
            created.isReleasedWhenClosed = false
            created.delegate = self
            created.center()
            created.contentView = NSHostingView(rootView: SettingsView(settings: .shared))
            settingsWindow = created
        }
        settingsWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === window {
            store.dashboardActive = false
            store.suspendInteractiveWork()
            storage.cleaning.close(.window)
            aiStorage.cancel()
            // Destroy the hosting hierarchy: visible-tab process timers must disappear
            // even though the menu bar app remains alive.
            closed.contentView = nil
            window = nil
        }
        if closed === settingsWindow {
            closed.contentView = nil
            settingsWindow = nil
        }
        if window == nil, settingsWindow == nil {
            if menuBar?.isInstalled == true {
                NSApp.setActivationPolicy(.accessory)
            } else {
                // An app with its status item disabled still needs a reachable Dock icon.
                NSApp.setActivationPolicy(.regular)
            }
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            store.dashboardActive = false
        }
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        if notification.object as? NSWindow === window { store.dashboardActive = true }
    }

    func applicationDidHide(_ notification: Notification) {
        store.dashboardActive = false
    }

    func applicationDidUnhide(_ notification: Notification) {
        store.dashboardActive = window?.isVisible == true && window?.isMiniaturized == false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showDashboard()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if store.removing?.isTaking == true {
            store.banner = "One moment: things are still being moved."
            showDashboard()
            return .terminateCancel
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.suspendInteractiveWork()
        aiStorage.cancel()
        health.stop()
        activity.stop()
        ledger.stop()
        storage.stop()
        AlertManager.shared.stop()
        menuBar?.shutdown()
    }

    private func configureAlerts(_ wanted: Bool) {
        AlertManager.shared.onOpen = { [weak self] page in self?.showDashboard(view: page) }
        guard wanted, health.isMonitoring, !CommandLine.arguments.contains("--app-smoke") else { return AlertManager.shared.stop() }
        AlertManager.shared.start(health: health, ledger: ledger) { [weak self] in self?.storage.cleaning.summary?.offered ?? 0 }
    }

    /// Exercises the real native lifecycle without scanning or changing user files.
    private func runSmokeChecks() {
        Task { @MainActor in
            var checks: [String] = []
            func record(_ ok: Bool, _ label: String) {
                checks.append("\(ok ? "PASS" : "FAIL") \(label)")
            }
            record(menuBar?.isInstalled == true, "status item installed on launch")
            record(window == nil, "menu bar launch creates no dashboard hierarchy")
            try? await Task.sleep(nanoseconds: 350_000_000)
            menuBar?.showPopover()
            try? await Task.sleep(nanoseconds: 250_000_000)
            record(menuBar?.isPopoverShown == true, "quick actions popover opens from status item")
            if menuBar?.isPopoverShown != true { print(menuBar?.presentationDiagnostic ?? "Menu controller missing") }
            menuBar?.closePopover()
            for _ in 0..<20 where menuBar?.isPopoverShown == true {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            record(menuBar?.isPopoverShown == false, "quick actions popover closes and cancels response checks")
            showDashboard(view: .health)
            try? await Task.sleep(nanoseconds: 400_000_000)
            record(window?.isVisible == true, "dashboard opens from menu action")
            window?.miniaturize(nil)
            try? await Task.sleep(nanoseconds: 450_000_000)
            record(!store.dashboardActive, "minimizing suspends detailed sampling")
            window?.deminiaturize(nil)
            try? await Task.sleep(nanoseconds: 450_000_000)
            record(store.dashboardActive, "restoring resumes visible dashboard sampling")
            window?.performClose(nil)
            record(window == nil, "closing dashboard releases view hierarchy")
            record(menuBar?.isInstalled == true, "status item survives dashboard close")
            record(!applicationShouldTerminateAfterLastWindowClosed(NSApp), "closing window does not quit")
            showDashboard(view: .aiStorage)
            try? await Task.sleep(nanoseconds: 300_000_000)
            record(window?.isVisible == true && store.view == .aiStorage, "dashboard reopens on another screen")
            showDashboard(view: .cleanup)
            try? await Task.sleep(nanoseconds: 300_000_000)
            for view in [ViewKind.activity, .projects, .performance, .maintenance, .advanced] {
                showDashboard(view: view)
                try? await Task.sleep(nanoseconds: 250_000_000)
                record(window?.isVisible == true && store.view == view, "\(view.fullTitle) opens without a disk scan")
            }
            record(!store.progress.running && store.analysing == nil, "quick routes start no full disk scans")
            showSettings()
            try? await Task.sleep(nanoseconds: 200_000_000)
            record(settingsWindow?.isVisible == true, "settings opens as a native window")
            settingsWindow?.performClose(nil)
            if CommandLine.arguments.contains("--smoke-popup") {
                window?.performClose(nil)
                menuBar?.showPopover()
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                menuBar?.closePopover()
            } else if CommandLine.arguments.contains("--smoke-hold") {
                // `--smoke-hold projects` keeps that page open; without a name, the first one.
                let named = CommandLine.arguments.firstIndex(of: "--smoke-hold").flatMap { CommandLine.arguments.dropFirst($0 + 1).first }
                showDashboard(view: named.flatMap(ViewKind.init) ?? .health)
                if CommandLine.arguments.contains("--smoke-dark") {
                    window?.appearance = NSAppearance(named: .darkAqua)
                } else {
                    window?.appearance = NSAppearance(named: .aqua)
                }
                if named == "settings" { SettingsWindowController.shared.show() }
                // Optional bounded hold for inspecting the actual native controls.
                // Smoke mode still disables history writes and notification requests.
                try? await Task.sleep(nanoseconds: 45_000_000_000)
            }
            window?.performClose(nil)
            for check in checks { print(check) }
            print("SMOKE \(checks.contains(where: { $0.hasPrefix("FAIL") }) ? "FAILED" : "PASSED")")
            fflush(stdout)
            if checks.contains(where: { $0.hasPrefix("FAIL") }) {
                health.stop()
                activity.stop()
                AlertManager.shared.stop()
                menuBar?.shutdown()
                exit(1)
            }
            NSApp.terminate(nil)
        }
    }

}
