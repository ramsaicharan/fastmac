import AppKit
import Darwin
import Foundation

// MARK: - What rebuilds itself
//
// `Safety.canDelete` lists what must never go. That is good enough for the Trash, which can
// be undone. Deleting for good needs the opposite: a short list of what may go, and proof
// for each item. An item gets on this list in one of four ways:
//
//   • a compiled test whose source file is gone, so no test run can ever read it again;
//   • a picture in a build cache that redraws whole sets, with a newer one of that name beside it;
//   • a browser profile in the temporary folders with a name only a test tool gives, unused;
//   • a download or build cache a named tool fills again by itself, while nothing uses it.
//
// Everything is checked twice: when the list is made, and again in the instant before each
// item goes. The rest of the disk is for a person to judge (see `Categories`).

/// A cache that a tool fills again by itself.
struct CacheRule: Identifiable {
    let id: String
    let label: String
    /// Relative to the home folder.
    let paths: [String]
    /// What the person notices afterwards.
    let after: String
    /// The app that has to be closed first.
    var app: (bundleID: String, name: String)?
    /// Never chosen to begin with, however old: it does not come back for everybody.
    var onlyByHand = false

    static let all: [CacheRule] = [
        .init(id: "chrome", label: "Chrome cache", paths: ["/Library/Caches/Google/Chrome"],
              after: "Pages load a little slower the first time.", app: ("com.google.Chrome", "Google Chrome")),
        .init(id: "edge", label: "Edge cache", paths: ["/Library/Caches/Microsoft Edge"],
              after: "Pages load a little slower the first time.", app: ("com.microsoft.edgemac", "Microsoft Edge")),
        .init(id: "brave", label: "Brave cache", paths: ["/Library/Caches/BraveSoftware/Brave-Browser"],
              after: "Pages load a little slower the first time.", app: ("com.brave.Browser", "Brave")),
        .init(id: "firefox", label: "Firefox cache", paths: ["/Library/Caches/Firefox"],
              after: "Pages load a little slower the first time.", app: ("org.mozilla.firefox", "Firefox")),
        .init(id: "npm", label: "npm downloads", paths: ["/.npm/_cacache"], after: "The next install downloads packages again."),
        .init(id: "yarn", label: "Yarn downloads", paths: ["/Library/Caches/Yarn"], after: "The next install downloads packages again."),
        // Only the details it looks up. Beside them, `dlx` holds programs that may be running.
        .init(id: "pnpm", label: "pnpm package details",
              paths: ["v11/metadata", "v11/metadata-full", "metadata", "metadata-full", "metadata-v1.3", "metadata-full-v1.3", "metadata-ff-v1.3"].map { "/Library/Caches/pnpm/" + $0 },
              after: "The next install looks them up again."),
        .init(id: "bun", label: "Bun downloads", paths: ["/.bun/install/cache"], after: "The next install downloads packages again."),
        .init(id: "pip", label: "pip downloads", paths: ["/Library/Caches/pip", "/.cache/pip"], after: "The next install downloads packages again."),
        .init(id: "poetry", label: "Poetry downloads", paths: ["/Library/Caches/pypoetry/cache", "/Library/Caches/pypoetry/artifacts"],
              after: "The next install downloads packages again."),
        .init(id: "homebrew", label: "Homebrew downloads", paths: ["/Library/Caches/Homebrew"], after: "Reinstalling something downloads it again."),
        .init(id: "cocoapods", label: "CocoaPods downloads", paths: ["/Library/Caches/CocoaPods"], after: "The next install downloads pods again."),
        .init(id: "cargo", label: "Cargo downloads", paths: ["/.cargo/registry", "/.cargo/git"], after: "The next build downloads crates again."),
        .init(id: "go", label: "Go downloads and builds", paths: ["/go/pkg/mod", "/Library/Caches/go-build"], after: "The next build downloads modules and compiles again."),
        .init(id: "gradle", label: "Gradle downloads and builds", paths: ["/.gradle/caches", "/.gradle/wrapper/dists"], after: "The next build downloads and compiles again."),
        .init(id: "derived-data", label: "Xcode build data", paths: ["/Library/Developer/Xcode/DerivedData"],
              after: "The next build of each project takes longer.", app: ("com.apple.dt.Xcode", "Xcode")),
        .init(id: "device-support", label: "Xcode device support", paths: ["/Library/Developer/Xcode/iOS DeviceSupport"],
              after: "Xcode copies it again only from a device that still runs that version.", app: ("com.apple.dt.Xcode", "Xcode"), onlyByHand: true),
        .init(id: "simulator", label: "Simulator caches", paths: ["/Library/Developer/CoreSimulator/Caches"],
              after: "The next simulator start takes longer.", app: ("com.apple.iphonesimulator", "Simulator")),
        .init(id: "hyperframes", label: "HyperFrames render cache", paths: ["/.cache/hyperframes"], after: "The next render takes longer."),
    ]
}

