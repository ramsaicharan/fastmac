import SwiftUI
import AppKit
import ServiceManagement

@MainActor
struct SettingsView: View {
    @ObservedObject var settings: Settings
    @State private var fdaStatus: FullDiskAccess.Status?
    @State private var loginStatus: SMAppService.Status = .notRegistered
    @State private var loginError: String?
    @ObservedObject private var alerts = AlertManager.shared

    init(settings: Settings) { self.settings = settings }

    var body: some View {
        Form {
            Section {
                Toggle("Start in the menu bar", isOn: $settings.startInMenuBar)
                Toggle("Open FastMac at login", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: { enabled in updateLoginItem(enabled) }
                ))
                .disabled(!settings.supportsLaunchAtLogin)
                if loginStatus == .requiresApproval {
                    Label("Waiting for approval in Login Items", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(.orange)
                    Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.orange)
                }
                if !settings.supportsLaunchAtLogin {
                    Text("Launch the bundled FastMac.app to configure login launch.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("Running FastMac") }
            footer: {
                Text("Closing the dashboard keeps FastMac in the menu bar. Quit FastMac stops it.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Measure memory, CPU and storage in the background", isOn: $settings.healthMonitoringEnabled)
                Toggle("Show status beside the menu bar icon", isOn: $settings.menuBarSummaryEnabled)
                Picker("Menu bar readout", selection: $settings.menuBarMetric) {
                    Text("Health status").tag("status"); Text("CPU").tag("cpu")
                    Text("Memory").tag("memory"); Text("Network").tag("network")
                    Text("Free storage").tag("storage")
                }.disabled(!settings.menuBarSummaryEnabled)
            } header: { Text("Menu bar") }
            footer: {
                Text("One reading every 15 seconds. It never scans folders.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Look for files to clean once a day", isOn: $settings.storageWatchEnabled)
                Toggle("Delete dead files every day without asking", isOn: $settings.cleanDeadDaily)
                    .disabled(!settings.storageWatchEnabled)
                Button("Show the log of deleted files") { NSWorkspace.shared.activateFileViewerSelecting([Audit.url]) }
            } header: { Text("Cleaning") }
            footer: {
                Text("Dead files are browser profiles left by tests, test cache for files that no longer exist, and copies replaced by newer ones. Nothing can use them again. They are deleted for good, not moved to the Trash. Everything else is deleted only when you press Delete.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Record local activity history", isOn: $settings.recordActivityHistory)
                Picker("Keep recordings", selection: $settings.activityRetentionDays) {
                    Text("1 day").tag(1); Text("7 days").tag(7); Text("30 days").tag(30)
                }
            } header: { Text("Activity history") }
            footer: {
                Text("Stays on this Mac, 100 MB at most. It holds app names and paths, never command arguments or project folders.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                Toggle("Tell me before this Mac runs out of space", isOn: $settings.notificationsEnabled)
                switch alerts.access {
                case .denied:
                    Text("macOS is blocking alerts from FastMac.").font(.caption).foregroundStyle(.orange)
                    Button("Open Notification Settings…") {
                        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension").map { _ = NSWorkspace.shared.open($0) }
                    }
                case .unavailable(let why): Text(why).font(.caption).foregroundStyle(.secondary)
                case .off, .asking, .allowed: EmptyView()
                }
            } header: { Text("Alerts") }
            footer: {
                Text("When memory spills onto a nearly full disk, when under 5 GiB is left or soon will be, and when there is a lot to clean. Each one names the cause. An alert never stops or deletes anything.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                fdaRow
            } header: { Text("Full Disk Access") }
            footer: {
                Text("Optional. Without it, a scan cannot measure protected folders such as Mail.")
                    .font(.caption).foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
        .frame(minWidth: 520, idealWidth: 560, minHeight: 580, idealHeight: 640)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    /// Both answers live in System Settings, so read them again on the way back from there.
    private func refresh() {
        if settings.supportsLaunchAtLogin { loginStatus = settings.launchAtLoginStatus }
        alerts.readAccess()
    }

    private func updateLoginItem(_ enabled: Bool) {
        loginError = nil
        do {
            try settings.setLaunchAtLogin(enabled)
        } catch {
            loginError = "Could not update login launch: \(error.localizedDescription)"
        }
        loginStatus = settings.launchAtLoginStatus
    }

    private var fdaRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(fdaLabel, systemImage: fdaIcon)
                .foregroundStyle(fdaColor)
                .accessibilityLabel(fdaLabel)
            HStack {
                Button(fdaStatus == nil ? "Check Access" : "Recheck Access") {
                    fdaStatus = settings.fullDiskAccessStatus
                }
                if fdaStatus != .granted {
                    Button("Open Privacy Settings…") {
                        FullDiskAccess.openSettings()
                    }
                }
            }
            .controlSize(.small)
        }
    }

    private var fdaIcon: String {
        switch fdaStatus {
        case .granted: "checkmark.shield.fill"
        case .denied: "xmark.shield.fill"
        case .unknown, nil: "questionmark.diamond.fill"
        }
    }

    private var fdaColor: Color {
        FDACheck.color(for: fdaStatus)
    }

    private var fdaLabel: String {
        FDACheck.label(for: fdaStatus)
    }
}

@MainActor
final class SettingsWindowController: NSObject {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 640),
                         styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = "FastMac Settings"
        w.center()
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: SettingsView(settings: .shared))
        window = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
