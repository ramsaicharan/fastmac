import Foundation

// MARK: - Things worth checking
//
// What is big, but only you can judge: a phone backup, an old project's packages, a disk
// image. Each finding says what it is and what removing it costs. Nothing here is ever
// ticked for you, and none of it is deleted without the confirmation in `DeleteSheet`.
//
// What rebuilds itself, and can go without a decision, lives in `Cleaner` instead.

struct CategoryFinding: Identifiable, Hashable {
    let id: String
    let title: String
    let detail: String
    let paths: [String]
    let size: Int64            // allocated bytes on disk, the headline number
    let logicalSize: Int64?    // set only when it materially exceeds `size` (sparse files)
    let ageDays: Int?

    init(id: String, title: String, detail: String, paths: [String], size: Int64,
         logicalSize: Int64? = nil, ageDays: Int? = nil) {
        self.id = id
        self.title = title
        self.detail = detail
        self.paths = paths
        self.size = size
        self.logicalSize = (logicalSize != nil && logicalSize! > size) ? logicalSize : nil
        self.ageDays = ageDays
    }
}

struct CategoryGroup: Identifiable, Hashable {
    let id: String
    let name: String
    let icon: String
    let explanation: String
    var findings: [CategoryFinding]
    var unreadablePaths: [String]   // exists, but blocked (almost always: no Full Disk Access)
    var elapsed: Double

    var totalSize: Int64 { findings.reduce(0) { $0 + $1.size } }
    var needsFullDiskAccess: Bool { !unreadablePaths.isEmpty }
}

// MARK: - Analyzers

enum Categories {
    static let home = NSHomeDirectory()

    // MARK: readability
    //
    // ~/Library/Mail, MobileSync backups, and (on modern macOS) even Chrome's data
    // directory are TCC-protected: `lstat` succeeds but `opendir` fails with EPERM/EACCES
    // when Full Disk Access has not been granted. Reporting that as "0 bytes, nothing
    // here" would be a silent lie, so every analyzer below routes through this first and
    // records the path as unreadable instead of pretending it is empty.

    enum ReadStatus { case ok, missing, denied }

    static func readStatus(_ path: String) -> ReadStatus {
        var st = stat()
        guard lstat(path, &st) == 0 else { return .missing }
        if (st.st_mode & S_IFMT) == S_IFDIR {
            guard let d = opendir(path) else {
                return (errno == EACCES || errno == EPERM) ? .denied : .missing
            }
            closedir(d)
        }
        return .ok
    }

    // MARK: 1. iPhone and iPad backups

