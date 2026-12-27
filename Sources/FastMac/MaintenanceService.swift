import Foundation
import AppKit

// MARK: - System Maintenance
//
// Everything here either only reads, or does one small thing in this person's own account
// after they press its button. What needs an administrator is in Privileged.swift.
//
// Every `Process` invocation below uses an absolute executable path and a fixed,
// hand-written argument list. None of it is built by concatenating user input into a
// shell string.

// MARK: Shelling out, once, carefully

enum Shell {
    struct Result { let status: Int32; let stdout: String; let stderr: String }

    /// Runs `path` with `args`, waiting up to `timeout` seconds. Never goes through
    /// `/bin/sh`; `path` must already be absolute.
    @discardableResult
    static func run(_ path: String, _ args: [String] = [], timeout: TimeInterval = 25) -> Result {
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return Result(status: -1, stdout: "", stderr: "\(path) is not present on this machine")
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(); let errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        do {
            try p.run()
        } catch {
            return Result(status: -1, stdout: "", stderr: error.localizedDescription)
        }

        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if p.isRunning { p.terminate(); return Result(status: -2, stdout: "", stderr: "timed out") }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        return Result(status: p.terminationStatus,
                      stdout: String(data: outData, encoding: .utf8) ?? "",
                      stderr: String(data: errData, encoding: .utf8) ?? "")
    }
}

// MARK: - Time Machine local snapshots

struct LocalSnapshot: Identifiable, Hashable {
    let volume: String     // the mount point tmutil enumerated this under, e.g. "/"
    let dateToken: String  // the raw token tmutil printed — this exact string is what
                            // `tmutil deletelocalsnapshots <token>` expects
    let date: Date?         // parsed, when the token matches the usual yyyy-MM-dd-HHmmss shape

    var id: String { volume + "|" + dateToken }
    var displayDate: String {
        guard let date else { return dateToken }
        let f = DateFormatter()
        f.dateStyle = .medium; f.timeStyle = .short
        return f.string(from: date)
    }
}