/// One line of the Clean list.
struct CleanItem: Identifiable {
    enum Kind: String { case testCache, oldVersions, browserProfiles, otherProfiles, cache, trash }
    let id: String
    let kind: Kind
    let title: String
    /// Why it can go, and what the person notices afterwards.
    let detail: String
    let place: String
    let bytes: Int64
    let count: Int
    var estimated = false
    /// Chosen to begin with: nothing can use it again, or nothing changed in it for two weeks.
    var ticked: Bool
    /// Why it cannot go right now.
    var blocked: String?
    fileprivate(set) var work: Work

    /// No tool can use these again, so they may also be cleaned without asking, if the
    /// person turned that on.
    var isDead: Bool { [.testCache, .oldVersions, .browserProfiles].contains(kind) }

    enum Work {
        case files(FileBatch)
        case folders([Remover.Target])
        case profiles([String])
    }

    /// Single files inside one folder, each with what proves it may go.
    struct FileBatch {
        let folder: Remover.Target
        var files: [File]
        struct File {
            let name: String
            let inode: UInt64
            let logical: Int64
            let allocated: Int64
            let modified: time_t
            /// Test cache: the source that must still be missing. Old versions: the newer file.
            let proof: String
        }
    }

    init(id: String, kind: Kind, title: String, detail: String, place: String, bytes: Int64, count: Int,
         estimated: Bool = false, ticked: Bool, blocked: String? = nil, work: Work) {
        self.id = id; self.kind = kind; self.title = title; self.detail = detail; self.place = place
        self.bytes = bytes; self.count = count; self.estimated = estimated
        self.ticked = ticked; self.blocked = blocked; self.work = work
    }
}

enum Cleaner {
    static let minimumBytes: Int64 = 10 << 20
    static let unusedAfterDays = 14
    static let profilesID = "profiles", otherProfilesID = "other-profiles"
    /// A tool that wrote here a moment ago is probably still at it.
    static let settleTime: TimeInterval = 5 * 60

    // MARK: Making the list

    static func look(home: String = NSHomeDirectory(), roots: [String]? = nil, temporary: [String] = TempBrowserProfiles.directories,
                     minimumBytes: Int64 = Cleaner.minimumBytes, now: Date = Date(), includeTrash: Bool = true,
                     uses: [OpenFiles.Use]? = nil) -> [CleanItem] {
        var items: [CleanItem] = []
        var sources = TestSources.load(home: home), folders: Set<String> = [], caches: Set<String> = []
        for project in ProjectLeftovers.projects(home: home, roots: roots) {
            if let item = deadTests(project: project, sources: &sources, seen: &folders) { items.append(item) }
            items += oldVersions(project: project, now: now, seen: &caches)
        }
        sources.keep(only: folders)
        sources.save(home: home)
        let uses = uses ?? OpenFiles.snapshot()
        items += browserProfiles(temporary, uses: uses, now: now)
        for rule in CacheRule.all { if let item = cache(rule, home: home, uses: uses, now: now) { items.append(item) } }
        if includeTrash, let item = trash(home: home) { items.append(item) }
        return items.filter { $0.bytes >= minimumBytes }
            .sorted { ($0.isDead ? 0 : $0.kind == .cache ? 1 : 2, -$0.bytes) < ($1.isDead ? 0 : $1.kind == .cache ? 1 : 2, -$1.bytes) }
    }

    // MARK: 1. Tests compiled from files that are gone

    static let testCacheFolders = [".vitest-cache", ".experimental-vitest-cache"]
    private static let footerMarker = Data("\n//# vitestCache=".utf8)

    static func deadTests(project: String) -> CleanItem? {
        var sources = TestSources(), seen: Set<String> = []
        return deadTests(project: project, sources: &sources, seen: &seen)
    }

