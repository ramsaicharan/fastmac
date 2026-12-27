import Foundation
import Combine
import AppKit
import CoreServices

// MARK: - Storage watch
//
// The health monitor compares free space with a fixed threshold. That cannot see what fills a
// Mac: steady growth in one place. This watches rate and place, at three costs:
//   • every 30 minutes, almost free: free space and swap, and one listing of the temporary
//     folders for browser profiles that test runs left behind;
//   • about once a day, at the lowest priority: a full look for files that can go (`Cleaner`),
//     large apps nobody opens, and old runs in code projects;
//   • never a scan of its own: it reads the summaries of scans you ran yourself.
// It runs only while FastMac is open and skips the daily look in Low Power Mode. It deletes
// nothing by itself, unless you turned on "Clean dead files every day". Then it deletes only
// what no tool can use again, and checks each file once more just before it goes.

// MARK: Findings

struct StorageFinding: Identifiable {
    enum Kind: String, Codable { case filling, clean, dormantApps, staleScan, leftovers }

    enum Action: Equatable {
        /// Opens the Clean list.
        case clean
        /// Opens the screen where the judgement is made.
        case open(ViewKind)
    }

    let id: String
    let kind: Kind
    let title: String
    /// The evidence: what was measured, so the claim can be checked.
    let detail: String
    let bytes: Int64?
    var urgency: HealthStatus
    let action: Action
    let actionTitle: String

    var sizeText: String? { bytes.map(fmt) }
}

// MARK: Free-space trend

/// Free-space readings over time, and an honest forward projection from them.
struct FreeSpaceTrend: Codable {
    struct Point: Codable, Equatable { var at: Date; var free: Int64; var swap: Int64? }

    var points: [Point] = []

    static let spacing: TimeInterval = 30 * 60
    static let retention: TimeInterval = 14 * 86_400
    static let window: TimeInterval = 72 * 3_600
    /// Below this, daily wobble from swap, purgeable space and APFS housekeeping
    /// is louder than any real trend, so nothing is projected.
    static let minimumDecline: Double = 1_073_741_824

    mutating func record(free: Int64, swap: Int64? = nil, at now: Date) {
        guard free >= 0 else { return }
        if let last = points.last, last.at <= now, now.timeIntervalSince(last.at) < Self.spacing { return }
        points.append(Point(at: now, free: free, swap: swap))
        // A clock change can leave readings in the future; they would bend the fit.
        points.removeAll { now.timeIntervalSince($0.at) > Self.retention || $0.at > now.addingTimeInterval(60) }
    }

    /// Bytes per day that free space is falling, from a least-squares fit over the last
    /// 72 hours. nil when there are too few readings, or they span too little time, to
    /// support any claim; 0 when free space is steady or growing.
    func declinePerDay(now: Date) -> Double? {
        let recent = points.filter { $0.at <= now && now.timeIntervalSince($0.at) <= Self.window }
        guard recent.count >= 4, let first = recent.first, let last = recent.last,
              last.at.timeIntervalSince(first.at) >= 6 * 3_600 else { return nil }
        let xs = recent.map { $0.at.timeIntervalSince(first.at) / 86_400 }
        let ys = recent.map { Double($0.free) }
        let n = Double(xs.count)
        let mx = xs.reduce(0, +) / n, my = ys.reduce(0, +) / n
        var num = 0.0, den = 0.0
        for i in xs.indices {
            num += (xs[i] - mx) * (ys[i] - my)
            den += (xs[i] - mx) * (xs[i] - mx)
        }
        guard den > 0 else { return nil }
        let slope = num / den
        return slope < 0 ? -slope : 0
    }

    /// How much swap grew over the past day. macOS keeps swap on the same disk, so memory
    /// that does not fit comes straight out of free space.
    func swapGrowth(now: Date) -> Int64 {
        let day = points.filter { $0.at <= now && now.timeIntervalSince($0.at) <= 86_400 }.compactMap(\.swap)
        guard let first = day.first, let last = day.last else { return 0 }
        return max(0, last - first)
    }

    /// Days until free space reaches `floor` at the current rate, or nil when no
    /// meaningful decline is measured.
    func daysUntil(floor: Int64, currentFree: Int64, now: Date) -> Double? {
        guard let decline = declinePerDay(now: now), decline >= Self.minimumDecline else { return nil }
        let room = Double(currentFree - floor)
        return room <= 0 ? 0 : room / decline
    }
}

// MARK: Leftover browser profiles in the temp folders