enum TimeMachineSnapshots {
    private static let tokenFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        f.timeZone = TimeZone(identifier: "UTC")  // tmutil timestamps its tokens in UTC
        return f
    }()

    /// Volumes worth asking tmutil about. Root is always present; the Data volume is
    /// where local snapshots on a modern (volume-group / sealed-system) Mac actually live.
    static func candidateVolumes() -> [String] {
        var vols = ["/"]
        if FileManager.default.fileExists(atPath: "/System/Volumes/Data") {
            vols.append("/System/Volumes/Data")
        }
        return vols
    }

    /// `tmutil listlocalsnapshotdates <volume>` — one bare date token per line after a
    /// header line. This is the read-only, non-destructive half of snapshot management.
    static func list(volume: String) -> [LocalSnapshot] {
        let r = Shell.run(MaintenanceService.tmutilPath, ["listlocalsnapshotdates", volume])
        guard r.status == 0 else { return [] }
        var out: [LocalSnapshot] = []
        for rawLine in r.stdout.split(separator: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, line.lowercased().hasPrefix("snapshot") == false else { continue }
            out.append(LocalSnapshot(volume: volume, dateToken: line,
                                      date: tokenFormat.date(from: line)))
        }
        return out.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    static func listAll() -> [LocalSnapshot] {
        // A snapshot spanning the whole volume group shows up under both mount points;
        // de-duplicate by date token so the list reflects distinct snapshots, not
        // distinct volumes that happened to enumerate the same one.
        var seen = Set<String>()
        var out: [LocalSnapshot] = []
        for v in candidateVolumes() {
            for s in list(volume: v) where seen.insert(s.dateToken).inserted {
                out.append(s)
            }
        }
        return out.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    /// Thins exactly one local snapshot. This is the one genuinely destructive call in
    /// this file — it is never invoked except from the UI, behind an explicit confirm,
    /// and every call is written to `Audit.log` regardless of outcome. It intentionally
    /// takes a `LocalSnapshot` rather than a bare string so a caller can't hand it an
    /// arbitrary, unvalidated token.
    static func delete(_ snapshot: LocalSnapshot) -> Shell.Result {
        let r = Shell.run(MaintenanceService.tmutilPath,
                           ["deletelocalsnapshots", snapshot.dateToken], timeout: 120)
        Audit.log(r.status == 0 ? "tm-snapshot-thinned" : "tm-snapshot-thin-failed",
                  bytes: 0, path: "\(snapshot.volume) @ \(snapshot.dateToken)")
        return r
    }
}

// MARK: - Purgeable space
//
// "Purgeable" is not a folder you can open and empty. It is the gap between what a
// volume reports as plainly free and what it could free under storage pressure — local
// TM snapshots, some caches, iCloud-evictable files. macOS reclaims it itself when
// needed; nothing here pretends to reclaim it directly.

struct VolumeSpace {
    let volume: String
    let totalBytes: Int64
    let availableBytes: Int64            // what Finder/df calls "available" today
    let availableImportantBytes: Int64   // what the OS could make available under pressure
    var purgeableBytes: Int64 { max(0, availableImportantBytes - availableBytes) }
}

enum PurgeableSpace {
    /// Framework APIs, not `df` — `URLResourceValues` is the documented way to ask APFS
    /// for these numbers and needs no subprocess.
    static func info(volume: String = "/") -> VolumeSpace? {
        let url = URL(fileURLWithPath: volume)
        let keys: Set<URLResourceKey> = [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
        ]
        guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
        let total = Int64(v.volumeTotalCapacity ?? 0)
        let avail = Int64(v.volumeAvailableCapacity ?? 0)
        let important = v.volumeAvailableCapacityForImportantUsage.map { Int64($0) } ?? avail
        return VolumeSpace(volume: volume, totalBytes: total, availableBytes: avail,
                           availableImportantBytes: important)
    }
}

// MARK: - Safe maintenance actions

struct MaintVerdict {
    /// A size where one can be measured, otherwise empty.
    var headline = ""
    /// False when there is nothing to gain right now.
    var worthDoing = true
}

struct MaintAction: Identifiable {
    let id: String
    let title: String
    let explanation: String
    var verdict: () -> MaintVerdict = { MaintVerdict() }
    let perform: () -> Shell.Result
}

enum MaintenanceService {
    // Absolute paths only. Checked for existence before every run via
    // `FileManager.isExecutableFile`, so a missing tool fails loudly, not silently.
    static let tmutilPath = "/usr/bin/tmutil"
    static let lsregisterPath =
        "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    static let mdutilPath = "/usr/bin/mdutil"
    static let atsutilPath = "/usr/bin/atsutil"
    static let qlmanagePath = "/usr/bin/qlmanage"

    static func toolExists(_ path: String) -> Bool {
        FileManager.default.isExecutableFile(atPath: path)
    }

    // MARK: Spotlight status (read-only, no admin)

    static func spotlightStatus(volume: String = "/") -> String {
        spotlightStatusText(Shell.run(mdutilPath, ["-s", volume]))
    }

    /// An empty successful reply is also unavailable, rather than a blank UI verdict.
    static func spotlightStatusText(_ result: Shell.Result) -> String {
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let error = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.status != 0 {
            let reason = !error.isEmpty ? error
                : (!output.isEmpty ? output : "mdutil exited with status \(result.status)")
            return "Spotlight status unavailable: \(String(reason.prefix(500)))"
        }

        var lines = output.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        // mdutil normally starts with "/:"; a one-line indexing result has no header.
        if let first = lines.first, first.hasPrefix("/"), first.hasSuffix(":") {
            lines.removeFirst()
        }
        let status = lines.joined(separator: " ")
        guard !status.isEmpty else {
            let reason = error.isEmpty ? "mdutil returned no indexing status" : error
            return "Spotlight status unavailable: \(String(reason.prefix(500)))"
        }
        return status
    }

    /// Whether this disk is being indexed; nil when macOS did not say.
    static func spotlightIsOn(_ status: String) -> Bool? {
        let text = status.lowercased()
        if text.hasPrefix("spotlight status unavailable") { return nil }
        if text.contains("disabled") { return false }
        return text.contains("indexing enabled") ? true : nil
    }

    // MARK: QuickLook thumbnail cache (measurable, no admin)

    /// The per-user cache root macOS actually uses — inside `/var/folders/...`, not
    /// under `~/Library`, so reading it needs no special entitlement.
    static var darwinUserCacheDir: String? {
        let r = Shell.run("/usr/bin/getconf", ["DARWIN_USER_CACHE_DIR"])
        let path = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    static func quickLookCacheSize() -> Int64 {
        guard let base = darwinUserCacheDir else { return 0 }
        return Analysis.sizeOf(base + "com.apple.QuickLook.thumbnailcache")
    }

    static func clearQuickLookThumbnailCache() -> Shell.Result {
        let r1 = Shell.run(qlmanagePath, ["-r", "cache"])
        let r2 = Shell.run(qlmanagePath, ["-r"])
        Audit.log("quicklook-cache-cleared", bytes: 0, path: "qlmanage -r cache; qlmanage -r")
        return r1.status == 0 ? r2 : r1
    }

    // MARK: Launch Services database (no admin — it's the user's own registration DB)

    /// Re-registers every app. Deliberately without `-kill`, which wipes the database
    /// first and with it every "open with" choice the user has made.
    static func rebuildLaunchServicesDatabase() -> Shell.Result {
        let r = Shell.run(lsregisterPath,
                           ["-r", "-domain", "local", "-domain", "system", "-domain", "user"],
                           timeout: 60)
        Audit.log("launch-services-rebuilt", bytes: 0, path: lsregisterPath)
        return r
    }

    // MARK: Fonts — per-user is safe; system-wide needs admin (atsutil says so itself)

    static func clearUserFontCache() -> Shell.Result {
        let r = Shell.run(atsutilPath, ["databases", "-removeUser"])
        Audit.log("font-cache-cleared-user", bytes: 0, path: atsutilPath)
        return r
    }

    // MARK: the list the page shows

    static func actions() -> [MaintAction] {
        [
            MaintAction(id: "launch-services-rebuild", title: "Fix the Open With menu",
                        explanation: "When it lists an app twice, or files open in the wrong app. Your own choices stay.",
                        perform: rebuildLaunchServicesDatabase),
            MaintAction(id: "quicklook-cache", title: "Refresh previews",
                        explanation: "When a preview shows an old version of a file. macOS draws them again as needed.",
                        verdict: {
                            let size = quickLookCacheSize()
                            return MaintVerdict(headline: size > 0 ? fmt(size) : "Nothing stored", worthDoing: size > 0)
                        },
                        perform: clearQuickLookThumbnailCache),
            MaintAction(id: "font-cache-user", title: "Reset fonts",
                        explanation: "When letters look garbled or a removed font stays around. Open the app again afterwards.",
                        perform: clearUserFontCache),
        ]
    }
}

// MARK: - Full Disk Access detection
//
// FastMac under-reports silently without FDA: whole Library subtrees read back empty
// instead of erroring, and the scan totals look plausible but are wrong. Detecting this
// matters more than almost anything else in Settings.
//
// The brief's suggested probe path, `~/Library/Application Support/com.apple.TCC`,
// does not exist as a real directory on a stock account (confirmed on this machine —
// it's ENOENT, not EPERM), which would read as "has FDA" by accident. The system-level
// TCC database always exists and is SIP+TCC protected even from processes running as
// root, so a permission failure reading it is unambiguous. If for some reason that path
// is missing too, fall back to `~/Library/Safari`, which macOS creates for every account
// and which is one of the well-known protected paths without FDA.

enum FullDiskAccess {
    enum Status { case granted, denied, unknown }

    private static let probes = [
        "/Library/Application Support/com.apple.TCC/TCC.db",
        NSHomeDirectory() + "/Library/Safari",
        NSHomeDirectory() + "/Library/Mail",
    ]

    static func check() -> Status {
        for path in probes {
            let fd = open(path, O_RDONLY)
            if fd >= 0 {
                close(fd)
                return .granted
            }
            let e = errno
            if e == ENOENT { continue }          // doesn't exist here — try the next probe
            if e == EPERM || e == EACCES { return .denied }
            // Some other error (e.g. it's a directory and O_RDONLY still worked, or a
            // transient issue) — try the next probe rather than guessing.
        }
        return .unknown
    }

    /// Privacy & Security → Full Disk Access. macOS 13 and later register the pane as
    /// a Settings extension; the legacy identifier is kept as a fallback.
    static let systemSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")!
    static let legacySystemSettingsURL =
        URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    @discardableResult
    static func openSettings() -> Bool {
        NSWorkspace.shared.open(systemSettingsURL) || NSWorkspace.shared.open(legacySystemSettingsURL)
    }

    /// Set when the user leaves for System Settings, so a relaunch through
    /// "Quit & Reopen" can confirm access and offer the rescan they were after.
    static let pendingRescanKey = "FastMac.FullDiskAccess.PendingRescan"
    /// Set when the user chooses to scan without access; stops the pre-scan prompt.
    static let skipScanPromptKey = "FastMac.FullDiskAccess.SkipScanPrompt"

    /// Ask before a whole-disk scan only when access is known to be missing and the
    /// user has not already chosen to scan without it. An undetermined status is not
    /// treated as denied.
    static func shouldPromptBeforeScan(status: Status, skipped: Bool) -> Bool {
        status == .denied && !skipped
    }
}
