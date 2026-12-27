import AppKit
import CryptoKit
import Foundation

// MARK: - Safety
//
// The single gate every deletion passes through. Deliberately paranoid: the UI is not
// trusted to have filtered anything, and neither is a future caller.

enum Safety {
    static let home = NSHomeDirectory()

    /// Folders that are never removed as a whole. What is inside them can be.
    private static let protected = [
        "/Documents", "/Downloads", "/Desktop", "/Library", "/Pictures", "/Movies", "/Music", "/Applications", "/.Trash",
        "/.fastmac", "/Public", "/Sites", "/Developer", "/.config", "/.claude", "/.codex",
        // macOS locks these against deletion too, so offering them could only fail.
        "/Library/Caches", "/Library/Logs", "/Library/Preferences", "/Library/Application Support",
        "/Library/Containers", "/Library/Group Containers", "/Library/Developer",
    ]

    /// Keys, sign-ins and personal records that nothing can rebuild. Refused as a whole,
    /// refused for anything inside, and refused for any folder that contains one of them.
    private static let privateAreas: [(path: String, what: String)] = [
        ("/.ssh", "SSH keys"), ("/.gnupg", "encryption keys"), ("/.password-store", "saved passwords"),
        ("/.aws", "cloud sign-ins"), ("/.azure", "cloud sign-ins"), ("/.config/gcloud", "cloud sign-ins"),
        ("/.kube", "cluster sign-ins"), ("/.config/gh", "a GitHub sign-in"), ("/.docker/config.json", "a Docker sign-in"),
        ("/.netrc", "saved sign-ins"), ("/.git-credentials", "saved sign-ins"), ("/.npmrc", "saved sign-ins"),
        ("/Library/Keychains", "saved passwords"), ("/Library/Cookies", "website sign-ins"),
        ("/Library/Accounts", "account sign-ins"), ("/Library/Mail", "your mail"),
        ("/Library/Messages", "your messages"), ("/Library/Calendars", "your calendars"),
        ("/Library/Safari", "Safari bookmarks and history"),
        ("/Library/Application Support/AddressBook", "your contacts"),
        ("/Library/Group Containers/group.com.apple.notes", "your notes"),
        ("/Library/Mobile Documents", "iCloud Drive files, which would also go from your other devices"),
        ("/Library/CloudStorage", "synced cloud files, which would also go from your other devices"),
    ]

    static let systemPrefixes = [
        "/System", "/usr", "/bin", "/sbin", "/private/var/db",
        "/Library/Apple", "/cores", "/dev", "/Volumes/Preboot",
    ]