    static func deadTests(project: String, sources: inout TestSources, seen: inout Set<String>) -> CleanItem? {
        var batches: [CleanItem.FileBatch] = []
        for name in testCacheFolders {
            // Several copies of a project may link to one node_modules. It counts once.
            guard let folder = Remover.Target(project + "/node_modules/" + name), folder.isFolder, seen.insert(folder.real).inserted else { continue }
            let files = deadEntries(in: folder.real, sources: &sources)
            if !files.isEmpty { batches.append(.init(folder: folder, files: files)) }
        }
        guard let batch = batches.max(by: { $0.files.count < $1.files.count }) else { return nil }
        let project = (project as NSString).lastPathComponent
        return CleanItem(
            id: "tests:" + batch.folder.path, kind: .testCache, title: "Old test cache in \(project)",
            detail: "Made for files that no longer exist, mostly in removed project copies. No test can use it again.",
            place: batch.folder.path, bytes: batch.files.reduce(0) { $0 + $1.allocated }, count: batch.files.count,
            ticked: true, work: .files(batch))
    }

    private static func deadEntries(in folder: String, sources: inout TestSources) -> [CleanItem.FileBatch.File] {
        let fd = FolderReader.open(folder)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var entries: [FolderEntry] = []
        FolderReader.forEach(fd: fd, scratch: FolderReader.Scratch()) { entry in
            if entry.kind == .file, entry.links == 1, entry.name.utf8.count == 40, entry.name.utf8.allSatisfy(isHex) { entries.append(entry) }
            return true
        }
        let known = sources.known(folder)
        // Files FastMac has not opened before, then each source once, however many files it has.
        let read = inParallel(entries.filter { known[$0.name] == nil }) { mine in
            mine.map { ($0.name, testSource($0.name, in: fd) ?? "") }
        }
        var names: [String: String] = [:]
        names.reserveCapacity(entries.count)
        for (name, source) in read { names[name] = source }
        for item in entries { if let source = known[item.name] { names[item.name] = source } }
        sources.set(folder, names)
        let gone = Set(inParallel(Set(names.values).filter { usable($0) != nil }) { mine in
            var folders: [String: Bool] = [:]               // folder → is it gone
            return mine.filter { isGone($0, folders: &folders) }
        })
        return entries.compactMap { item in
            guard let source = names[item.name], gone.contains(source) else { return nil }
            return .init(name: item.name, inode: item.fileID, logical: item.logical, allocated: item.allocated, modified: item.modified, proof: source)
        }
    }