/// Headless-Chrome test runs that create a profile with `mkdtemp` and never delete it:
/// named ones (`fbp-*`, `aaa-view-check.*`), and the hidden `.org.chromium.Chromium.*` /
/// `.com.google.Chrome.*` folders Chrome makes itself when a run passes no profile.
///
/// The temp folders are outside the paths `Safety.canDelete` allows, deliberately. This has
/// its own, narrower gate instead: a candidate must be a direct child of *this user's* temp
/// folder or of `/private/tmp`, owned by this user, a real directory (not a symlink),
/// recognisably a Chromium profile, and idle — with no browser holding it — at the moment
/// it is deleted.
enum TempBrowserProfiles {
    static var directory: String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return NSTemporaryDirectory() }
        return String(cString: buffer)
    }

    /// The shared temp folder. Scripts that pass `--user-data-dir=$(mktemp -d)` with a
    /// template land here, so it holds the same leaks. Only folders this user owns count.
    static let sharedTemp = "/private/tmp"

    static var directories: [String] { [directory, sharedTemp] }

    /// Hidden folders are skipped, except the ones Chromium names for itself.
    static let hiddenPrefixes = [".org.chromium.Chromium.", ".com.google.Chrome."]

    static func isCandidateName(_ name: String) -> Bool {
        !name.hasPrefix(".") || hiddenPrefixes.contains { name.hasPrefix($0) }
    }

    static func ownedByUser(_ path: String) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_uid == getuid()
    }

    static let idleAfter: TimeInterval = 30 * 60
    static let markers = ["Local State", "DevToolsActivePort", "Default"]
    /// Names only Chromium writes at the top of a profile. "Default" and "Local State" alone
    /// could be anyone's; two of these together are a browser profile.
    static let evidence = ["Local State", "DevToolsActivePort", "Default/Preferences", "Last Version", "First Run", "Variations",
                           "SingletonLock", "GrShaderCache", "ShaderCache", "GraphiteDawnCache", "Safe Browsing", "BrowserMetrics",
                           "component_crx_cache", "segmentation_platform", "Crashpad"]

    struct Reading: Equatable {
        /// Left by a program, by their names.
        var idle: [String] = []
        /// Just as idle, but somebody may have picked the name, and signed in to things there.
        var others: [String] = []
        var active = 0
    }

    // MARK: Whose is it?

    /// Which of these names did a program make up? The ones test tools are known to use, and
    /// rows: test runs leave many that differ only in a random ending. One name that merely
    /// looks random proves nothing, since "chrome-crm2db" is a name people pick.
    static func throwaway(_ names: [String]) -> Set<String> {
        var out = Set(names.filter(isToolName))
        let rows = Dictionary(grouping: names) { name in ending(name).map { "\($0.stem)\u{0}\($0.last.count)" } ?? "" }
        for (row, names) in rows where !row.isEmpty {
            let random = names.filter { ending($0).map { looksRandom($0.last) } == true }
            if random.count >= 3 { out.formUnion(random) }
            // Among this many, chance also makes some that are nearly words.
            if random.count >= 10 { out.formUnion(names.filter { ending($0).map { isMix($0.last) && readable($0.last).letters * 4 < $0.last.count * 3 } == true }) }
        }
        return out
    }

    private static func isToolName(_ name: String) -> Bool {
        let tools = #/\.(org\.chromium\.Chromium|com\.google\.Chrome)\.[A-Za-z0-9]{6}|playwright_[a-z]+dev_profile-[A-Za-z0-9]{6}|puppeteer_dev_([a-z]+_)?profile-[A-Za-z0-9]{6}|scoped_dir[0-9]+_[0-9]+|lighthouse\.X{7}\.[A-Za-z0-9]{8}/#
        if name.wholeMatch(of: tools) != nil || UUID(uuidString: String(name.suffix(36))) != nil { return true }
        if let last = ending(name)?.last, last.wholeMatch(of: #/1[0-9]{9}([0-9]{3})?/#) != nil { return true }      // the time, in seconds or milliseconds
        // Python's own: "tmp" and eight characters. "tmp_twitter" and "tmplogin2fa" have a word in them.
        guard let made = name.wholeMatch(of: #/tmp([a-z0-9][a-z0-9_]{7})/#)?.output.1 else { return false }
        return made.contains(#/[0-9][a-z]/#) && readable(made).letters * 2 < made.count
    }

    /// Letters, or letters and digits: never a date or a port.
    private static func isMix(_ text: Substring) -> Bool { text.contains(where: \.isLetter) && text.wholeMatch(of: #/[A-Za-z0-9]+/#) != nil }

    /// Random text falls into many short pieces, and few of them could be words.
    private static func looksRandom(_ text: Substring) -> Bool {
        guard (6...12).contains(text.count), isMix(text) else { return false }
        let found = readable(text)
        return found.pieces * 2 >= text.count && found.letters * 2 < text.count
    }

    /// Splits "myApp12" into "my", "App" and "12", and counts the characters in pieces that
    /// could be words, or a number at the end.
    private static func readable(_ text: Substring) -> (pieces: Int, letters: Int) {
        let pieces = text.matches(of: #/[A-Z]?[a-z]+|[A-Z]+(?![a-z])|[A-Z]|[0-9]+/#).map(\.output)
        let letters = pieces.enumerated().reduce(0) { sum, piece in
            let text = piece.element
            if text.first?.isNumber == true { return sum + (piece.offset > 0 && piece.offset == pieces.count - 1 && text.count > 1 ? text.count : 0) }
            return sum + (text.count > 2 && (text.allSatisfy(\.isUppercase) || text.lowercased().contains(where: "aeiouy".contains)) ? text.count : 0)
        }
        return (pieces.count, letters)
    }

    private static func ending(_ name: String) -> (stem: Substring, last: Substring)? {
        guard let mark = name.lastIndex(where: { "-_.".contains($0) }), mark > name.startIndex else { return nil }
        return (name[...mark], name[name.index(after: mark)...])
    }

    /// Used again more than a day after it was made. A test run is over long before that.
    static func wasKept(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) == 0, let newest = newestActivity(path) else { return true }
        return newest.timeIntervalSince1970 - TimeInterval(st.st_birthtimespec.tv_sec) > 86_400
    }

    static func isProfile(_ path: String) -> Bool {
        var found = 0
        var st = stat()
        for name in evidence where lstat(path + "/" + name, &st) == 0 {
            found += 1
            if found == 2 { return true }
        }
        return false
    }

    /// Chromium keeps a `SingletonLock` symlink, "host-pid", in a profile its browser is
    /// using. A live pid means in use, whatever the timestamps say. A stale lock (left by
    /// a killed test run, which is exactly the leak) points at a pid that is gone.
    static func lockHolderAlive(_ path: String) -> Bool {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path + "/SingletonLock"),
              let last = target.split(separator: "-").last, let pid = pid_t(last), pid > 0 else { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM          // exists, owned by someone else
    }

    static func newestActivity(_ path: String) -> Date? {
        let fm = FileManager.default
        let dates = ([path] + markers.map { path + "/" + $0 }).compactMap {
            (try? fm.attributesOfItem(atPath: $0))?[.modificationDate] as? Date
        }
        return dates.max()
    }

    static func isIdle(_ path: String, now: Date) -> Bool {
        guard isProfile(path), !lockHolderAlive(path),
              let newest = newestActivity(path) else { return false }
        return now.timeIntervalSince(newest) >= idleAfter
    }

    private static func isDirectChild(_ path: String, of directories: [String]) -> Bool {
        let item = URL(fileURLWithPath: path).standardizedFileURL
        let parent = item.deletingLastPathComponent().path
        guard directories.contains(where: { URL(fileURLWithPath: $0).standardizedFileURL.path == parent }),
              isCandidateName(item.lastPathComponent), ownedByUser(item.path) else { return false }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: item.path, isDirectory: &isDir), isDir.boolValue,
              (try? FileManager.default.destinationOfSymbolicLink(atPath: item.path)) == nil else { return false }
        return true
    }

    static func read(directories: [String] = directories, now: Date = Date()) -> Reading {
        var reading = Reading(), idle: [String] = [], names: [String] = []
        // One listing per folder with entry types prefetched. A temp folder can hold tens of
        // thousands of small files; only real directories are worth probing for markers.
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey]
        for directory in directories {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: URL(fileURLWithPath: directory), includingPropertiesForKeys: keys,
                options: []) else { continue }
            for entry in entries {
                guard isCandidateName(entry.lastPathComponent),
                      let values = try? entry.resourceValues(forKeys: Set(keys)),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                // Keep the caller's spelling of the folder: URL listing resolves /var to
                // /private/var, and a path that changes form between read and clear would
                // no longer match what the user was shown.
                let path = (directory as NSString).appendingPathComponent(entry.lastPathComponent)
                guard ownedByUser(path), isProfile(path) else { continue }
                names.append(entry.lastPathComponent)
                if isIdle(path, now: now) { idle.append(path) } else { reading.active += 1 }
            }
        }
        // Judged with the ones in use: a test that is running now names its folder the same way.
        let made = throwaway(names)
        for path in idle.sorted() {
            if made.contains((path as NSString).lastPathComponent), !wasKept(path) { reading.idle.append(path) } else { reading.others.append(path) }
        }
        return reading
    }

    /// Measures at most `sampleLimit` of them; with more than that, the total is an estimate.
    static func size(of paths: [String], sampleLimit: Int = 5) -> (bytes: Int64, estimated: Bool) {
        guard paths.count > sampleLimit else { return (paths.reduce(0) { $0 + Analysis.sizeOf($1) }, false) }
        let step = Double(paths.count) / Double(sampleLimit)
        let sample = (0..<sampleLimit).map { paths[Int(Double($0) * step)] }
        return (Int64(Double(sample.reduce(0) { $0 + Analysis.sizeOf($1) }) / Double(sampleLimit) * Double(paths.count)), true)
    }

    /// Deletes idle profiles outright (not to the Trash, where they would keep their space).
    /// The folders are read again first, and each profile is checked once more in the moment
    /// it goes, so one that a new test run picked up is left alone. One that may be somebody's
    /// own goes only when `handMade` says that is what was agreed to.
    static func clear(_ paths: [String], handMade: Bool = false, directories: [String] = directories, now: Date = Date(), holding: String = Remover.holding,
                      uses: () -> [OpenFiles.Use] = { [] }, log: Bool = true, progress: (Int64) -> Void = { _ in }) -> (moved: Int, skipped: Int, bytes: Int64) {
        var moved = 0, skipped = 0, bytes: Int64 = 0
        let reading = read(directories: directories, now: now), agreed = Set(handMade ? reading.idle + reading.others : reading.idle)
        for path in paths {
            guard agreed.contains(path), isDirectChild(path, of: directories), isIdle(path, now: now), OpenFiles.inUse(path, in: uses()) == nil,
                  let target = Remover.Target(path, bytes: Analysis.sizeOf(path)), let held = try? Remover.take(target, holding: holding) else { skipped += 1; continue }
            var freed: Int64 = 0
            let left = Remover.empty(held) { freed += $0; progress($0) }
            moved += 1
            bytes += left == 0 ? target.bytes : min(freed, target.bytes)
            if log { Audit.log("deleted", bytes: target.bytes, path: path) }
        }
        return (moved, skipped, bytes)
    }
}

// MARK: Large apps nobody opens

struct AppUse: Codable, Equatable {
    var name: String
    var path: String
    var bytes: Int64
    var lastUsed: Date?
    var installed: Date?
    var bundleModified: Date?
}

enum DormantApps {
    static let minimumBytes: Int64 = 1_073_741_824
    static let dormantAfter: TimeInterval = 120 * 86_400

    /// The app whose toolchain the command line is using. Spotlight records only launches
    /// from Finder and the Dock, so Xcode used through `swift` or `xcodebuild` looks
    /// "never used" when it is in daily use.
    static func activeDeveloperApp() -> String? {
        let link = ProcessInfo.processInfo.environment["DEVELOPER_DIR"]
            ?? (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        guard let link, let range = link.range(of: ".app") else { return nil }
        return String(link[..<range.upperBound])
    }

    static func lastUsed(_ path: String) -> Date? {
        guard let item = MDItemCreate(nil, path as CFString) else { return nil }
        return MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
    }

    static func select(_ apps: [AppUse], now: Date, excluding: Set<String>) -> [AppUse] {
        apps.filter { app in
            guard app.bytes >= minimumBytes, !excluding.contains(app.path) else { return false }
            // Never used: judge by how long it has been installed, so a fresh install is not flagged.
            guard let reference = app.lastUsed ?? app.installed else { return false }
            return now.timeIntervalSince(reference) >= dormantAfter
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Refreshes the inventory, re-measuring a bundle only when it changed on disk.
    static func inventory(previous: [String: AppUse]) -> [String: AppUse] {
        var result: [String: AppUse] = [:]
        let fm = FileManager.default
        for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
            guard let names = try? fm.contentsOfDirectory(atPath: root) else { continue }
            for name in names where name.hasSuffix(".app") {
                let path = root + "/" + name
                let attrs = try? fm.attributesOfItem(atPath: path)
                let modified = attrs?[.modificationDate] as? Date
                var use = previous[path]
                if use == nil || use?.bundleModified != modified {
                    use = AppUse(name: String(name.dropLast(4)), path: path, bytes: Analysis.sizeOf(path),
                                 lastUsed: nil, installed: attrs?[.creationDate] as? Date, bundleModified: modified)
                }
                use?.lastUsed = lastUsed(path)
                result[path] = use
            }
        }
        return result
    }
}

// MARK: Policy

enum StorageWatchPolicy {
    static let fillingFloor: Int64 = 5 << 30
    static let cleanReportBytes: Int64 = 1 << 30
    static let cleanAttentionBytes: Int64 = 5 << 30
    static let growthWorthNaming: Int64 = 512 << 20
    static let staleScanAfter: TimeInterval = 21 * 86_400
    static let popupLimit = 1

    static func rank(_ status: HealthStatus) -> Int {
        switch status { case .critical: 0; case .attention: 1; case .comfortable: 2; case .unknown: 3 }
    }

    static func filling(trend: FreeSpaceTrend, free: Int64, clean: CleanSummary? = nil, before: CleanSummary? = nil,
                        canCompare: Bool = false, now: Date) -> StorageFinding? {
        guard let days = trend.daysUntil(floor: fillingFloor, currentFree: free, now: now), days <= 7,
              let decline = trend.declinePerDay(now: now) else { return nil }
        let when = days < 1 ? "within a day" : days < 1.5 ? "in about a day" : "in about \(Int(days.rounded())) days"
        return StorageFinding(
            id: "filling", kind: .filling,
            title: "Storage nearly full \(when)",
            detail: "Free space falls by about \(fmt(Int64(decline))) a day. " + (cause(trend: trend, clean: clean, before: before, now: now)
                ?? (canCompare ? "Compare your last scans to see what grew." : "A scan shows where it goes.")),
            bytes: nil, urgency: days <= 2 ? .critical : .attention,
            action: .open(canCompare ? .history : .folders), actionTitle: "See what grew")
    }

    /// What is behind it, as far as FastMac measured. nil rather than a guess.
    static func cause(trend: FreeSpaceTrend, clean: CleanSummary?, before: CleanSummary?, now: Date) -> String? {
        if let clean, let before, let line = clean.fastestGrowing(since: before), line.grew >= growthWorthNaming {
            return "\(line.title) grew by \(fmt(line.grew)) in the past \(span(now.timeIntervalSince(before.at)))."
        }
        let swap = trend.swapGrowth(now: now)
        return swap >= 1 << 30 ? "Swap, the memory macOS keeps on this disk, grew by \(fmt(swap)) in the past day." : nil
    }

    private static func span(_ seconds: TimeInterval) -> String {
        let hours = max(1, Int((seconds / 3_600).rounded()))
        if hours < 20 { return hours == 1 ? "hour" : "\(hours) hours" }
        let days = Int((Double(hours) / 24).rounded())
        return days <= 1 ? "day" : "\(days) days"
    }

    static func clean(_ summary: CleanSummary?) -> StorageFinding? {
        guard let summary, summary.offered >= cleanReportBytes else { return nil }
        return StorageFinding(
            id: "clean", kind: .clean, title: "Files you can clean", detail: "\(summary.names).", bytes: summary.offered,
            urgency: summary.offered >= cleanAttentionBytes ? .attention : .comfortable, action: .clean, actionTitle: "Clean…")
    }

    static func dormant(_ apps: [AppUse]) -> StorageFinding? {
        guard !apps.isEmpty else { return nil }
        let total = apps.reduce(0) { $0 + $1.bytes }
        let names = apps.prefix(3).map(\.name).joined(separator: ", ") + (apps.count > 3 ? " and \(apps.count - 3) more" : "")
        return StorageFinding(
            id: "dormant-apps", kind: .dormantApps,
            title: "\(apps.count) large app\(apps.count == 1 ? "" : "s") unused for 4+ months",
            detail: "\(names). macOS has no record of these being opened in that time.",
            bytes: total, urgency: .comfortable, action: .open(.apps), actionTitle: "Review apps")
    }

    static func staleScan(entries: [HistoryEntry], home: String = NSHomeDirectory(), now: Date) -> StorageFinding? {
        let homeScans = entries.filter { $0.root == home }.sorted { $0.scannedAt > $1.scannedAt }
        guard let latest = homeScans.first else {
            return StorageFinding(
                id: "no-scan", kind: .staleScan, title: "No full storage scan yet",
                detail: "A scan records what each folder holds, so FastMac can show what grew between scans.",
                bytes: nil, urgency: .comfortable, action: .open(.folders), actionTitle: "Scan now")
        }
        let age = now.timeIntervalSince(latest.scannedAt)
        guard age >= staleScanAfter else { return nil }
        var detail = "Your last scan was \(Int(age / 86_400)) days ago."
        var action: StorageFinding.Action = .open(.folders)
        if homeScans.count >= 2 {
            let before = Dictionary(homeScans[1].children.map { ($0.path, $0.bytes) }, uniquingKeysWith: max)
            if let grower = latest.children.map({ ($0, $0.bytes - (before[$0.path] ?? 0)) }).max(by: { $0.1 < $1.1 }),
               grower.1 >= 5 * 1_073_741_824 {
                detail += " Between your last two scans, \(grower.0.name) grew by \(fmt(grower.1))."
                action = .open(.history)
            }
        }
        return StorageFinding(
            id: "stale-scan", kind: .staleScan, title: "Time for a storage check-up",
            detail: detail + " A fresh scan shows what has grown since.",
            bytes: nil, urgency: .comfortable, action: action, actionTitle: action == .open(.history) ? "Compare scans" : "Scan now")
    }

    static let leftoversReportBytes: Int64 = 1_073_741_824
    static let leftoversAttentionBytes: Int64 = 5 * 1_073_741_824

    /// Old runs and render captures in projects, and agent working copies. A person looks at
    /// each one: they can hold the only copy of something.
    static func leftovers(_ reading: ProjectLeftovers.Reading) -> [StorageFinding] {
        var out: [StorageFinding] = []
        let runs = reading.cleanupItems
        let runBytes = runs.reduce(Int64(0)) { $0 + $1.bytes }
        if runBytes >= leftoversReportBytes {
            let projects = Set(runs.map(\.project))
            let captures = runs.filter { $0.kind == .renderCapture }.count
            let names = projects.sorted().prefix(3).joined(separator: ", ") + (projects.count > 3 ? " and \(projects.count - 3) more" : "")
            out.append(StorageFinding(
                id: "leftovers-runs", kind: .leftovers,
                title: "Old runs and captures in \(projects.count) project\(projects.count == 1 ? "" : "s")",
                detail: "\(names): \(runs.count - captures) older test or audit run\(runs.count - captures == 1 ? "" : "s") beyond the newest \(ProjectLeftovers.keepRuns) per folder"
                    + (captures > 0 ? ", and \(captures) frame capture\(captures == 1 ? "" : "s") behind finished videos" : "") + ".",
                bytes: runBytes, urgency: runBytes >= leftoversAttentionBytes ? .attention : .comfortable,
                action: .open(.cleanup), actionTitle: "Review"))
        }
        let copies = reading.worktreeItems
        let copyBytes = copies.reduce(Int64(0)) { $0 + $1.bytes }
        if copyBytes >= leftoversReportBytes {
            let tools = ListFormatter.localizedString(byJoining: Set(copies.compactMap(\.tool)).sorted())
            out.append(StorageFinding(
                id: "leftovers-worktrees", kind: .leftovers,
                title: "\(copies.count) working cop\(copies.count == 1 ? "y" : "ies") left by \(tools)",
                detail: "Agent tools keep a full copy of the project for every task. Copies of \(Set(copies.map(\.project)).sorted().joined(separator: ", ")). Push their branches before removing any.",
                bytes: copyBytes, urgency: copyBytes >= leftoversAttentionBytes ? .attention : .comfortable,
                action: .open(.cleanup), actionTitle: "Review"))
        }
        return out
    }

    /// Worst first. When the disk itself is short of room, every finding that would free
    /// a gigabyte or more is promoted, because that is when you need to know where to look.
    static func ranked(_ findings: [StorageFinding], diskStatus: HealthStatus) -> [StorageFinding] {
        let tight = diskStatus == .attention || diskStatus == .critical
        return findings.map { finding in
            var f = finding
            if tight, f.urgency == .comfortable, (f.bytes ?? 0) >= 1_073_741_824 { f.urgency = .attention }
            return f
        }
        .sorted {
            if rank($0.urgency) != rank($1.urgency) { return rank($0.urgency) < rank($1.urgency) }
            return ($0.bytes ?? 0) > ($1.bytes ?? 0)
        }
    }

    /// The popup always has its own Clean card. At most one other thing joins it, and only
    /// when it needs attention.
    static func popup(_ ranked: [StorageFinding]) -> [StorageFinding] {
        Array(ranked.filter { $0.kind != .clean && ($0.urgency == .attention || $0.urgency == .critical) }.prefix(popupLimit))
    }

    /// Findings worth a notification: a rise into attention or critical, once per rise.
    static func notifiable(_ finding: StorageFinding, previouslyNotified: String?) -> Bool {
        guard [.filling, .clean].contains(finding.kind),
              finding.urgency == .attention || finding.urgency == .critical else { return false }
        guard let previous = previouslyNotified.flatMap(HealthStatus.init(rawValue:)) else { return true }
        return rank(finding.urgency) < rank(previous)
    }
}

// MARK: Persisted state

struct StorageWatchState: Codable {
    static let currentVersion = 1
    var version = StorageWatchState.currentVersion
    var trend = FreeSpaceTrend()
    // Optional, so a state file written before these existed still loads.
    /// The newest look, and the daily one before it, which together show what grew.
    var clean: CleanSummary?
    var cleanBefore: CleanSummary?
    /// What the daily clean last deleted by itself.
    var cleanedByItself: Cleaned?
    var dailyAt: Date?
    var apps: [String: AppUse] = [:]
    var leftovers: ProjectLeftovers.Reading?
    /// Finding id → the urgency it was last notified at, so a notification fires on a rise only.
    var notified: [String: String] = [:]

    struct Cleaned: Codable, Equatable { var at: Date; var bytes: Int64 }

    static var defaultURL: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".fastmac/storage-watch.json")
    }

    /// A missing, truncated or future-version file starts fresh rather than failing.
    static func load(from url: URL = defaultURL) -> StorageWatchState {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return StorageWatchState() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let state = try? decoder.decode(StorageWatchState.self, from: data),
              state.version <= currentVersion else { return StorageWatchState() }
        return state
    }

    func save(to url: URL = defaultURL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(self) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

// MARK: - The watcher

@MainActor
final class StorageWatch: ObservableObject {
    /// For previews and render checks: never samples, never touches disk.
    static let inert = StorageWatch(persists: false, startsTimers: false, engine: .none)

    static let interval: TimeInterval = 30 * 60
    static let tolerance: TimeInterval = 5 * 60
    static let dailyAfter: TimeInterval = 20 * 3_600
    /// When the disk is short of room, the daily look runs every few hours instead.
    static let tightAfter: TimeInterval = 6 * 3_600

    @Published private(set) var findings: [StorageFinding] = []
    @Published private(set) var popupFindings: [StorageFinding] = []
    @Published private(set) var lastChecked: Date?
    @Published private(set) var cleanedByItself: StorageWatchState.Cleaned?

    /// The Clean flow. It outlives the popup and the dashboard, so a clean goes on when both close.
    let cleaning: CleanCenter
    var diskStatus: () -> HealthStatus = { .unknown }
    var cleansByItself: () -> Bool = { false }
    /// Notifications are delivered by AlertManager, which owns permission and snoozing.
    /// Returns whether delivery was attempted, so a refused attempt does not use up the rise.
    var onRise: (StorageFinding) -> Bool = { _ in false }

    private let persists: Bool
    private let startsTimers: Bool
    private var state: StorageWatchState
    private var timer: Timer?
    private var startTask: Task<Void, Never>?
    private var tickInFlight = false
    private var history: [HistoryEntry] = []
    private var historyStamp: Date?
    private var free: Int64 = 0

    init(persists: Bool = true, startsTimers: Bool = true, engine: CleanCenter.Engine = .real) {
        self.persists = persists
        self.startsTimers = startsTimers
        let state = persists ? StorageWatchState.load() : StorageWatchState()
        self.state = state
        cleaning = CleanCenter(engine: engine, summary: state.clean)
        cleanedByItself = state.cleanedByItself
        cleaning.onChange = { [weak self] in self?.remember($0) }
    }

    var isRunning: Bool { timer != nil }

    func start() {
        guard startsTimers, timer == nil else { return }
        // Let launch settle first; the popup's own refresh covers anyone who opens it sooner.
        startTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled else { return }
            self?.tick()
        }
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        timer.tolerance = Self.tolerance
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        startTask?.cancel(); startTask = nil
        timer?.invalidate(); timer = nil
    }

    /// The almost-free part only, for when the popup opens. Skipped if a reading is minutes old.
    func refreshIfStale() {
        guard startsTimers else { return }
        if let lastChecked, Date().timeIntervalSince(lastChecked) < 120 { return }
        tick(allowDaily: false)
    }

    private var dailyDue: Bool {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return false }
        guard let last = state.dailyAt else { return true }
        let after = (diskStatus() == .attention || diskStatus() == .critical) ? Self.tightAfter : Self.dailyAfter
        return Date().timeIntervalSince(last) >= after
    }

    private struct Daily { let clean: CleanSummary; let cleaned: Int64; let apps: [String: AppUse]; let leftovers: ProjectLeftovers.Reading }

    func tick(allowDaily: Bool = true) {
        guard !tickInFlight else { return }
        tickInFlight = true
        let isDaily = allowDaily && dailyDue && cleaning.phase == .resting
        let byItself = isDaily && cleansByItself()
        let previousApps = state.apps, knownHistory = historyStamp, engine = cleaning.engine
        Task.detached(priority: .background) {
            let disk = MemoryProbe.diskFree(), swap = MemoryProbe.sample().swapUsed
            var daily: Daily?
            var profiles: [CleanItem] = []
            if isDaily {
                var items = engine.look()
                var cleaned: Int64 = 0
                if byItself {
                    let report = engine.clean(items.filter { $0.isDead && $0.blocked == nil }) { _ in }
                    items.removeAll { report.cleaned.contains($0.id) }
                    cleaned = report.bytes
                }
                daily = Daily(clean: CleanSummary(at: Date(), items: items), cleaned: cleaned,
                              apps: DormantApps.inventory(previous: previousApps), leftovers: ProjectLeftovers.read())
            } else {
                profiles = engine.profiles()
            }
            // Scans are read again only when one was added or deleted.
            let stamp = (try? FileManager.default.attributesOfItem(atPath: History.dir.path))?[.modificationDate] as? Date
            let history = stamp == knownHistory ? nil : History.loadAll()
            let results = (daily, profiles)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.tickInFlight = false
                let now = Date()
                self.lastChecked = now
                self.free = disk.free
                if disk.total > 0 { self.state.trend.record(free: disk.free, swap: swap, at: now) }
                if let history { self.history = history; self.historyStamp = stamp }
                if let daily = results.0 {
                    self.state.dailyAt = now
                    self.state.apps = daily.apps
                    self.state.leftovers = daily.leftovers
                    self.state.cleanBefore = self.state.clean
                    if daily.cleaned > 0 {
                        self.state.cleanedByItself = .init(at: now, bytes: daily.cleaned)
                        self.cleanedByItself = self.state.cleanedByItself
                    }
                    self.cleaning.settle(daily.clean)
                } else if self.cleaning.phase == .resting, let summary = self.cleaning.summary {
                    let fresh = CleanSummary(at: now, items: results.1).lines
                    self.cleaning.settle(CleanSummary(at: summary.at, lines: fresh + summary.without([Cleaner.profilesID, Cleaner.otherProfilesID]).lines))
                } else {
                    self.evaluate(free: disk.free, now: now)
                }
                if self.persists { self.state.save() }
            }
        }
    }

    private func remember(_ summary: CleanSummary) {
        state.clean = summary
        if persists { free = MemoryProbe.diskFree().free }
        evaluate(free: free, now: Date())
        if persists { state.save() }
    }

    /// Rebuilds the findings from the latest readings. Pure apart from notifications.
    func evaluate(free: Int64, now: Date) {
        var list: [StorageFinding] = []
        let canCompare = history.filter { $0.root == NSHomeDirectory() }.count >= 2
        if let filling = StorageWatchPolicy.filling(trend: state.trend, free: free, clean: state.clean, before: state.cleanBefore,
                                                    canCompare: canCompare, now: now) { list.append(filling) }
        if let clean = StorageWatchPolicy.clean(state.clean) { list.append(clean) }
        let developer = DormantApps.activeDeveloperApp()
        let excluded = Set([developer, Bundle.main.bundleURL.path].compactMap { $0 })
        if let dormant = StorageWatchPolicy.dormant(DormantApps.select(Array(state.apps.values), now: now, excluding: excluded)) {
            list.append(dormant)
        }
        if let stale = StorageWatchPolicy.staleScan(entries: history, now: now) { list.append(stale) }
        if let leftovers = state.leftovers { list += StorageWatchPolicy.leftovers(leftovers) }

        let ranked = StorageWatchPolicy.ranked(list, diskStatus: diskStatus())
        findings = ranked
        popupFindings = StorageWatchPolicy.popup(ranked)

        // Notify on a rise only; forget a condition once it clears so a return notifies again.
        let present = Set(ranked.map(\.id))
        state.notified = state.notified.filter { present.contains($0.key) }
        for finding in ranked where StorageWatchPolicy.notifiable(finding, previouslyNotified: state.notified[finding.id]) {
            if onRise(finding) { state.notified[finding.id] = finding.urgency.rawValue }
        }
    }

    // MARK: Test support

    /// Sets findings directly, for render fixtures that must not depend on this Mac.
    func seed(findings: [StorageFinding]) {
        self.findings = findings
        popupFindings = StorageWatchPolicy.popup(findings)
    }

    /// Seeds readings directly. Used by self-checks and render checks only.
    func seed(trend: FreeSpaceTrend? = nil, clean: CleanSummary? = nil, before: CleanSummary? = nil, apps: [String: AppUse]? = nil,
              history: [HistoryEntry]? = nil, leftovers: ProjectLeftovers.Reading? = nil, free: Int64, now: Date = Date()) {
        if let leftovers { state.leftovers = leftovers }
        if let trend { state.trend = trend }
        if let before { state.cleanBefore = before }
        if let apps { state.apps = apps }
        if let history { self.history = history }
        self.free = free
        lastChecked = now
        if let clean { cleaning.settle(clean) } else { evaluate(free: free, now: now) }
    }
}