    /// Folders macOS shows as one file. Their insides belong to whatever made them.
    static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "plugin", "appex", "xpc", "kext", "xcframework", "dsym",
        "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary", "fcpbundle",
        "logicx", "band", "sparsebundle", "backupdb", "xcarchive", "xcodeproj", "xcworkspace", "playground",
        "key", "pages", "numbers", "rtfd", "scriv", "aplibrary", "cocatalog", "lrlibrary",
    ]

    /// Folders in which a version control system keeps a project's history.
    static let histories: Set<String> = [".git", ".hg", ".svn", ".jj", ".bzr"]

    /// Folders a tool fills and keeps consistent. Removing single files breaks the rest.
    static let managedFolderNames: Set<String> = [
        ".git", ".hg", ".svn", "node_modules", ".venv", "venv", "site-packages", "Pods", "DerivedData",
        "target", ".next", ".gradle", ".cargo", ".rustup", ".npm", ".pnpm-store", ".yarn",
    ]

    static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
    }

    private static func isInside(_ path: String, _ root: String) -> Bool {
        path == root || path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// The two lists above as they are on this disk. The home folder or any place in it may be
    /// a link: ~/.ssh into a folder of dotfiles, Documents on another disk. Both the link and
    /// where it leads are guarded.
    private struct Places {
        let home: String
        let protected: Set<String>
        let areas: [(path: String, what: String)]

        private static let lock = NSLock()
        private static var known: [String: (at: Date, places: Places)] = [:]

        /// Remembered for a few seconds, since a list of picks asks once per item.
        static func of(_ home: String) -> Places {
            lock.lock(); defer { lock.unlock() }
            if let entry = known[home], abs(entry.at.timeIntervalSinceNow) < 5 { return entry.places }
            let real = canonical(home)
            func both(_ relative: String) -> [String] { Array(Set([real + relative, canonical(real + relative)])) }
            let places = Places(home: real, protected: Set(Safety.protected.flatMap(both) + [real]),
                                areas: privateAreas.flatMap { area in both(area.path).map { ($0, area.what) } })
            known = known.filter { abs($0.value.at.timeIntervalSinceNow) < 5 }
            known[home] = (Date(), places)
            return places
        }
    }

    /// The gate for everything a person picks: a list of refusals. What passes may go to the
    /// Trash. Whether it may also be deleted right away is a second question, which
    /// `Remover.whyOnlyTrash` answers. What FastMac picks by itself goes through `Cleaner`,
    /// which works the other way round: it accepts only what one of its rules recognises.
    static func canDelete(_ path: String, home: String = Safety.home) -> (ok: Bool, why: String) {
        if path.split(separator: "/").contains("..") {
            return (false, "parent-directory traversal is not allowed")
        }
        let rp = canonical(path), places = Places.of(home), home = places.home
        guard !rp.isEmpty, rp != "/" else { return (false, "filesystem root") }
        if places.protected.contains(rp) { return (false, "only what is inside it can be deleted") }
        if let owner = ConversationStorage.owner(of: rp, home: home, includingAncestors: true) {
            return (false, "\(owner) conversation history is protected from generic cleanup. Review and delete individual chats in \(owner) after backing up what you need.")
        }
        if rp.hasPrefix(home + "/.fastmac/") { return (false, "FastMac state is protected") }
        if rp.hasPrefix(home + "/.Trash/") { return (false, "already in the Trash") }
        for area in places.areas {
            if isInside(rp, area.path) { return (false, "holds \(area.what)") }
            if isInside(area.path, rp), FileManager.default.fileExists(atPath: area.path) { return (false, "contains \(area.what)") }
        }
        if isMountedVolumeRoot(rp) {
            return (false, "a whole disk")
        }
        let parts = rp.components(separatedBy: "/").filter { !$0.isEmpty }
        if parts.count < 2 {
            return (false, "too close to the root")
        }
        for p in systemPrefixes where rp == p || rp.hasPrefix(p + "/") {
            return (false, "system path")
        }
        let inHome = isInside(rp, home)
        let inApps = rp.hasPrefix("/Applications/")
        let inVols = rp.hasPrefix("/Volumes/")
        guard inHome || inApps || inVols else {
            return (false, "outside home, /Applications and /Volumes")
        }
        if parts.dropLast().contains(where: { packageExtensions.contains(($0 as NSString).pathExtension.lowercased()) }) {
            return (false, "part of an app or library that macOS treats as one item")
        }
        let ext = ((parts.last ?? "") as NSString).pathExtension.lowercased()
        if ["photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary"].contains(ext) {
            return (false, "a photo, music or video library")
        }
        if parts.contains(where: histories.contains) { return (false, "a project's history") }
        var above = (rp as NSString).deletingLastPathComponent
        while above.count > 1, above != home {
            if isBareRepository(above) { return (false, "part of a git repository") }
            above = (above as NSString).deletingLastPathComponent
        }
        if let why = projectRefusal(rp) { return (false, why) }
        return (true, "")
    }

    private static func isFolder(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR }

    /// A git repository without a working copy: nothing but history.
    static func isBareRepository(_ path: String) -> Bool {
        access(path + "/HEAD", F_OK) == 0 && isFolder(path + "/objects") && isFolder(path + "/refs")
    }

    /// A project's main folder holds its history, often the only copy of unpushed work.
    /// A linked working copy has a `.git` file instead and stays allowed.
    static func projectRefusal(_ path: String) -> String? {
        func isProject(_ folder: String) -> Bool { histories.contains { isFolder(folder + "/" + $0) } || isBareRepository(folder) }
        guard isFolder(path) else { return nil }
        if isProject(path) { return "a project, with its history" }
        // One level down, bounded, so picking the folder that holds every project is caught too.
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        var seen = 0
        while let entry = readdir(dir), seen < 400 {
            seen += 1
            guard entry.pointee.d_type == UInt8(DT_DIR) else { continue }
            var raw = entry.pointee.d_name
            let name = withUnsafePointer(to: &raw) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." || managedFolderNames.contains(name) { continue }
            if isProject(path + "/" + name) { return "contains the project \(name), with its history" }
        }
        return nil
    }

    /// True for files that belong to an app, a document made of several files, a dependency
    /// folder, a hidden folder or ~/Library. Bulk choices such as "every extra copy" must
    /// never reach into these: identical files there are normal, and each one is needed.
    static func isManaged(_ path: String, home: String = Safety.home) -> Bool {
        let rp = URL(fileURLWithPath: path).standardizedFileURL.path
        if isInside(rp, home + "/Library") || isInside(rp, Places.of(home).home + "/Library") { return true }
        let parts = rp.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            if part.hasPrefix(".") || managedFolderNames.contains(part) { return true }
            // A lone file may be called "notes.bundle"; only a folder on the way counts.
            if index < parts.count - 1, looksLikeOneItem(part) { return true }
        }
        return false
    }

    /// A folder with an ending is usually one document to whoever made it: Talk.key,
    /// Novel.scriv. New kinds appear all the time, so any ending counts, not only known ones.
    private static func looksLikeOneItem(_ folder: String) -> Bool {
        guard let dot = folder.lastIndex(of: "."), dot != folder.startIndex else { return false }
        let ending = folder[folder.index(after: dot)...].lowercased()
        guard (2...16).contains(ending.count), !["old", "bak", "backup", "orig"].contains(ending) else { return false }
        return ending.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } && ending.contains(where: \.isLetter)
    }

    private static func isMountedVolumeRoot(_ path: String) -> Bool {
        FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil,
                                               options: [])?.contains {
            canonical($0.path) == path
        } ?? false
    }
}