    /// Splits the work over a few threads, leaving two cores to whoever is working.
    private static func inParallel<T, R>(_ all: [T], _ work: @escaping ([T]) -> [R]) -> [R] {
        guard !all.isEmpty else { return [] }
        let workers = min(6, max(1, ProcessInfo.processInfo.activeProcessorCount - 2), all.count)
        var parts = [[R]](repeating: [], count: workers)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: workers) { worker in
            let part = work(stride(from: worker, to: all.count, by: workers).map { all[$0] })
            lock.lock(); parts[worker] = part; lock.unlock()
        }
        return parts.flatMap { $0 }
    }

    /// The source file a cached test was compiled from, as its footer says. nil when the
    /// footer is missing or unclear, which means the file stays.
    static func testSource(_ name: String, in folder: Int32) -> String? {
        let fd = openat(folder, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size > 0, st.st_size < 64 << 20 else { return nil }
        // The footer sits at the very end. Read the last few KB, and the whole file only if
        // the marker is not in there.
        for length in [min(Int(st.st_size), 8_192), Int(st.st_size)] {
            var bytes = Data(count: length)
            let got = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, length, st.st_size - off_t(length)) }
            guard got == length else { return nil }
            if let marker = bytes.range(of: footerMarker, options: .backwards) {
                let footer = bytes[marker.upperBound...]
                return source(fromStartOf: footer) ?? source(fromFooter: footer)
            }
        }
        return nil
    }

    /// The same answer from the first few hundred bytes, for the usual layout: an object
    /// that says "file": "1", then row 1. Anything else is left to the full reading below.
    static func source(fromStartOf footer: Data) -> String? {
        guard let start = Data(base64Encoded: footer.prefix(1_200)), let end = start.firstIndex(of: UInt8(ascii: "}")),
              start.starts(with: Data("[{\"file\":\"1\"".utf8)), start[(end + 1)...].starts(with: Data(",\"".utf8)) else { return nil }
        let row = start[(end + 3)...]
        guard let quote = row.firstIndex(of: UInt8(ascii: "\"")), !row[..<quote].contains(UInt8(ascii: "\\")),
              let path = String(data: row[..<quote], encoding: .utf8) else { return nil }
        return usable(path)
    }

    static func source(fromFooter footer: Data) -> String? {
        guard let json = Data(base64Encoded: footer, options: .ignoreUnknownCharacters),
              let rows = try? JSONSerialization.jsonObject(with: json) as? [Any],
              let first = rows.first as? [String: Any] else { return nil }
        // Values are written once and referred to by their row number.
        func text(_ value: Any?) -> String? {
            if let index = (value as? String).flatMap(Int.init) ?? (value as? Int) { return rows.indices.contains(index) ? rows[index] as? String : nil }
            return value as? String
        }
        return text(first["file"]).flatMap(usable)
    }

    /// Only a source in the home folder or a temporary folder. One on another disk looks gone
    /// whenever that disk is not connected.
    private static func usable(_ written: String) -> String? {
        let path = written.firstIndex(of: "?").map { String(written[..<$0]) } ?? written
        guard sourceFolders.contains(where: path.hasPrefix), !path.contains("/../"), !path.contains("\0") else { return nil }
        return path
    }
    private static let sourceFolders: [String] = {
        let folders = [NSHomeDirectory(), "/tmp", TempBrowserProfiles.directory].flatMap { [$0, OpenFiles.realPath($0) ?? $0] }
        return Set(folders.map { $0.hasSuffix("/") ? $0 : $0 + "/" }).sorted()
    }()

    /// Certainly not there: macOS says so, rather than failing to look.
    static func isGone(_ path: String, folders: inout [String: Bool]) -> Bool {
        let folder = (path as NSString).deletingLastPathComponent
        if let gone = folders[folder] { if gone { return true } } else {
            folders[folder] = isGone(folder)
            if folders[folder] == true { return true }
        }
        return isGone(path)
    }

    static func isGone(_ path: String) -> Bool {
        var st = stat()
        guard lstat(path, &st) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }

    private static func isHex(_ byte: UInt8) -> Bool { (48...57).contains(byte) || (97...102).contains(byte) }

    // MARK: 2. Pictures in a build cache with a newer one beside them

    /// Pictures only. Of two `chunk-….js` files neither replaces the other: bundlers give many
    /// different files the same first name. Sound, video and 3D take long to make again.
    private static let pictures: Set<String> = ["jpg", "jpeg", "png", "webp", "avif", "gif", "heic", "tif", "tiff"]
    /// A tool that draws whole sets again leaves many names with an old version. With fewer,
    /// two pictures may just share a name, and both be needed.
    static let namesInASet = 20
    /// Different sizes of one picture are made in one go, and none replaces another.
    private static let oneGo: time_t = 3_600

    /// `name-3f9a0c….jpg` → ("name", "jpg"). nil when the last part is not a content hash:
    /// at least 12 characters, with a letter among them, so dates and counters never match.
    static func versionKey(_ name: String) -> String? {
        guard let dash = name.lastIndex(of: "-"), dash > name.startIndex else { return nil }
        let rest = name[name.index(after: dash)...]
        let end = rest.firstIndex(of: ".") ?? rest.endIndex
        let hash = rest[..<end]
        guard end != rest.endIndex, pictures.contains(rest[rest.index(after: end)...].lowercased()),
              (12...64).contains(hash.utf8.count), hash.utf8.allSatisfy(isHex), hash.contains(where: \.isLetter) else { return nil }
        return name[..<dash] + "\u{0}" + rest[end...]
    }

    static func oldVersions(project: String, now: Date) -> [CleanItem] {
        var seen: Set<String> = []
        return oldVersions(project: project, now: now, seen: &seen)
    }

    static func oldVersions(project: String, now: Date, seen: inout Set<String>) -> [CleanItem] {
        let caches = project + "/node_modules/.cache"
        guard ProjectLeftovers.isRealDirectory(caches) else { return [] }
        let name = (project as NSString).lastPathComponent
        return ((try? FileManager.default.contentsOfDirectory(atPath: caches)) ?? []).sorted().compactMap { tool in
            guard let folder = Remover.Target(caches + "/" + tool), folder.isFolder, seen.insert(folder.real).inserted else { return nil }
            let files = replacedEntries(in: folder.path, now: now)
            guard !files.isEmpty else { return nil }
            return CleanItem(
                id: "versions:" + folder.path, kind: .oldVersions, title: "Replaced pictures in \(name)’s \(tool) cache",
                detail: "Each one has a newer picture of the same name next to it. If a build ever wants an old one, it draws it again.",
                place: folder.path, bytes: files.reduce(0) { $0 + $1.allocated }, count: files.count,
                ticked: true, work: .files(.init(folder: folder, files: files)))
        }
    }

    private static func replacedEntries(in folder: String, now: Date) -> [CleanItem.FileBatch.File] {
        let fd = FolderReader.open(folder)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        var groups: [String: [FolderEntry]] = [:]
        FolderReader.forEach(fd: fd, scratch: FolderReader.Scratch()) { entry in
            if entry.kind == .file, entry.links == 1, let key = versionKey(entry.name) { groups[key, default: []].append(entry) }
            return true
        }
        let yesterday = time_t(now.timeIntervalSince1970) - 86_400
        let sets = groups.values.compactMap { versions -> [CleanItem.FileBatch.File]? in
            guard let newest = versions.max(by: { ($0.modified, $0.name) < ($1.modified, $1.name) }) else { return nil }
            let old = versions.filter { $0.modified < min(newest.modified - oneGo, yesterday) && newest.logical * 4 >= $0.logical }
            return old.isEmpty ? nil : old.map {
                .init(name: $0.name, inode: $0.fileID, logical: $0.logical, allocated: $0.allocated, modified: $0.modified, proof: newest.name)
            }
        }
        return sets.count < namesInASet ? [] : sets.flatMap { $0 }
    }

    // MARK: 3. Browser profiles left by test runs

    /// Two lines at most: what test runs left, and what a person may have set up. Only the
    /// first is certain to be of no use, so only that one is ticked.
    static func browserProfiles(_ directories: [String], uses: [OpenFiles.Use], now: Date) -> [CleanItem] {
        let reading = TempBrowserProfiles.read(directories: directories, now: now)
        // Browsers started by test tools often leave no lock behind, but they do hold files.
        func free(_ paths: [String]) -> [String] { paths.filter { OpenFiles.inUse($0, in: uses) == nil } }
        func line(_ paths: [String], id: String, kind: CleanItem.Kind, _ words: (_ one: Bool) -> (title: String, detail: String)) -> CleanItem? {
            guard !paths.isEmpty else { return nil }
            let size = TempBrowserProfiles.size(of: paths), text = words(paths.count == 1)
            return CleanItem(id: id, kind: kind, title: "\(paths.count) browser profile\(paths.count == 1 ? "" : "s") \(text.title)", detail: text.detail,
                             place: (paths[0] as NSString).deletingLastPathComponent, bytes: size.bytes, count: paths.count,
                             estimated: size.estimated, ticked: kind == .browserProfiles, work: .profiles(paths))
        }
        return [
            line(free(reading.idle), id: profilesID, kind: .browserProfiles) { one in
                ("left by tests", "Throwaway profiles in your temporary folders. No browser has \(one ? "it" : "them") open.")
            },
            line(free(reading.others), id: otherProfilesID, kind: .otherProfiles) { one in
                ("that may be yours", "In your temporary folders. Nothing shows that a test left \(one ? "it" : "them"), so \(one ? "it" : "they") may hold sign-ins.")
            },
        ].compactMap { $0 }
    }

    /// The profiles alone, for the half-hourly reading. Open files are listed only when there
    /// is a profile to check against them.
    static func profilesNow(now: Date = Date()) -> [CleanItem] {
        let folders = TempBrowserProfiles.directories, reading = TempBrowserProfiles.read(directories: folders, now: now)
        guard !(reading.idle + reading.others).isEmpty else { return [] }
        return browserProfiles(folders, uses: OpenFiles.snapshot(), now: now).filter { $0.bytes >= minimumBytes }
    }

    // MARK: 4. Caches a tool fills again

    static func cache(_ rule: CacheRule, home: String, uses: [OpenFiles.Use], now: Date) -> CleanItem? {
        var targets: [Remover.Target] = [], newest: time_t = 0
        for path in rule.paths {
            guard var target = Remover.Target(home + path), target.isFolder, allowed(target, kind: .cache, home: home) else { continue }
            let found = Analysis.measure(target.path)
            guard found.reclaimable > 0 else { continue }
            target.bytes = found.reclaimable
            targets.append(target)
            newest = max(newest, found.newest)
        }
        guard !targets.isEmpty else { return nil }
        let changed = Date(timeIntervalSince1970: TimeInterval(newest)), idle = max(0, Int(now.timeIntervalSince(changed) / 86_400))
        // Reading leaves no trace, so this is all that can be said.
        let last = idle == 0 ? "Changed today." : idle == 1 ? "Last changed yesterday." : "Last changed \(idle) days ago."
        return CleanItem(
            id: "cache:" + rule.id, kind: .cache, title: rule.label, detail: "\(last) \(rule.after)",
            place: targets[0].path, bytes: targets.reduce(0) { $0 + $1.bytes }, count: targets.count,
            ticked: !rule.onlyByHand && idle >= unusedAfterDays, blocked: whyBusy(rule, targets: targets.map(\.path), changed: changed, uses: uses, now: now), work: .folders(targets))
    }

    static func whyBusy(_ rule: CacheRule, targets: [String], changed: Date, uses: [OpenFiles.Use], now: Date) -> String? {
        if let app = rule.app, !NSRunningApplication.runningApplications(withBundleIdentifier: app.bundleID).isEmpty { return "Quit \(app.name) first" }
        for path in targets { if let why = OpenFiles.inUse(path, in: uses) { return why } }
        return now.timeIntervalSince(changed) < settleTime ? "It changed a moment ago" : nil
    }

    // MARK: 5. The Trash

    /// Only when macOS lets FastMac look inside, which needs Full Disk Access.
    static func trash(home: String) -> CleanItem? {
        let folder = home + "/.Trash"
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { return nil }
        let targets = names.filter { $0 != ".DS_Store" }.compactMap { name in
            Remover.Target(folder + "/" + name).map { target in var t = target; t.bytes = Analysis.sizeOf(target.path); return t }
        }
        guard !targets.isEmpty else { return nil }
        return CleanItem(
            id: "trash", kind: .trash, title: "Trash", detail: "\(targets.count) item\(targets.count == 1 ? "" : "s") you threw away. Until the Trash is emptied they still take up space.",
            place: folder, bytes: targets.reduce(0) { $0 + $1.bytes }, count: targets.count, ticked: false, work: .folders(targets))
    }

    // MARK: Cleaning

    struct Report {
        var bytes: Int64 = 0
        var count = 0
        var skipped = 0
        /// Items that could not go at all, with the reason.
        var refused: [String] = []
        var cleaned: Set<String> = []

        var sentence: String {
            if count == 0 { return refused.first.map { "Nothing was deleted. \($0)" } ?? "Nothing was deleted. Those files were already gone." }
            return "Deleted \(fmt(bytes))." + (refused.isEmpty ? "" : " \(refused.joined(separator: " "))")
        }
    }

    /// Deletes what the list holds, checking every item again first. `progress` receives
    /// bytes as they go and may be called many times a second.
    static func clean(_ items: [CleanItem], home: String = NSHomeDirectory(), temporary: [String] = TempBrowserProfiles.directories,
                      holding: String = Remover.holding, now: @escaping () -> Date = { Date() }, uses: [OpenFiles.Use]? = nil,
                      log: Bool = true, pause: Bool = true, progress: @escaping (Int64) -> Void = { _ in }) -> Report {
        var report = Report(), uses = OpenFiles.Current(uses)
        for item in items {
            switch item.work {
            case .files(let batch):
                let (bytes, count, skipped) = unlink(batch, kind: item.kind, pause: pause, progress: progress)
                report.bytes += bytes; report.count += count; report.skipped += skipped
                if count > 0 { report.cleaned.insert(item.id) }
                if count == 0 { report.refused.append("\(item.title): it changed since it was listed.") }
                if log, count > 0 { Audit.log("deleted \(count) files", bytes: bytes, path: batch.folder.path) }
            case .profiles(let paths):
                let result = TempBrowserProfiles.clear(paths, handMade: item.kind == .otherProfiles, directories: temporary, now: now(), holding: holding,
                                                       uses: { uses.now() }, log: log, progress: progress)
                report.bytes += result.bytes; report.count += result.moved; report.skipped += result.skipped
                if result.moved > 0 { report.cleaned.insert(item.id) }
                if result.skipped > 0 {
                    let what = result.moved == 0 ? item.title + ":" : "\(result.skipped) browser profile\(result.skipped == 1 ? "" : "s") stayed:"
                    report.refused.append("\(what) in use again, or already gone.")
                }
            case .folders(let targets):
                for target in targets where allowed(target, kind: item.kind, home: home) {
                    // Asked again for each folder: emptying the one before may have taken minutes.
                    if item.kind == .cache {
                        guard let rule = CacheRule.all.first(where: { "cache:" + $0.id == item.id }) else { continue }
                        if let why = whyBusy(rule, targets: [target.path], changed: Analysis.newestChange(target.path), uses: uses.now(), now: now()) {
                            report.refused.append("\(item.title): \(why)."); report.skipped += 1; continue
                        }
                    }
                    do {
                        let held = try Remover.take(target, holding: holding)
                        report.count += 1; report.cleaned.insert(item.id)
                        var freed: Int64 = 0
                        let left = Remover.empty(held) { freed += $0; progress($0) }
                        let bytes = left == 0 ? target.bytes : min(freed, target.bytes)
                        report.bytes += bytes
                        if log { Audit.log("deleted", bytes: bytes, path: target.path) }
                        if left > 0 { report.refused.append("\(item.title): \(left) item\(left == 1 ? "" : "s") in there would not go and stayed in ~/.fastmac/deleting.") }
                    } catch {
                        report.refused.append("\(item.title): \(error)."); report.skipped += 1
                    }
                }
            }
        }
        rmdir(holding)                                      // only succeeds once it is empty
        return report
    }

    /// The last word on a whole folder: exactly one of the rule's own paths, or something
    /// directly inside the Trash.
    private static func allowed(_ target: Remover.Target, kind: CleanItem.Kind, home: String) -> Bool {
        let home = OpenFiles.realPath(home) ?? home
        switch kind {
        case .cache: return CacheRule.all.contains { $0.paths.contains { home + $0 == target.real } }
        case .trash: return (target.real as NSString).deletingLastPathComponent == home + "/.Trash"
        default: return false
        }
    }

    private static func unlink(_ batch: CleanItem.FileBatch, kind: CleanItem.Kind, pause: Bool,
                               progress: (Int64) -> Void) -> (bytes: Int64, count: Int, skipped: Int) {
        guard batch.folder.unchanged else { return (0, 0, batch.files.count) }
        let fd = FolderReader.open(batch.folder.real)
        guard fd >= 0 else { return (0, 0, batch.files.count) }
        defer { close(fd) }
        var bytes: Int64 = 0, count = 0, skipped = 0, pending: Int64 = 0
        for file in batch.files {
            var st = stat()
            guard fstatat(fd, file.name, &st, AT_SYMLINK_NOFOLLOW) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                  st.st_ino == file.inode, st.st_size == file.logical, st.st_mtimespec.tv_sec == file.modified,
                  stillProven(file, kind: kind, folder: fd), unlinkat(fd, file.name, 0) == 0 else { skipped += 1; continue }
            bytes += file.allocated; count += 1; pending += file.allocated
            if count % 250 == 0 {
                progress(pending); pending = 0
                if pause { usleep(2_000) }                  // leave the disk to whoever is working
            }
        }
        progress(pending)
        return (bytes, count, skipped)
    }

    private static func stillProven(_ file: CleanItem.FileBatch.File, kind: CleanItem.Kind, folder: Int32) -> Bool {
        switch kind {
        // Read from the file itself, not from what a look remembered.
        case .testCache: return testSource(file.name, in: folder) == file.proof && isGone(file.proof)
        case .oldVersions:
            var st = stat()
            return fstatat(folder, file.proof, &st, AT_SYMLINK_NOFOLLOW) == 0 && st.st_mode & S_IFMT == S_IFREG
                && st.st_mtimespec.tv_sec - oneGo > file.modified && Int64(st.st_size) * 4 >= file.logical
        default: return false
        }
    }
}