    static func iosBackups() -> CategoryGroup {
        let t0 = Date()
        let base = home + "/Library/Application Support/MobileSync/Backup"
        var findings: [CategoryFinding] = []
        var unreadable: [String] = []
        let fm = FileManager.default

        switch readStatus(base) {
        case .missing:
            break
        case .denied:
            unreadable.append(base)
        case .ok:
            if let entries = try? fm.contentsOfDirectory(atPath: base) {
                for e in entries.sorted() where !e.hasPrefix(".") {
                    let dir = base + "/" + e
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: dir, isDirectory: &isDir), isDir.boolValue
                    else { continue }
                    var deviceName = e
                    var productType = ""
                    var lastBackup: Date?
                    if let data = fm.contents(atPath: dir + "/Info.plist"),
                       let plist = try? PropertyListSerialization.propertyList(
                           from: data, options: [], format: nil) as? [String: Any] {
                        deviceName = (plist["Device Name"] as? String) ?? deviceName
                        productType = (plist["Product Type"] as? String) ?? ""
                        lastBackup = plist["Last Backup Date"] as? Date
                    }
                    let size = Analysis.sizeOf(dir)
                    guard size >= 1 << 20 else { continue }
                    let ageDays = lastBackup.map {
                        max(0, Int(Date().timeIntervalSince($0) / 86400))
                    }
                    let ageText = ageDays.map { $0 == 0 ? "today" : "\($0) day\($0 == 1 ? "" : "s") ago" } ?? "on an unknown date"
                    findings.append(CategoryFinding(
                        id: dir,
                        title: productType.isEmpty ? deviceName : "\(deviceName) (\(productType))",
                        detail: "Last backed up \(ageText). This may be the only copy of what was on the device.",
                        paths: [dir], size: size, ageDays: ageDays))
                }
            } else {
                unreadable.append(base)
            }
        }
        return CategoryGroup(
            id: "ios-backups", name: "iPhone and iPad backups", icon: "iphone",
            explanation: "Backups Finder made on this Mac, including ones for devices you no longer own.",
            findings: findings.sorted { $0.size > $1.size },
            unreadablePaths: unreadable, elapsed: Date().timeIntervalSince(t0))
    }

    // MARK: 2. Developer data that does not come back by itself

    struct DevDataDef { let name: String; let relPaths: [String]; let cost: String }

    static let devDataDefs: [DevDataDef] = [
        .init(name: "Xcode archives", relPaths: ["/Library/Developer/Xcode/Archives"],
              cost: "These are your only local copies of past release builds and their crash symbols."),
        .init(name: "iPhone and iPad simulators", relPaths: ["/Library/Developer/CoreSimulator/Devices"],
              cost: "Removes the simulators and everything saved in them. Xcode can make new, empty ones."),
        .init(name: "Docker data", relPaths: ["/Library/Containers/com.docker.docker/Data"],
              cost: "Images download again, but data stored in Docker volumes is lost. Quit Docker first."),
        .init(name: "Programs started with npx", relPaths: ["/.npm/_npx"],
              cost: "They download again when next used. A tool or Claude connector running from here now can fail until it is restarted."),
        .init(name: "Programs started with uvx, and uv downloads", relPaths: ["/.cache/uv"],
              cost: "They download again when next used. A tool running from here now can fail until it is restarted."),
        .init(name: "Test browsers (Playwright, Puppeteer)", relPaths: ["/Library/Caches/ms-playwright", "/.cache/puppeteer"],
              cost: "Browser tests fail until you install the browsers again."),
        .init(name: "Poetry environments", relPaths: ["/Library/Caches/pypoetry/virtualenvs"],
              cost: "Each project needs `poetry install` before it runs again."),
        .init(name: "Maven repository", relPaths: ["/.m2/repository"],
              cost: "Downloads again, except packages you built and installed on this Mac."),
        .init(name: "Conda packages", relPaths: ["/opt/anaconda3/pkgs", "/opt/miniconda3/pkgs", "/miniconda3/pkgs", "/.conda/pkgs"],
              cost: "Downloads again. Environments on another disk can stop working."),
        .init(name: "Dart and Flutter packages", relPaths: ["/.pub-cache"],
              cost: "Downloads again, but tools you activated globally need activating again."),
        .init(name: "AI models from Hugging Face", relPaths: ["/.cache/huggingface"],
              cost: "Large downloads. Models you trained or changed yourself do not come back."),
    ]

    static func developerData(home: String = Categories.home, minimumBytes: Int64 = 100 << 20) -> CategoryGroup {
        let t0 = Date()
        var findings: [CategoryFinding] = []
        var unreadable: [String] = []
        for def in devDataDefs {
            var paths: [String] = []
            for rel in def.relPaths {
                switch readStatus(home + rel) {
                case .ok: paths.append(home + rel)
                case .denied: unreadable.append(home + rel)
                case .missing: continue
                }
            }
            guard !paths.isEmpty else { continue }
            let size = paths.reduce(Int64(0)) { $0 + Analysis.sizeOf($1) }
            guard size >= minimumBytes else { continue }
            findings.append(CategoryFinding(id: "dev/" + def.name, title: def.name, detail: def.cost, paths: paths, size: size))
        }
        return CategoryGroup(
            id: "dev-data", name: "Developer data", icon: "hammer",
            explanation: "Big folders your tools made that do not simply come back.",
            findings: findings.sorted { $0.size > $1.size },
            unreadablePaths: unreadable, elapsed: Date().timeIntervalSince(t0))
    }

    // MARK: 3. Packages and build output of projects nobody is working on

    /// Folder name → files that must sit beside it.
    static let buildOutput: [String: [String]] = [
        "node_modules": ["package.json"], ".next": ["package.json"],
        "dist": ["package.json", "pyproject.toml", "setup.py"],
        "build": ["package.json", "pyproject.toml", "setup.py", "CMakeLists.txt", "build.gradle", "build.gradle.kts", "Package.swift", "pubspec.yaml"],
        "target": ["Cargo.toml", "pom.xml", "build.sbt"],
        ".venv": [], "venv": [],                    // recognised by the pyvenv.cfg inside instead
    ]
    private static let staleWalkSkipNames: Set<String> =
        ["Library", ".Trash", "Pictures", "Movies", "Music", "Public", "Applications", ".git"]

    static func isBuildOutput(_ name: String, in dir: String) -> Bool {
        guard let evidence = buildOutput[name] else { return false }
        func exists(_ file: String) -> Bool { FileManager.default.fileExists(atPath: dir + "/" + file) }
        if evidence.isEmpty { return exists(name + "/pyvenv.cfg") }
        guard evidence.contains(where: exists) else { return false }
        // Ordinary words. Many projects keep their own scripts in "build", so these count only
        // when git leaves them out, or when Cargo marked the folder as its cache.
        guard ["build", "dist", "target"].contains(name) else { return true }
        return exists(name + "/CACHEDIR.TAG") || isIgnoredByGit(name, in: dir)
    }

    /// Does a .gitignore name this folder outright? Only the plainest lines count, and the
    /// answer is no when a line takes something back out, or when there is no repository.
    static func isIgnoredByGit(_ name: String, in dir: String) -> Bool {
        var folder = dir, path = name, found = false
        for _ in 0..<8 {
            for line in ((try? String(contentsOfFile: folder + "/.gitignore", encoding: .utf8)) ?? "").split(whereSeparator: \.isNewline) {
                var rule = line.trimmingCharacters(in: .whitespaces)
                if rule.hasPrefix("!"), rule.contains(name) || rule.contains("*") { return false }
                var anywhere = !rule.dropLast().contains("/")               // "dist" and "dist/", at any depth
                if rule.hasPrefix("**/") { rule.removeFirst(3); anywhere = true }
                if rule.hasPrefix("/") { rule.removeFirst() }
                for end in ["/**", "/*", "/"] where rule.hasSuffix(end) { rule.removeLast(end.count); break }
                if rule == path || (anywhere && rule == name) { found = true }
            }
            if FileManager.default.fileExists(atPath: folder + "/.git") { return found }
            let parent = (folder as NSString).deletingLastPathComponent
            if parent == folder || folder == home || parent == "/" { return false }
            path = (folder as NSString).lastPathComponent + "/" + path
            folder = parent
        }
        return false
    }

    /// Was anything in this project edited, or committed, since `cutoff`? A dependency
    /// folder's own date only moves on an install, so a project in daily use can have a
    /// node_modules that looks months old. Judge the project, not the folder.
    static func workedOn(_ dir: String, since cutoff: Date, limit: Int = 4_000) -> Bool {
        let after = cutoff.timeIntervalSince1970
        func isRecent(_ path: String) -> Bool {
            var st = stat()
            return lstat(path, &st) == 0 && TimeInterval(st.st_mtimespec.tv_sec) >= after
        }
        var root = dir
        for _ in 0..<6 {                            // a package inside a bigger repository
            let git = root + "/.git"
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: git, isDirectory: &isDir) {
                var store = git
                if !isDir.boolValue, let text = try? String(contentsOfFile: git, encoding: .utf8), text.hasPrefix("gitdir: ") {
                    store = text.dropFirst(8).trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if ["index", "HEAD", "logs/HEAD"].contains(where: { isRecent(store + "/" + $0) }) { return true }
                break
            }
            let parent = (root as NSString).deletingLastPathComponent
            if parent == root || parent == home || parent == "/" { break }
            root = parent
        }
        var seen = 0
        var queue = [dir]
        while let next = queue.popLast(), seen < limit {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: next) else { continue }
            for entry in entries where entry != ".DS_Store" && entry != ".git" && entry != "node_modules" && !isBuildOutput(entry, in: next) {
                seen += 1
                let path = next + "/" + entry
                var st = stat()
                guard lstat(path, &st) == 0 else { continue }
                if TimeInterval(st.st_mtimespec.tv_sec) >= after { return true }
                if (st.st_mode & S_IFMT) == S_IFDIR, !entry.hasPrefix(".") { queue.append(path) }
            }
        }
        return false
    }

    /// One finding per project. The walk stops at each match: it never goes looking for a
    /// `node_modules` inside a `node_modules`.
    static func staleBuildOutput(root: String? = nil, staleDays: Int = 60, minimumBytes: Int64 = 50 << 20,
                                 timeBudget: TimeInterval = 12, maxDirsVisited: Int = 150_000, now: Date = Date())
        -> CategoryGroup {
        let t0 = Date()
        let start = URL(fileURLWithPath: root ?? home).standardizedFileURL.path
        let cutoff = now.addingTimeInterval(-Double(staleDays) * 86_400)
        var found: [String: [String]] = [:]         // project folder → what can go
        var visited = 0
        var truncated = false
        var stack: [String] = [start]

        while let dir = stack.popLast() {
            if visited >= maxDirsVisited || (visited % 256 == 0 && Date().timeIntervalSince(t0) > timeBudget) {
                truncated = true; break
            }
            visited += 1
            guard let d = opendir(dir) else { continue }
            defer { closedir(d) }
            while let entPtr = readdir(d) {
                let ent = entPtr.pointee
                var buf = ent.d_name
                let name = withUnsafePointer(to: &buf) {
                    $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.d_namlen) + 1) {
                        String(cString: $0)
                    }
                }
                if name == "." || name == ".." { continue }
                var isDir = ent.d_type == UInt8(DT_DIR)
                if ent.d_type == UInt8(DT_UNKNOWN) {
                    var st = stat()
                    if lstat(dir + "/" + name, &st) == 0 { isDir = (st.st_mode & S_IFMT) == S_IFDIR }
                }
                guard isDir else { continue }
                if buildOutput[name] != nil {
                    if isBuildOutput(name, in: dir) { found[dir, default: []].append(dir + "/" + name); continue }
                    if name.hasPrefix(".") || name == "node_modules" { continue }
                }
                if name.hasPrefix(".") || staleWalkSkipNames.contains(name) { continue }
                stack.append(dir == "/" ? "/" + name : dir + "/" + name)
            }
        }

        var findings: [CategoryFinding] = []
        for (project, paths) in found where !workedOn(project, since: cutoff) {
            let size = paths.reduce(Int64(0)) { $0 + Analysis.sizeOf($1) }
            guard size >= minimumBytes else { continue }
            let names = paths.map { ($0 as NSString).lastPathComponent }.sorted()
            findings.append(CategoryFinding(
                id: project + "#build", title: (project as NSString).lastPathComponent,
                detail: "\(ListFormatter.localizedString(byJoining: names)) in a project nobody has edited for \(staleDays)+ days. Reinstall or rebuild if you open it again.",
                paths: paths.sorted(), size: size))
        }
        return CategoryGroup(
            id: "stale-build", name: "Projects you stopped working on", icon: "wrench.and.screwdriver",
            explanation: "Installed packages and build output only. The projects’ own files stay.\(truncated ? " The time limit was reached, so some folders were not looked at." : "")",
            findings: findings.sorted { $0.size > $1.size },
            unreadablePaths: [], elapsed: Date().timeIntervalSince(t0))
    }

    // MARK: 4. Installers for apps you already have

    /// Disk images and packages only. A .zip in Downloads is as likely to be someone's
    /// photos or a client's files as an installer, so zips are never listed here.
    static let installerExtensions: Set<String> = ["dmg", "pkg", "xip"]

    static func oldInstallers(folder: String? = nil, installed: [String]? = nil,
                              minimumBytes: Int64 = 5 << 20, now: Date = Date()) -> CategoryGroup {
        let t0 = Date()
        let downloads = folder ?? home + "/Downloads"
        var findings: [CategoryFinding] = []
        var unreadable: [String] = []
        switch readStatus(downloads) {
        case .missing: break
        case .denied: unreadable.append(downloads)
        case .ok:
            let installed = installed ?? installedAppNames()
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: downloads) else {
                unreadable.append(downloads); break
            }
            for e in entries where installerExtensions.contains((e as NSString).pathExtension.lowercased()) {
                let full = downloads + "/" + e
                var st = stat()
                guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                let allocated = Int64(st.st_blocks) * 512
                guard allocated >= minimumBytes else { continue }
                let age = max(0, Int((now.timeIntervalSince1970 - TimeInterval(st.st_mtimespec.tv_sec)) / 86400))
                let match = installed.first { installerMatches(app: $0, filename: e) }
                findings.append(CategoryFinding(
                    id: full, title: e,
                    detail: match.map { "\($0) is installed. You need this file only to install it again without downloading." }
                        ?? "No installed app has this exact name. Keep it if you still plan to install it.",
                    paths: [full], size: CloneSize.reclaimable(allocated: allocated, name: full), ageDays: age))
            }
        }
        return CategoryGroup(
            id: "old-installers", name: "Installers in Downloads", icon: "shippingbox",
            explanation: "Disk images and packages, checked against the apps you have.",
            findings: findings.sorted { $0.size > $1.size },
            unreadablePaths: unreadable, elapsed: Date().timeIntervalSince(t0))
    }

    /// "Google Chrome-131.0.6778.109 (1).dmg" → "googlechrome".
    static func installerStem(_ filename: String) -> String {
        var s = (filename as NSString).deletingPathExtension
        s = s.replacingOccurrences(of: #"\s*\(\d+\)$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[-_ ]v?\d+(\.\d+)*([-_ .].*)?$"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"[-_ ](mac(os)?|osx|darwin|arm64|aarch64|x64|x86_64|intel|universal|installer|setup)(?=$|[-_ .])"#,
                                   with: "", options: [.regularExpression, .caseInsensitive])
        return s.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// The whole name must match. "Note.dmg" is not an installer for "Notes".
    static func installerMatches(app: String, filename: String) -> Bool {
        let stem = installerStem(filename)
        return stem.count > 1 && stem == app.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    static func installedAppNames() -> [String] {
        ["/Applications", home + "/Applications"].flatMap { root in
            ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [])
                .filter { $0.hasSuffix(".app") }.map { ($0 as NSString).deletingPathExtension }
        }
    }

    // MARK: 5. Virtual machine disks

    static func sparseDescription(logical: Int64, allocated: Int64) -> String {
        if logical > allocated * 2 {
            return "Finder shows \(fmt(logical)), but it uses \(fmt(allocated)). Deleting it removes everything inside the virtual machine."
        }
        return "Deleting it removes everything inside the virtual machine."
    }

    private static let sparseVMDirs: [String] = [
        home + "/Library/Containers/com.docker.docker/Data/vms",
        home + "/Library/Group Containers/group.com.docker/Data/vms",
        home + "/Parallels",
        home + "/Documents/Virtual Machines.localized",
        home + "/Library/Containers/com.utmapp.UTM/Data/Documents",
    ]
    private static let sparseExtensions: Set<String> =
        ["raw", "qcow2", "vdi", "vmdk", "hdd", "pvm"]

    static func sparseFiles() -> CategoryGroup {
        let t0 = Date()
        var findings: [CategoryFinding] = []
        var unreadable: [String] = []
        var files: [String] = []

        for dir in sparseVMDirs {
            switch readStatus(dir) {
            case .denied: unreadable.append(dir)
            case .missing: continue
            case .ok: findExtensions(in: dir, exts: sparseExtensions, into: &files, depth: 5)
            }
        }
        files = Array(Set(files))

        for path in files.sorted() {
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            let allocated = Int64(st.st_blocks) * 512
            let logical = Int64(st.st_size)
            guard allocated >= 50 << 20 || logical >= 50 << 20 else { continue }
            findings.append(CategoryFinding(
                id: path, title: (path as NSString).lastPathComponent,
                detail: sparseDescription(logical: logical, allocated: allocated),
                paths: [path], size: CloneSize.reclaimable(allocated: allocated, name: path),
                logicalSize: logical))
        }
        return CategoryGroup(
            id: "sparse-files", name: "Virtual machine disks", icon: "externaldrive",
            explanation: "Docker, Parallels and UTM disks. Sizes are what they really use, not the larger figure Finder shows.",
            findings: findings.sorted { $0.size > $1.size },
            unreadablePaths: unreadable, elapsed: Date().timeIntervalSince(t0))
    }

    static func findExtensions(in dir: String, exts: Set<String>, into out: inout [String],
                               depth: Int) {
        guard depth > 0, let d = opendir(dir) else { return }
        defer { closedir(d) }
        while let entPtr = readdir(d) {
            let ent = entPtr.pointee
            var buf = ent.d_name
            let name = withUnsafePointer(to: &buf) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(ent.d_namlen) + 1) {
                    String(cString: $0)
                }
            }
            if name == "." || name == ".." { continue }
            let full = dir + "/" + name
            if ent.d_type == UInt8(DT_DIR) {
                findExtensions(in: full, exts: exts, into: &out, depth: depth - 1)
            } else if ent.d_type == UInt8(DT_REG) || ent.d_type == UInt8(DT_UNKNOWN) {
                if exts.contains((name as NSString).pathExtension.lowercased()) { out.append(full) }
            }
        }
    }

    // MARK: sweep

    typealias Analyzer = (id: String, run: @Sendable () -> CategoryGroup)

    /// Every group, slowest last, so a screen can show each one as soon as it is ready.
    static let analyzers: [Analyzer] = [
        ("ios-backups", { iosBackups() }),
        ("old-installers", { oldInstallers() }),
        ("sparse-files", { sparseFiles() }),
        ("dev-data", { developerData() }),
        ("project-leftovers", { projectLeftovers() }),
        ("stale-build", { staleBuildOutput() }),
    ]

    static func sweep() -> [CategoryGroup] { analyzers.map { $0.run() } }

    static func projectLeftovers() -> CategoryGroup {
        let t0 = Date()
        let reading = ProjectLeftovers.read()
        return ProjectLeftovers.categoryGroup(reading, elapsed: Date().timeIntervalSince(t0))
    }
}