// MARK: - Audit trail

enum Audit {
    /// Checks write to a log of their own, so the real one holds only what a person did.
    static let url: URL = {
        if let flag = CommandLine.arguments.dropFirst().first, flag.hasPrefix("--"), flag.contains("check") || ["--selftest", "--e2e"].contains(flag) {
            return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("fastmac-checks.log")
        }
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".fastmac")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("cleanup.log")
    }()

    static func log(_ action: String, bytes: Int64, path: String) {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let line = "\(f.string(from: Date()))  \(action)  \(bytes)  \(path)\n"
        guard let data = line.data(using: .utf8) else { return }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let size = attrs[.size] as? NSNumber, size.int64Value > 256 * 1024,
           let old = try? Data(contentsOf: url) {
            try? old.suffix(128 * 1024).write(to: url, options: .atomic)
        }
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
    }
}

// MARK: - Analysis types

/// One file that is stored more than once.
struct DupeGroup: Identifiable, Hashable {
    let size: Int64
    /// Every copy, the best place first.
    let paths: [String]
    /// The ones that stay: at least one, always.
    private(set) var stays: Set<String>
    /// What deleting each copy frees. Next to nothing for a copy made in Finder, which
    /// shares its space with the original until one of the two changes.
    let frees: [String: Int64]

    init(size: Int64, paths: [String], stays: Set<String> = [], frees: [String: Int64]? = nil) {
        self.size = size
        self.paths = paths
        let known = stays.intersection(paths)
        self.stays = known.isEmpty ? Set(paths.prefix(1)) : known
        self.frees = frees ?? Dictionary(paths.map { ($0, size) }, uniquingKeysWith: max)
    }

    var id: String { (paths.first ?? "") + "\(size)" }
    var extras: [String] { paths.filter { !stays.contains($0) } }
    var wasted: Int64 { extras.reduce(0) { $0 + (frees[$1] ?? 0) } }

