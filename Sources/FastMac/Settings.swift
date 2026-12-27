import Foundation
import Combine
import ServiceManagement

// MARK: - Settings
//
// A UserDefaults-backed ObservableObject other code can read. It takes its UserDefaults
// instance by injection (defaulting to `.standard`) so tests — see MaintSelfCheck — can
// exercise a real round trip through a throwaway suite instead of touching the user's
// actual preferences.

@MainActor
final class Settings: ObservableObject {
    static let shared = Settings()
    static let startInMenuBarKey = "FastMac.StartInMenuBar"
    static let healthMonitoringEnabledKey = "FastMac.HealthMonitoringEnabled"
    static let menuBarSummaryEnabledKey = "FastMac.MenuBarSummaryEnabled"
    static let menuBarMetricKey = "FastMac.MenuBarMetric"
    static let recordActivityHistoryKey = "FastMac.RecordActivityHistory"
    static let activityRetentionDaysKey = "FastMac.ActivityRetentionDays"
    static let notificationsEnabledKey = "FastMac.NotificationsEnabled"
    static let storageWatchEnabledKey = "FastMac.StorageWatchEnabled"
    static let cleanDeadDailyKey = "FastMac.CleanDeadDaily"

    private let d: UserDefaults

    /// Applies on the next launch. The menu bar remains available while windows close.
    @Published var startInMenuBar: Bool {
        didSet { d.set(startInMenuBar, forKey: Self.startInMenuBarKey) }
    }

    /// Enables lightweight health samples; it never schedules a filesystem scan.
    @Published var healthMonitoringEnabled: Bool {
        didSet { d.set(healthMonitoringEnabled, forKey: Self.healthMonitoringEnabledKey) }
    }

    @Published var menuBarSummaryEnabled: Bool {
        didSet { d.set(menuBarSummaryEnabled, forKey: Self.menuBarSummaryEnabledKey) }
    }
    @Published var menuBarMetric: String {
        didSet { d.set(menuBarMetric, forKey: Self.menuBarMetricKey) }
    }
    @Published var recordActivityHistory: Bool {
        didSet { d.set(recordActivityHistory, forKey: Self.recordActivityHistoryKey) }
    }
    @Published var activityRetentionDays: Int {
        didSet { d.set(max(1, min(30, activityRetentionDays)), forKey: Self.activityRetentionDaysKey) }
    }
    @Published var notificationsEnabled: Bool {
        didSet { d.set(notificationsEnabled, forKey: Self.notificationsEnabledKey) }
    }
    /// Light, bounded storage readings — see StorageWatch for exactly what is read and when.
    /// Separate from health monitoring because it lists the temp folder and, once a day,
    /// measures a fixed set of cache folders.
    @Published var storageWatchEnabled: Bool {
        didSet { d.set(storageWatchEnabled, forKey: Self.storageWatchEnabledKey) }
    }

    /// Once a day, delete files no tool can use again, without asking. Off until turned on.
    @Published var cleanDeadDaily: Bool {
        didSet { d.set(cleanDeadDaily, forKey: Self.cleanDeadDailyKey) }
    }

    init(defaults: UserDefaults = .standard) {
        d = defaults
        startInMenuBar = defaults.object(forKey: Self.startInMenuBarKey) as? Bool ?? true
        healthMonitoringEnabled = defaults.object(forKey: Self.healthMonitoringEnabledKey) as? Bool ?? true
        menuBarSummaryEnabled = defaults.object(forKey: Self.menuBarSummaryEnabledKey) as? Bool ?? true
        let metric = defaults.string(forKey: Self.menuBarMetricKey) ?? "status"
        menuBarMetric = ["status", "cpu", "memory", "network", "storage"].contains(metric) ? metric : "status"
        recordActivityHistory = defaults.object(forKey: Self.recordActivityHistoryKey) as? Bool ?? true
        activityRetentionDays = max(1, min(30, defaults.object(forKey: Self.activityRetentionDaysKey) as? Int ?? 30))
        notificationsEnabled = defaults.object(forKey: Self.notificationsEnabledKey) as? Bool ?? true
        storageWatchEnabled = defaults.object(forKey: Self.storageWatchEnabledKey) as? Bool ?? true
        cleanDeadDaily = defaults.object(forKey: Self.cleanDeadDailyKey) as? Bool ?? false
    }

    // MARK: Full Disk Access

    var fullDiskAccessStatus: FullDiskAccess.Status { FullDiskAccess.check() }

    // MARK: Launch at login

    var supportsLaunchAtLogin: Bool { Bundle.main.bundleURL.pathExtension == "app" }
    var launchAtLoginStatus: SMAppService.Status { SMAppService.mainApp.status }

    /// Called only from the switch in Settings and from `fastmac login`. Never registers at startup.
    func setLaunchAtLogin(_ enabled: Bool) throws {
        if enabled {
            guard launchAtLoginStatus != .enabled else { return }
            try SMAppService.mainApp.register()
        } else {
            guard launchAtLoginStatus != .notRegistered else { return }
            try SMAppService.mainApp.unregister()
        }
    }
}
