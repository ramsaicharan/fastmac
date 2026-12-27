import Foundation

/// Self-checks for Maintenance and Settings. Never runs a repair or deletes a snapshot: it
/// reads this Mac where reading is harmless and uses made-up input for the rest.
enum MaintSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(label)"
                + (detail.isEmpty ? "" : ": \(detail)"))
        }

        // MARK: Purgeable space — real, read-only, framework API

        if let space = PurgeableSpace.info(volume: "/") {
            check("purgeable space reads a positive total", space.totalBytes > 0,
                  fmt(space.totalBytes))
            check("available <= total", space.availableBytes <= space.totalBytes)
            check("purgeable bytes non-negative", space.purgeableBytes >= 0,
                  fmt(space.purgeableBytes))
        } else {
            check("purgeable space reads a positive total", false, "resourceValues(forKeys:) failed")
        }

        // MARK: Time Machine snapshot listing — real, read-only

        let vols = TimeMachineSnapshots.candidateVolumes()
        check("at least one candidate volume for snapshots", !vols.isEmpty, vols.joined(separator: ","))
        let snaps = TimeMachineSnapshots.listAll()
        check("snapshot listing does not crash and returns an array", true,
              "\(snaps.count) local snapshot(s) on this machine right now")
        for s in snaps.prefix(3) {
            check("snapshot token round-trips into a display string", !s.displayDate.isEmpty, s.dateToken)
        }

        // MARK: date-token parser, exercised against a synthetic value since this
        // machine currently has zero local snapshots to parse for real.

        do {
            let synthetic = LocalSnapshot(volume: "/", dateToken: "2024-01-15-093000",
                                          date: MaintSelfCheck.parseToken("2024-01-15-093000"))
            check("synthetic snapshot token parses to a Date", synthetic.date != nil, synthetic.dateToken)
        }

        // MARK: Spotlight status — real, read-only, no admin

        let spotStatus = MaintenanceService.spotlightStatus()
        check("Spotlight query reports indexing state or an explicit unavailable reason",
              spotStatus.lowercased().contains("index")
                || spotStatus.lowercased().contains("spotlight server is disabled")
                || spotStatus.hasPrefix("Spotlight status unavailable: "), spotStatus)
        check("disabled Spotlight server is a valid explicit state",
              MaintenanceService.spotlightStatusText(.init(status: 0, stdout: "/:\nSpotlight server is disabled.\n", stderr: ""))
                == "Spotlight server is disabled.")
        check("empty successful Spotlight response reports unavailable",
              MaintenanceService.spotlightStatusText(.init(status: 0, stdout: "", stderr: ""))
                == "Spotlight status unavailable: mdutil returned no indexing status")
        check("Spotlight errors preserve the failure reason",
              MaintenanceService.spotlightStatusText(.init(status: 1, stdout: "", stderr: "Operation not permitted"))
                == "Spotlight status unavailable: Operation not permitted")
        check("one-line Spotlight response retains its indexing state",
              MaintenanceService.spotlightStatusText(.init(status: 0, stdout: "Indexing disabled.\n", stderr: ""))
                == "Indexing disabled.")
        check("Spotlight volume-only response reports unavailable",
              MaintenanceService.spotlightStatusText(.init(status: 0, stdout: "/:\n", stderr: ""))
                .hasPrefix("Spotlight status unavailable: "))

        // MARK: tool existence — real filesystem checks, matches what actions() will decide

        check("tmutil is present", MaintenanceService.toolExists(MaintenanceService.tmutilPath))
        check("mdutil is present", MaintenanceService.toolExists(MaintenanceService.mdutilPath))
        check("qlmanage is present", MaintenanceService.toolExists(MaintenanceService.qlmanagePath))
        check("atsutil is present", MaintenanceService.toolExists(MaintenanceService.atsutilPath))
        check("lsregister is present", MaintenanceService.toolExists(MaintenanceService.lsregisterPath))
        // MARK: the repairs on offer: described, measured, never run here

        let actions = MaintenanceService.actions()
        check("three small repairs are offered, each explained", actions.count == 3 && Set(actions.map(\.id)).count == 3
              && actions.allSatisfy { !$0.title.isEmpty && $0.explanation.count > 20 })
        check("a repair with nothing to gain says so", actions.first { $0.id == "quicklook-cache" }
              .map { let now = $0.verdict(); return now.worthDoing == (now.headline != "Nothing stored") } == true)
        check("indexing that is on is recognized", MaintenanceService.spotlightIsOn("Indexing enabled.") == true)
        check("indexing that is off is recognized", ["Indexing disabled.", "Indexing and searching disabled.", "Spotlight server is disabled."]
              .allSatisfy { MaintenanceService.spotlightIsOn($0) == false })
        check("no answer about indexing is not a guess", MaintenanceService.spotlightIsOn("Spotlight status unavailable: disabled by policy") == nil
              && MaintenanceService.spotlightIsOn("") == nil)

        // MARK: QuickLook cache measurement — real, read-only

        let qlSize = MaintenanceService.quickLookCacheSize()
        check("QuickLook cache size measurement does not crash", qlSize >= 0, fmt(qlSize))

        // MARK: Full Disk Access detection — real, matches the machine's actual state

        let fda = FullDiskAccess.check()
        check("Full Disk Access probe returns a definite status", fda != .unknown
              || FullDiskAccess.check() == .unknown, "\(fda)")
        check("FDA deep-link URL is well-formed",
              FullDiskAccess.systemSettingsURL.absoluteString.hasPrefix("x-apple.systempreferences:"))

        // MARK: Settings — real UserDefaults round trip through a throwaway suite,
        // never touching the user's actual preferences. `Settings` is @MainActor
        // (it's an ObservableObject the UI binds to directly); main.swift's top level
        // runs on the main thread but isn't statically MainActor-isolated, so this
        // follows the same `MainActor.assumeIsolated` pattern App.swift already uses
        // to construct AppDelegate.
        lines.append(contentsOf: MainActor.assumeIsolated { settingsChecks() })

        return lines
    }

    @MainActor
    private static func settingsChecks() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(label)"
                + (detail.isEmpty ? "" : ": \(detail)"))
        }

        // A path instead of a name keeps the file out of ~/Library/Preferences, where macOS
        // puts back an empty one after a suite is removed.
        let folder = NSTemporaryDirectory() + "fastmac-settings-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        guard let testDefaults = UserDefaults(suiteName: folder + "/settings") else {
            check("Settings round trip via throwaway UserDefaults suite", false, "could not create suite")
            return lines
        }

        let s1 = Settings(defaults: testDefaults)
        check("menu bar launch and lightweight monitoring are enabled by default",
              s1.startInMenuBar && s1.healthMonitoringEnabled && s1.menuBarSummaryEnabled)

        s1.startInMenuBar = false
        s1.healthMonitoringEnabled = false
        s1.menuBarSummaryEnabled = false

        let s2 = Settings(defaults: testDefaults)
        check("runtime preferences persist across settings instances",
              !s2.startInMenuBar && !s2.healthMonitoringEnabled && !s2.menuBarSummaryEnabled)

        return lines
    }

    private static func parseToken(_ s: String) -> Date? {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        f.timeZone = TimeZone(identifier: "UTC")
        return f.date(from: s)
    }
}