    /// Whether this one may be changed from staying to going. The last one may not.
    func canGo(_ path: String) -> Bool { stays.count > 1 || !stays.contains(path) }

    mutating func set(_ path: String, stays keep: Bool) {
        if keep, paths.contains(path) { stays.insert(path) } else if !keep, canGo(path) { stays.remove(path) }
    }

    /// The same group after some copies are gone. nil when nothing extra is left.
    func without(_ isGone: (String) -> Bool) -> DupeGroup? {
        let left = DupeGroup(size: size, paths: paths.filter { !isGone($0) }, stays: stays, frees: frees)
        return left.extras.isEmpty ? nil : left
    }
}

/// Decides which copy of a file stays. A copy is not extra because of the alphabet.
///
/// The best place wins: a folder it was filed in, then one loose in Documents or Pictures,
/// a project, a name that says "copy" or "backup", the Desktop, and Downloads last. Every
/// copy inside a project stays too, since the project may not work without it.
struct CopyPlaces {
    private let home: String
    private var projects: [String: Bool] = [:]

    init(home: String = Safety.home) { self.home = Safety.canonical(home) }

    /// The copies in order, best first, and the ones that stay unless a person says otherwise.
    mutating func sort(_ copies: [String]) -> (paths: [String], stays: Set<String>) {
        var ranks: [String: (Int, Int, Int)] = [:], inProject: Set<String> = []
        for path in copies {
            if isInProject((path as NSString).deletingLastPathComponent) { inProject.insert(path) }
            ranks[path] = (rank(path, isInProject: inProject.contains(path)), (path as NSString).lastPathComponent.count, path.split(separator: "/").count)
        }
        let sorted = copies.sorted { one, other in
            let a = ranks[one] ?? (9, 0, 0), b = ranks[other] ?? (9, 0, 0)
            return a == b ? one < other : a < b
        }
        return (sorted, inProject.union(sorted.prefix(1)))
    }

    private func rank(_ path: String, isInProject: Bool) -> Int {
        let inside = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : path
        var folders = inside.split(separator: "/").map(String.init)
        let name = folders.popLast() ?? ""
        if folders.first == "Downloads" { return 5 }
        if folders.first == "Desktop" { return 4 }
        if Self.saysCopy(name) || folders.contains(where: Self.saysBackup) { return 3 }
        if isInProject { return 2 }
        return folders.count < 2 ? 1 : 0
    }

    /// "Report copy 2.pdf" from Finder, "Report (1).pdf" from a browser, "Copy of Report" from Drive.
    static func saysCopy(_ name: String) -> Bool {
        (name as NSString).deletingPathExtension.range(of: #"^copy of |( |-)copy( ?\(?\d{1,3}\)?)?$| ?\(\d{1,3}\)$"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func saysBackup(_ folder: String) -> Bool {
        folder.lowercased().split(whereSeparator: { !$0.isLetter }).contains { ["backup", "backups", "old", "copy", "copies", "duplicate", "duplicates", "bak"].contains($0) }
    }

    private static let manifests = ["package.json", "Package.swift", "Cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "Gemfile", "pom.xml",
                                    "build.gradle", "build.gradle.kts", "pubspec.yaml", "composer.json", "CMakeLists.txt", "Makefile"]

    /// Whether a folder belongs to a project: under version control, or with the file that
    /// says how to build it. One of those lying in Documents itself makes nothing a project.
    private mutating func isInProject(_ folder: String) -> Bool {
        if let known = projects[folder] { return known }
        guard folder.count > 1, folder != home, folder != "/Volumes" else { return false }
        let parent = (folder as NSString).deletingLastPathComponent, isTop = parent == home
        let here = Safety.histories.contains { access(folder + "/" + $0, F_OK) == 0 } || (!isTop && Self.manifests.contains { access(folder + "/" + $0, F_OK) == 0 })
        let result = here || isInProject(parent)
        projects[folder] = result
        return result
    }
}

struct AppFootprint: Identifiable, Hashable {
    let name: String
    let path: String
    let bundleID: String?
    let bundleSize: Int64
    let leftovers: [String]
    let leftoverSize: Int64
    let lastUsed: Date?
    var id: String { path }
    var total: Int64 { bundleSize + leftoverSize }
    var daysSinceUse: Int? {
        guard let d = lastUsed else { return nil }
        return max(0, Int(Date().timeIntervalSince(d) / 86400))
    }
}

struct OrphanData: Identifiable, Hashable {
    let path: String
    let size: Int64
    var idleDays = 0
    var id: String { path }
    var name: String { (path as NSString).lastPathComponent }
}

// MARK: - Analysis

enum Analysis {
    static let home = NSHomeDirectory()

    struct Measured {
        /// Bytes on disk, and the length Finder shows.
        var allocated: Int64 = 0, logical: Int64 = 0
        /// The part of `allocated` a delete gives back. Leaves out blocks shared with another
        /// file (see `CloneSize`) and files that keep a second name somewhere else.
        var reclaimable: Int64 = 0
        /// The latest change to anything in there, however deep.
        var newest: time_t = 0

        func idleDays(now: Date = Date()) -> Int { max(0, Int(now.timeIntervalSince1970 - TimeInterval(newest)) / 86_400) }
    }

    /// The latest change to anything in there, however deep.
    static func newestChange(_ path: String) -> Date { Date(timeIntervalSince1970: TimeInterval(measure(path).newest)) }

    static func measure(_ path: String, excluding excluded: [String] = []) -> Measured {
        let start = URL(fileURLWithPath: path).standardizedFileURL.path
        let excluded = excluded.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        func isInside(_ candidate: String, _ root: String) -> Bool {
            candidate == root || candidate.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
        var out = Measured(), st = stat()
        if excluded.contains(where: { isInside(start, $0) }) { return out }
        guard lstat(start, &st) == 0 else { return out }
        out.newest = st.st_mtimespec.tv_sec
        if st.st_mode & S_IFMT != S_IFDIR {
            out.allocated = Int64(st.st_blocks) * 512
            out.logical = Int64(st.st_size)
            out.reclaimable = st.st_mode & S_IFMT != S_IFREG ? out.allocated : st.st_nlink > 1 ? 0 : CloneSize.reclaimable(allocated: out.allocated, name: start)
            return out
        }

        var names: [UInt64: UInt32] = [:]                   // for a file with several: how many are in here
        let scratch = FolderReader.Scratch()
        var stack = [start]
        while let current = stack.popLast() {
            if Task.isCancelled { break }
            if excluded.contains(where: { isInside(current, $0) }) { continue }
            let fd = FolderReader.open(current)
            guard fd >= 0 else { continue }
            FolderReader.forEach(fd: fd, scratch: scratch) { child in
                if child.kind == .link { return true }
                if !excluded.isEmpty, excluded.contains(where: { isInside(current + "/" + child.name, $0) }) { return true }
                out.newest = max(out.newest, child.modified)
                if child.kind == .folder { stack.append(current == "/" ? "/" + child.name : current + "/" + child.name); return true }
                if child.kind == .file, child.links > 1 {
                    let seen = (names[child.fileID] ?? 0) + 1
                    names[child.fileID] = seen
                    if seen == 1 { out.allocated += child.allocated; out.logical += child.logical }
                    if seen < child.links { return true }   // its space comes back only when every name is gone
                } else {
                    out.allocated += child.allocated
                    out.logical += child.logical
                }
                out.reclaimable += child.kind == .file
                    ? CloneSize.reclaimable(allocated: child.allocated, dirfd: fd, name: child.name) : child.allocated
                return true
            }
            close(fd)
        }
        return out
    }

    /// What deleting `path` would free: allocated bytes minus blocks shared with another
    /// file through an APFS clone. Chrome's `code_sign_clone` copies measure about zero
    /// here, though `du` counts every copy in full.
    static func sizeOf(_ path: String, excluding excluded: [String] = []) -> Int64 {
        measure(path, excluding: excluded).reclaimable
    }

    /// Size on disk including shared blocks, for places that describe the item itself
    /// rather than what removing it frees (an installed app's bundle).
    static func allocatedSizeOf(_ path: String, excluding excluded: [String] = []) -> Int64 {
        measure(path, excluding: excluded).allocated
    }

    // MARK: duplicates
    //
    // Same size, then same 64 KB head, then same full digest. Name is never enough.

    static func duplicates(bySize: [Int64: [String]], home: String = Safety.home) -> [DupeGroup] {
        let candidates = bySize.filter { $0.value.count > 1 }
        guard !candidates.isEmpty else { return [] }

        let lock = NSLock()
        var found: [(size: Int64, copies: [String], frees: [String: Int64])] = []
        let entries = Array(candidates)

        DispatchQueue.concurrentPerform(iterations: entries.count) { i in
            let (size, rawPaths) = entries[i]
            var paths: [String] = []
            var seenInodes = Set<String>()
            for path in rawPaths where !Safety.isManaged(path, home: home) {
                var st = stat()
                // A file that is only in iCloud would be downloaded just to compare it.
                guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG, Int64(st.st_size) == size,
                      st.st_nlink == 1, st.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                let key = "\(st.st_dev):\(st.st_ino)"
                if seenInodes.insert(key).inserted { paths.append(path) }
            }
            guard paths.count > 1 else { return }
            var same: [String: [String]] = [:]
            for p in paths { if let h = digest(p, limit: 65_536) { same[h, default: []].append(p) } }
            if size > 65_536 {
                let heads = same.values.filter { $0.count > 1 }
                same = [:]
                for p in heads.flatMap({ $0 }) { if let h = digest(p, limit: nil) { same[h, default: []].append(p) } }
            }
            let local = same.values.filter { $0.count > 1 }.map { copies in
                (size: size, copies: copies, frees: Dictionary(copies.map { ($0, privateBytes($0)) }, uniquingKeysWith: max))
            }
            if !local.isEmpty { lock.lock(); found.append(contentsOf: local); lock.unlock() }
        }
        var places = CopyPlaces(home: home)
        return found.map { group in
            let order = places.sort(group.copies)
            return DupeGroup(size: group.size, paths: order.paths, stays: order.stays, frees: group.frees)
        }
        .filter { $0.wasted > 0 }.sorted { $0.wasted > $1.wasted }
    }

    /// nil unless every byte could be read: half a file proves nothing.
    private static func digest(_ path: String, limit: Int?) -> String? {
        guard let fh = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? fh.close() }
        var hasher = SHA256(), left = limit ?? .max
        do {
            while left > 0, let data = try fh.read(upToCount: min(1 << 20, left)), !data.isEmpty {
                hasher.update(data: data)
                left -= data.count
            }
        } catch { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func privateBytes(_ path: String) -> Int64 {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        let allocated = Int64(st.st_blocks) * 512
        return min(allocated, CloneSize.privateBytes(path: path) ?? allocated)
    }

    // MARK: applications

    private static let leftoverDirs = [
        "Library/Application Support", "Library/Caches", "Library/Preferences",
        "Library/Logs", "Library/Containers", "Library/Group Containers",
        "Library/HTTPStorages", "Library/Saved Application State",
        "Library/WebKit", "Library/Application Scripts",
    ]

    /// The apps in the two Applications folders and one folder deeper, where suites such as
    /// Adobe's put theirs.
    private static func appBundles(in folders: [String] = applicationFolders) -> [String] {
        func inside(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted().map { folder + "/" + $0 } }
        return folders.flatMap(inside).flatMap { path -> [String] in
            path.hasSuffix(".app") ? [path] : ProjectLeftovers.isRealDirectory(path) ? inside(path).filter { $0.hasSuffix(".app") } : []
        }
    }

    static let applicationFolders = ["/Applications", home + "/Applications"]

    /// Safari in Applications is only a link into macOS. There is no app to remove there, so only
    /// its data would go.
    static func removableApps(in folders: [String] = applicationFolders) -> [String] {
        appBundles(in: folders).filter { path in
            var st = stat()
            return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR && st.st_flags & UInt32(SF_RESTRICTED) == 0
        }
    }

    static func appFootprints() -> [AppFootprint] {
        let fm = FileManager.default
        return removableApps().map { path in
            let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            let id = Bundle(path: path)?.bundleIdentifier.flatMap(validBundleID)
            var leftovers: Set<String> = []
            if let id {
                for folder in leftoverDirs {
                    for (component, strict) in [(id, true), (name, false), ("\(id).plist", true)] {
                        if let candidate = safeChild(base: home + "/" + folder, component: component, strictBundleID: strict),
                           fm.fileExists(atPath: candidate) { leftovers.insert(candidate) }
                    }
                }
            }
            return AppFootprint(
                name: name, path: path, bundleID: id, bundleSize: allocatedSizeOf(path),
                leftovers: leftovers.sorted(), leftoverSize: leftovers.reduce(Int64(0)) { $0 + sizeOf($1) },
                lastUsed: lastUsed(path))
        }
        .sorted { $0.total > $1.total }
    }

    private static func validBundleID(_ id: String) -> String? {
        guard !id.isEmpty, id.count <= 255,
              id.range(of: "^[A-Za-z0-9][A-Za-z0-9.-]*$", options: .regularExpression) != nil
        else { return nil }
        return id
    }

    private static func safeChild(base: String, component: String,
                                  strictBundleID: Bool) -> String? {
        guard !component.isEmpty, component != ".", component != "..",
              !component.contains("/"), !component.contains("\\"),
              !component.unicodeScalars.contains(where: { $0.value < 32 }) else { return nil }
        if strictBundleID && validBundleID(component) == nil { return nil }
        let candidate = base + "/" + component
        let canonical = Safety.canonical(candidate)
        let parent = Safety.canonical(base)
        guard canonical != parent, canonical.hasPrefix(parent + "/") else { return nil }
        return candidate
    }

    private static func lastUsed(_ path: String) -> Date? {
        let item = MDItemCreate(nil, path as CFString)
        guard let item else { return nil }
        let v = MDItemCopyAttribute(item, "kMDItemLastUsedDate" as CFString)
        return v as? Date
    }

    /// Folders macOS keeps in Application Support under a plain name. None of them belongs
    /// to an app that could have been removed; MobileSync holds iPhone backups.
    static let appleDataNames: Set<String> = [
        "addressbook", "animoji", "app store", "automator", "backgroundtaskmanagement", "callhistorydb", "callhistorytransactions",
        "clouddocs", "controlcenter", "coreparsec", "crashreporter", "default.store", "differentialprivacy", "discrecording",
        "diskimages", "dock", "facetime", "familycircle", "fileprovider", "gamekit", "homeenergyd", "icdd", "icloud",
        "identityservicesd", "ilifemediabrowser", "imovie", "garageband", "instruments", "knowledge", "locationaccessstored",
        "mobilesync", "music", "networkserviceproxy", "news", "notificationcenter", "photos", "podcasts",
        "privacypreservingmeasurement", "quick look", "quicktime", "sesstorage", "siri", "stickers", "stocks", "syncservices",
        "tipkit", "trustedpeershelper", "videosubscriptionsd", "voicememos", "weather", "webkit", "xcode",
    ]

    /// An app somewhere on this Mac, by the two names its data may go under.
    struct InstalledApp { let name: String; var bundleID: String? }

    /// Every app in the Applications folders, and any other Spotlight has seen: one kept in
    /// Downloads or on another disk has data here too.
    static func installedApps() -> [InstalledApp] {
        var out = (appBundles() + ((try? FileManager.default.contentsOfDirectory(atPath: "/System/Applications")) ?? []).map { "/System/Applications/" + $0 })
            .filter { $0.hasSuffix(".app") }
            .map { InstalledApp(name: (($0 as NSString).lastPathComponent as NSString).deletingPathExtension, bundleID: Bundle(path: $0)?.bundleIdentifier) }
        guard let query = MDQueryCreate(kCFAllocatorDefault, "kMDItemContentType == 'com.apple.application-bundle'" as CFString, nil, nil),
              MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return out }
        for index in 0..<MDQueryGetResultCount(query) {
            guard let raw = MDQueryGetResultAtIndex(query, index) else { continue }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let file = MDItemCopyAttribute(item, kMDItemFSName) as? String else { continue }
            out.append(InstalledApp(name: (file as NSString).deletingPathExtension, bundleID: MDItemCopyAttribute(item, kMDItemCFBundleIdentifier) as? String))
        }
        return out
    }

    /// Letters and digits only: com.blackmagic-design.Resolve keeps its data in "Blackmagic Design".
    private static func plain(_ name: String) -> String { String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }

    /// Words that may stand in the name of an app's folder: its name, its ID, and its maker
    /// from the ID, since com.brave.Browser keeps its data in "BraveSoftware".
    private static func words(for apps: [InstalledApp]) -> Set<String> {
        var words = Set(apps.map { $0.name.lowercased() })
        for id in apps.compactMap({ $0.bundleID?.lowercased() }) {
            words.insert(id)
            let parts = id.split(separator: ".")
            if parts.count > 1, parts[1].count > 3 { words.insert(String(parts[1])) }
        }
        words.formUnion(words.map(plain))
        words.remove("")
        return words
    }

    /// Could an installed app, or macOS, still be using a folder with this name? Yes when in doubt.
    static func hasOwner(_ folder: String, known: Set<String>, isInstalled: (String) -> Bool) -> Bool {
        let low = folder.lowercased(), letters = plain(folder)
        if appleDataNames.contains(low) || low.hasPrefix("apple") || low.contains("com.apple.") { return true }
        // An app from the iPhone keeps its data under a number that says nothing about it.
        if UUID(uuidString: folder) != nil { return true }
        for name in Set([low, letters]) where !name.isEmpty {
            if known.contains(name) || known.contains(where: { $0.count > 3 && (name.contains($0) || $0.contains(name)) }) { return true }
        }
        // Shared folders start with "group" or a ten-character team code: ABCDE12345.com.vendor.app
        var parts = folder.split(separator: ".").map(String.init), isShared = false
        if let first = parts.first, first.lowercased() == "group" || (first.count == 10 && first == first.uppercased()) { parts.removeFirst(); isShared = true }
        guard parts.count >= 3 else { return isShared }     // UBF8T346G9.Office does not say whose it is
        // The app itself, or anything else by the same developer that may share the data.
        for length in stride(from: parts.count, through: 3, by: -1) where isInstalled(parts.prefix(length).joined(separator: ".")) { return true }
        let vendor = parts.prefix(2).joined(separator: ".").lowercased() + "."
        return known.contains { $0.hasPrefix(vendor) }
    }

    /// Data of apps that are gone: over 100 MB, no app on this Mac with that name, ID or maker,
    /// and nothing changed in there for two months. An app you still use keeps writing.
    static func orphans(installed: [InstalledApp]? = nil, home: String = Analysis.home, minimumBytes: Int64 = 100 << 20,
                        idleAtLeast: Int = 60, now: Date = Date(),
                        isInstalled: (String) -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil }) -> [OrphanData] {
        let known = words(for: installed ?? installedApps())
        var out: [OrphanData] = []
        for place in ["Library/Application Support", "Library/Containers", "Library/Group Containers"] {
            let base = home + "/" + place
            for name in (try? FileManager.default.contentsOfDirectory(atPath: base)) ?? [] {
                let path = base + "/" + name
                guard !name.hasPrefix("."), ProjectLeftovers.isRealDirectory(path), !hasOwner(name, known: known, isInstalled: isInstalled),
                      Safety.canDelete(path, home: home).ok else { continue }
                let found = measure(path), idle = found.idleDays(now: now)
                if idle >= idleAtLeast, found.reclaimable >= minimumBytes { out.append(OrphanData(path: path, size: found.reclaimable, idleDays: idle)) }
            }
        }
        return out.sorted { $0.size > $1.size }
    }
}
