import Darwin
import Foundation

/// Everything that can delete, tried on throwaway folders made for the purpose. Nothing in
/// here reads or touches the person's own files.
enum CleanerSelfCheck {
    private static let fm = FileManager.default
    private static let hour: TimeInterval = 3_600
    private static let day: TimeInterval = 86_400

    static func run() -> [String] {
        var out: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            out.append("\(ok ? "PASS" : "FAIL")  \(label)" + (ok || detail().isEmpty ? "" : " — \(detail())"))
        }
        let base = NSTemporaryDirectory() + "fastmac-clean-check-\(UUID().uuidString)"
        defer { restore(base); try? fm.removeItem(atPath: base) }
        guard (try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)) != nil else { return ["FAIL  could not make a test folder"] }
        guard_(base + "/guard", check)
        remover(base + "/remover", check)
        keeping(base + "/keeping", check)
        precious(base + "/precious", check)
        copies(base + "/copies", check)
        openFiles(base + "/open", check)
        appData(base + "/data", check)
        measuring(base + "/sizes", check)
        deadTests(base + "/tests", check)
        oldVersions(base + "/versions", check)
        caches(base + "/caches", check)
        profiles(base + "/profiles", check)
        whole(base + "/whole", check)
        return out
    }

    private typealias Check = (String, Bool, @autoclosure () -> String) -> Void

    // MARK: fixtures

    private static func folder(_ path: String) { try? fm.createDirectory(atPath: path, withIntermediateDirectories: true) }
    private static func file(_ path: String, _ bytes: Int = 4_096, contents: Data? = nil) {
        folder((path as NSString).deletingLastPathComponent)
        fm.createFile(atPath: path, contents: contents ?? Data(repeating: 7, count: bytes))
    }
    private static func age(_ path: String, _ seconds: TimeInterval) {
        try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: path)
    }
    /// Ages a whole tree, folders last, since touching a child freshens its folder.
    private static func ageAll(_ path: String, _ seconds: TimeInterval) {
        for item in (fm.enumerator(atPath: path)?.allObjects as? [String] ?? []).sorted(by: { $0.count > $1.count }) { age(path + "/" + item, seconds) }
        age(path, seconds)
    }
    private static func targets(_ paths: [String], bytes: Int64 = 0) -> [Remover.Target] { paths.compactMap { Remover.Target($0, bytes: bytes) } }
    private static func exists(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 }
    private static func restore(_ base: String) {
        for item in fm.enumerator(atPath: base)?.allObjects as? [String] ?? [] { lock(base + "/" + item, false); chmod(base + "/" + item, 0o700) }
        // Folders that could not be opened hide what is in them the first time.
        for item in fm.enumerator(atPath: base)?.allObjects as? [String] ?? [] { lock(base + "/" + item, false) }
    }
    private static func lock(_ path: String, _ on: Bool = true) { lchflags(path, on ? UInt32(UF_IMMUTABLE) : 0) }
    private static func linkFolder(_ path: String, to destination: String) {
        folder((path as NSString).deletingLastPathComponent)
        try? fm.createSymbolicLink(atPath: path, withDestinationPath: destination)
    }

    // MARK: the guard

    private static func guard_(_ home: String, _ check: Check) {
        // Keys kept in a folder of dotfiles, and a home folder that is itself a link.
        file(home + "/dotfiles/gnupg/secring.gpg"); linkFolder(home + "/.gnupg", to: home + "/dotfiles/gnupg")
        file(home + "/dotfiles/claude/projects/p/chat.jsonl"); linkFolder(home + "/.claude", to: home + "/dotfiles/claude")
        let linked = home + "-linked"
        linkFolder(linked, to: home)
        func allowed(_ path: String) -> Bool { Safety.canDelete(home + path, home: home).ok }
        func why(_ path: String) -> String { Safety.canDelete(home + path, home: home).why }
        for secret in ["/.ssh/id_ed25519", "/.aws/credentials", "/.config/gh/hosts.yml", "/.docker/config.json", "/.netrc",
                       "/Library/Keychains/login.keychain-db", "/Library/Mobile Documents/com~apple~CloudDocs/a.txt",
                       "/Library/CloudStorage/Drive/b.txt", "/Library/Messages/chat.db"] {
            file(home + secret)
            check("guard: refuses \(secret)", !allowed(secret), "")
        }
        check("guard: refuses the folder that holds keys", !allowed("/.ssh"), "")
        check("guard: refuses a folder with a sign-in somewhere inside", !allowed("/.config"), "")
        check("guard: says what is in the way", why("/dotfiles/gnupg").contains("encryption keys"), why("/dotfiles/gnupg"))

        folder(home + "/Documents/game/.git/objects")
        file(home + "/Documents/game/src/main.ts")
        file(home + "/Documents/copy/.git", contents: Data("gitdir: /elsewhere".utf8))
        file(home + "/Documents/plain/notes.txt"); folder(home + "/code/tool/.git")
        check("guard: refuses a project with its git history", !allowed("/Documents/game"), "")
        check("guard: refuses anything inside .git", !allowed("/Documents/game/.git/objects"), "")
        check("guard: refuses the folder that holds every project", !allowed("/code") && why("/code").contains("tool"), why("/code"))
        check("guard: refuses your main folders themselves", !allowed("/Documents") && why("/Documents").contains("only what is inside"), why("/Documents"))
        check("guard: allows a file in a project", allowed("/Documents/game/src/main.ts"), why("/Documents/game/src/main.ts"))
        check("guard: allows a linked working copy", allowed("/Documents/copy"), why("/Documents/copy"))
        check("guard: allows an ordinary folder", allowed("/Documents/plain"), why("/Documents/plain"))
        file(home + "/Documents/site/.hg/store/data"); file(home + "/Documents/site/index.html")
        check("guard: refuses a project kept in another system, and part of its history", !allowed("/Documents/site") && !allowed("/Documents/site/.hg/store") && allowed("/Documents/site/index.html"), why("/Documents/site"))
        for part in ["HEAD", "objects/pack/a.pack", "refs/heads/main"] { file(home + "/Documents/server/site.git/" + part) }
        check("guard: refuses a repository that is only history, part of it, and the folder around it", !allowed("/Documents/server/site.git")
              && !allowed("/Documents/server/site.git/objects/pack") && !allowed("/Documents/server"), why("/Documents/server"))
        file(home + "/Documents/Talk.key/Index/Slide.iwa")
        check("guard: a document made of several files goes whole or not at all", allowed("/Documents/Talk.key") && !allowed("/Documents/Talk.key/Index"), why("/Documents/Talk.key"))

        file(home + "/Applications/Tool.app/Contents/MacOS/Tool")
        file(home + "/Pictures/Photos Library.photoslibrary/originals/1.heic")
        check("guard: allows a whole app", allowed("/Applications/Tool.app"), why("/Applications/Tool.app"))
        check("guard: refuses part of an app", !allowed("/Applications/Tool.app/Contents/MacOS/Tool"), "")
        check("guard: refuses a photo library and its insides", !allowed("/Pictures/Photos Library.photoslibrary")
              && !allowed("/Pictures/Photos Library.photoslibrary/originals/1.heic"), "")
        check("guard: refuses climbing out with ..", !Safety.canDelete(home + "/Documents/plain/../../x", home: home).ok, "")

        // A link may point anywhere, so it is judged by where it leads.
        try? fm.createSymbolicLink(atPath: home + "/Documents/innocent", withDestinationPath: home + "/.ssh")
        check("guard: a link to keys is judged as the keys", !allowed("/Documents/innocent"), "")

        check("guard: keys are guarded where a link to them leads", !allowed("/dotfiles/gnupg/secring.gpg") && !allowed("/dotfiles/gnupg") && !allowed("/dotfiles"), "")
        check("guard: so are chats with an assistant", !allowed("/dotfiles/claude/projects/p/chat.jsonl"), "")
        for path in ["/.ssh/id_ed25519", "/.config", "/Documents", "/Documents/game", "/Library/Messages/chat.db"] {
            check("guard: refuses \(path) when the home folder is a link", !Safety.canDelete(linked + path, home: linked).ok
                  && !Safety.canDelete(home + path, home: linked).ok && !Safety.canDelete(linked + path, home: home).ok, "")
        }
        check("guard: allows an ordinary folder there", Safety.canDelete(linked + "/Documents/plain", home: linked).ok, Safety.canDelete(linked + "/Documents/plain", home: linked).why)
        check("guard: never bulk-picks from the Library there", Safety.isManaged(home + "/Library/x/y", home: linked) && Safety.isManaged(linked + "/Library/x/y", home: linked), "")

        // Bulk choices never reach into these, because identical files there are normal.
        for managed in ["/Documents/game/node_modules/a/index.js", "/Applications/Tool.app/Contents/Info.plist", "/Library/Application Support/x/y",
                        "/Documents/py/.venv/lib/z.py", "/Documents/Talk v2.key/clip.mov", "/Documents/Novel.scriv/Files/1.rtf", "/Documents/.hidden/a.bin", "/.tool/cache.bin"] {
            check("guard: never bulk-picks \(managed)", Safety.isManaged(home + managed, home: home), "")
        }
        for ordinary in ["/Documents/plain/notes copy.txt", "/Documents/Photos.old/a.jpg", "/Documents/Report v1.2/a.pdf", "/Documents/notes.bundle"] {
            check("guard: may bulk-pick \(ordinary)", !Safety.isManaged(home + ordinary, home: home), "")
        }
    }

    // MARK: removing

    private static func remover(_ home: String, _ check: Check) {
        let holding = home + "/.fastmac/deleting"
        file(home + "/outside/keep.txt")
        file(home + "/Documents/old/deep/a.txt", 10_000)
        try? fm.createSymbolicLink(atPath: home + "/Documents/old/link", withDestinationPath: home + "/outside")
        folder(home + "/Documents/old/locked"); file(home + "/Documents/old/locked/module.go"); chmod(home + "/Documents/old/locked", 0o500)

        guard let target = Remover.Target(home + "/Documents/old"), let held = try? Remover.take(target, holding: holding) else {
            check("remover: takes a folder", false, ""); return
        }
        check("remover: the item leaves its place at once", !exists(home + "/Documents/old") && exists(held), "")
        var bytes: Int64 = 0
        check("remover: empties what it took, read-only folders too", Remover.empty(held, removed: { bytes += $0 }) == 0 && !exists(held) && bytes >= 14_000, "\(bytes)")
        check("remover: never follows a link out of the folder", exists(home + "/outside/keep.txt"), "")

        try? fm.createSymbolicLink(atPath: home + "/Documents/alias", withDestinationPath: home + "/outside")
        check("remover: a link is not a target", Remover.Target(home + "/Documents/alias") == nil, "")
        check("remover: a missing item is not a target", Remover.Target(home + "/Documents/none") == nil, "")

        // Swapped after it was chosen: same name, different file.
        file(home + "/Documents/report.txt")
        let chosen = targets([home + "/Documents/report.txt"])
        try? fm.moveItem(atPath: home + "/Documents/report.txt", toPath: home + "/Documents/moved.txt")
        file(home + "/Documents/report.txt")
        let swapped = Remover.deleteForGood(chosen, home: home, holding: holding, log: false)
        check("remover: leaves an item that was replaced since", swapped.removed.isEmpty && exists(home + "/Documents/report.txt"), "")

        // What a person picks: permanent only without history inside, and only at home.
        folder(home + "/Documents/deep/a/b/proj/.git"); file(home + "/Documents/deep/a/b/proj/x.txt")
        file(home + "/Documents/junk/x.bin", 20_000)
        let picked = targets([home + "/Documents/deep", home + "/Documents/junk"], bytes: 20_000)
        let gone = Remover.deleteForGood(picked, home: home, holding: holding, log: false)
        check("remover: refuses a folder with a git project deep inside", gone.refused.count == 1 && exists(home + "/Documents/deep/a/b/proj/.git"),
              gone.refused.map(\.why).joined())
        check("remover: deletes an ordinary folder", gone.removed == [home + "/Documents/junk"] && !exists(home + "/Documents/junk") && gone.held.count == 1, "")
        check("remover: finishes in the background what it took", exists(gone.held.first ?? "")
              && { Remover.finishEarlierWork(holding: holding); return !exists(gone.held.first ?? "") }(), "")

        // A holding folder swapped for a link must not lead the emptying somewhere else.
        let slot = UUID().uuidString
        file(home + "/outside/\(slot)/precious.txt")
        try? fm.removeItem(atPath: holding)
        folder((holding as NSString).deletingLastPathComponent)
        try? fm.createSymbolicLink(atPath: holding, withDestinationPath: home + "/outside")
        Remover.finishEarlierWork(holding: holding)
        check("remover: ignores a holding folder that is a link", exists(home + "/outside/\(slot)/precious.txt"), "")
        try? fm.removeItem(atPath: holding)
        file(holding + "/notes/keep.txt")
        Remover.finishEarlierWork(holding: holding)
        check("remover: only empties slots it named itself", exists(holding + "/notes/keep.txt"), "")

        file(home + "/Documents/bin.txt")
        var trashed: [String] = []
        let trash = Remover.moveToTrash(targets([home + "/Documents/bin.txt", home + "/Documents/deep/a/b/proj"], bytes: 5), home: home,
                                        trash: { trashed.append($0.path) }, log: false)
        check("remover: moves a file to the Trash and refuses a project", trashed == [home + "/Documents/bin.txt"] && trash.bytes == 5 && trash.refused.count == 1, "")
        let failed = Remover.moveToTrash(targets([home + "/Documents/bin.txt"]), home: home, trash: { _ in throw Remover.Refusal("the disk is full") }, log: false)
        check("remover: a move that fails is reported, not counted", failed.removed.isEmpty && failed.refused.first?.why == "the disk is full", "")
    }

    /// What a delete without the Trash must leave alone, and what it says about it.
    private static func keeping(_ home: String, _ check: Check) {
        let d = home + "/Documents/", holding = home + "/.fastmac/deleting"
        func why(_ path: String) -> String { Remover.reasonToKeep(d + path) ?? "" }
        for kind in [".git", ".hg", ".svn", ".jj", ".bzr"] {
            file(d + "work\(kind)/deep/\(kind)/x")
            check("keeping: a folder with a \(kind) project inside", why("work\(kind)").contains("project with its history"), why("work\(kind)"))
        }
        file(d + "bare/repo.git/HEAD"); file(d + "bare/repo.git/objects/a"); file(d + "bare/repo.git/refs/b")
        check("keeping: a git repository without a working copy", why("bare").contains("git repository"), why("bare"))
        file(d + "music/Songs/Album.logicx/data"); file(d + "photos/Family.photoslibrary/originals/1.heic")
        check("keeping: a music project and a photo library", why("music").contains("Album.logicx") && why("photos").contains("Family.photoslibrary"), why("music"))
        file(d + "closed/inner/secret.txt"); chmod(d + "closed/inner", 0)
        check("keeping: a folder it cannot look into", why("closed").contains("could not look into “inner”"), why("closed"))
        file(d + "tool.app/project/.git/HEAD"); file(d + "real.app/Contents/Info.plist"); file(d + "real.app/Contents/Resources/.git/HEAD")
        check("keeping: a folder is not an app because of its name", !why("tool.app").isEmpty && why("real.app").isEmpty, why("real.app"))
        file(d + "plain/a/b/c.txt")
        check("keeping: nothing to say about an ordinary folder", why("plain").isEmpty, why("plain"))

        // Locked in Finder. Moving it would work for a folder around it, deleting would not.
        file(d + "locked.txt"); file(d + "around/inner.txt"); lock(d + "locked.txt"); lock(d + "around/inner.txt")
        let locked = Remover.deleteForGood(targets([d + "locked.txt", d + "around"]), home: home, holding: holding, uses: [], log: false)
        check("keeping: something locked, by itself or in a folder", locked.removed.isEmpty && locked.refused.map(\.why).allSatisfy { $0.contains("locked") }
              && exists(d + "locked.txt") && exists(d + "around/inner.txt"), locked.refused.map(\.why).joined(separator: " / "))
        file(home + "/stuck/a.txt"); file(home + "/stuck/b/locked.txt"); lock(home + "/stuck/b/locked.txt")
        check("keeping: says how much would not go", Remover.empty(home + "/stuck") == 1 && exists(home + "/stuck/b/locked.txt") && !exists(home + "/stuck/a.txt"), "")

        // An extra copy goes only while it is still a copy of the one that stays.
        let size = 3 << 20
        for name in ["same", "edited", "kept-edited", "kept-gone"] { file(d + "copies/\(name)-1.bin", size); file(d + "copies/\(name)-2.bin", size) }
        func change(_ path: String) { let handle = FileHandle(forWritingAtPath: path); _ = try? handle?.seek(toOffset: UInt64(size - 1)); handle?.write(Data([9])); try? handle?.close() }
        let pairs = ["same", "edited", "kept-edited", "kept-gone"].compactMap { Remover.Target(d + "copies/\($0)-2.bin", copyOf: d + "copies/\($0)-1.bin") }
        change(d + "copies/edited-2.bin"); change(d + "copies/kept-edited-1.bin"); try? fm.removeItem(atPath: d + "copies/kept-gone-1.bin")
        let copies = Remover.deleteForGood(pairs, home: home, holding: holding, uses: [], log: false)
        check("keeping: a copy that changed since the search, or whose original did", copies.removed == [d + "copies/same-2.bin"] && copies.refused.count == 3
              && copies.refused.allSatisfy { $0.why.contains("no longer the same") } && exists(d + "copies/kept-gone-2.bin"), copies.refused.map(\.why).joined(separator: " / "))
        check("keeping: a file is no copy of itself", !Remover.sameContents(d + "copies/same-1.bin", d + "copies/same-1.bin"), "")
        file(d + "open.txt"); file(d + "unsure.txt")
        let used = [OpenFiles.Use(pid: 1, program: "Pages", path: OpenFiles.realPath(d + "open.txt") ?? "")]
        let open = Remover.deleteForGood(targets([d + "open.txt"]), home: home, holding: holding, uses: used, log: false)
        let unsure = Remover.deleteForGood(targets([d + "unsure.txt"]), home: home, holding: holding, uses: used + [.unchecked], log: false)
        check("keeping: a file a program has open", open.removed.isEmpty && open.refused.first?.why.hasPrefix("Pages is using it") == true, open.refused.first?.why ?? "")
        check("keeping: anything, when there was no time to check", unsure.removed.isEmpty && unsure.refused.first?.why.contains("could not check") == true, unsure.refused.first?.why ?? "")
        Remover.finishEarlierWork(holding: holding)

        // Something else took the name in the instant before the move. It goes back, but never
        // over what is there by now, and what is held is never emptied.
        file(holding + "/arriving-1/letter.txt", 100)
        _ = Remover.putBack(holding + "/arriving-1/letter.txt", to: d + "letter.txt")
        check("keeping: what was taken by mistake goes back", exists(d + "letter.txt") && !exists(holding + "/arriving-1"), "")
        file(holding + "/arriving-2/letter.txt", 200)
        let stays = Remover.putBack(holding + "/arriving-2/letter.txt", to: d + "letter.txt")
        Remover.finishEarlierWork(holding: holding)
        check("keeping: never over something else, and it says where it is", Analysis.measure(d + "letter.txt").logical == 100 && exists(holding + "/arriving-2/letter.txt")
              && stays.description.contains("arriving-2"), stays.description)
        check("keeping: and what is left there can be found again", Remover.strays(holding: holding) == [holding + "/arriving-2/letter.txt"], "")
    }

    /// What may only go to the Trash: by its place, its name, and what is in it.
    private static func precious(_ home: String, _ check: Check) {
        func why(_ path: String) -> String { Remover.Target(home + path).flatMap { Remover.whyOnlyTrash($0, home: home) } ?? "" }
        let support = "/Library/Application Support/"
        for (path, says) in [
            ("/Documents/old laptop/id_rsa", "it may hold keys or sign-ins"), ("/Documents/vault.kdbx", "it may hold keys or sign-ins"), ("/Documents/upload-keystore.jks", "keys or sign-ins"),
            ("/Documents/Inbox.mbox/mbox", "“Inbox.mbox”, which may hold mail"), ("/Music/Song.logicx/Alternatives/a", "“Song.logicx”, which may hold photo, music"),
            ("/Music/Media.localized/song.mp3", "which may hold photo, music"), ("/.zshrc", "hidden items"), ("/.config/tool/settings.json", "hidden items"),
            (support + "Editor/notes.db", "data an app saved"), (support + "MobileSync/Backup/1/Manifest.db", "a backup of an iPhone"), ("/Library/Containers/com.x.y/Data/a", "data an app saved"),
        ] {
            file(home + path)
            check("precious: only to the Trash, \(path)", why(path).contains(says), why(path))
        }
        check("precious: a folder is looked through for them", why("/Documents/old laptop") == "“id_rsa” inside it may hold keys or sign-ins", why("/Documents/old laptop"))
        file(home + "/Library/Caches/IDE/2026/LocalHistory/a")
        check("precious: even in a cache", why("/Library/Caches/IDE").contains("“LocalHistory” inside it may hold older versions of your code"), why("/Library/Caches/IDE"))
        file(home + "/.cargo/registry/src/a.rs"); file(home + "/.cargo/credentials.toml")
        check("precious: a tool's folder with a sign-in, not its downloads", why("/.cargo").contains("hidden items") && why("/.cargo/registry").isEmpty, why("/.cargo/registry"))

        // Downloads, build output and caches go right away, whatever test keys packages bring.
        for path in ["/Documents/app/node_modules/tls/test/server.p12", "/Documents/app/.venv/lib/site-packages/x/key.pfx", "/Documents/app/dist/main.js", "/Documents/app/android/debug.keystore",
                     "/Library/Caches/Browser/data", "/.npm/_npx/1/a.js", "/.cache/tool/a", support + "Chatter/Code Cache/js/1", "/Downloads/Setup.dmg", "/Movies/clip.mov"] {
            file(home + path)
            check("precious: right away, \(path)", why(path).isEmpty, why(path))
        }
        // What the AI models page offers to delete.
        let offered = (AIStorageSource.modelSources + AIStorageSource.desktopCacheSources).map { "/" + $0.relativePath + "/one/file" }
        offered.forEach { file(home + $0) }
        let held = offered.filter { !why($0).isEmpty || !Safety.canDelete(home + $0, home: home).ok }
        check("precious: right away, models and the caches of AI apps", held.isEmpty, held.joined(separator: ", "))
        check("precious: a project folder with packages in it", why("/Documents/app").isEmpty && why("/Documents/app/node_modules").isEmpty, why("/Documents/app"))
        file(home + "/Documents/app/certs/server.p12")
        check("precious: but not with a key of its own", why("/Documents/app").contains("“server.p12” inside it"), why("/Documents/app"))

        // Judged by where it really is, not only by the way it was reached.
        linkFolder(home + "/Documents/shortcut", to: home + support + "Editor")
        check("precious: through a link into the Library", why("/Documents/shortcut/notes.db") == "it is data an app saved", why("/Documents/shortcut/notes.db"))
        file(home + "-elsewhere/a.txt")
        check("precious: outside the home folder", Remover.Target(home + "-elsewhere/a.txt").flatMap { Remover.whyOnlyTrash($0, home: home) } == "it is outside your home folder", "")

        var trashed: [String] = []
        let key = targets([home + "/Documents/old laptop/id_rsa"]), holding = home + "/.fastmac/deleting"
        let refused = Remover.deleteForGood(key, home: home, holding: holding, uses: [], log: false)
        let moved = Remover.moveToTrash(key, home: home, trash: { trashed.append($0.lastPathComponent) }, log: false)
        check("precious: a delete refuses it, the Trash takes it", refused.removed.isEmpty && refused.refused.first?.why.hasSuffix("use the Trash") == true && moved.removed.count == 1 && trashed == ["id_rsa"],
              refused.refused.first?.why ?? "")
    }

    // MARK: extra copies

    private static func copies(_ home: String, _ check: Check) {
        folder(home + "/Documents/site/.git"); file(home + "/Documents/tool/package.json"); file(home + "/Documents/package.json")
        func stays(_ names: [String]) -> [String] {
            var places = CopyPlaces(home: home)
            return places.sort(names.map { home + "/" + $0 }).stays.map { String($0.dropFirst(home.count + 1)) }.sorted()
        }
        func keeps(_ label: String, _ kept: [String], over others: [String]) { check("copies: \(label)", stays(others + kept) == kept.sorted(), stays(others + kept).joined(separator: ", ")) }
        keeps("the one not called a copy", ["Documents/a/Report.pdf"], over: ["Documents/a/Report copy.pdf", "Documents/a/Report (1).pdf"])
        keeps("one filed in a folder, before one on the Desktop or in Downloads", ["Documents/2026/Report.pdf"], over: ["Downloads/Report.pdf", "Desktop/Report.pdf"])
        keeps("one filed in a folder, before one lying in Documents", ["Documents/2026/Report.pdf"], over: ["Documents/Report.pdf"])
        keeps("the original, before one in a backup folder", ["Movies/trip/a.mov"], over: ["Documents/Backup 2024/a.mov"])
        keeps("one on the Desktop, before the download", ["Desktop/a.zip"], over: ["Downloads/a.zip"])
        keeps("every one that a project may need", ["Documents/site/logo.png", "Documents/tool/src/logo.png"], over: ["Downloads/logo.png"])
        keeps("and the best one outside", ["Documents/brand/logo.png", "Documents/site/logo.png"], over: ["Desktop/logo.png"])
        keeps("a stray package.json in Documents makes nothing a project", ["Documents/x/a.bin"], over: ["Documents/yy/a.bin"])
        let copied = ["Report copy.pdf", "Report copy 2.pdf", "Report-copy.pdf", "Report (1).pdf", "Copy of Report.pdf"], plain = ["Copyright.pdf", "photocopy.pdf", "Report (2026).pdf", "copy.txt", "Report 2.pdf"]
        check("copies: a name says it, or does not", copied.allSatisfy(CopyPlaces.saysCopy) && !plain.contains(where: CopyPlaces.saysCopy), plain.filter(CopyPlaces.saysCopy).joined(separator: ", "))

        let same = Data(repeating: 5, count: 200_000)
        for path in ["Documents/site/film.bin", "Documents/tool/film.bin", "Documents/one/film.bin", "Downloads/film.bin"] { file(home + "/" + path, contents: same) }
        let inProjects = Analysis.duplicates(bySize: [200_000: [home + "/Documents/site/film.bin", home + "/Documents/tool/film.bin"]], home: home)
        let found = Analysis.duplicates(bySize: [200_000: [home + "/Downloads/film.bin", home + "/Documents/one/film.bin"]], home: home)
        check("copies: ones that only projects have are not listed", inProjects.isEmpty, "\(inProjects.count)")
        check("copies: the download is the extra one, with what it frees", found.first?.extras == [home + "/Downloads/film.bin"] && (found.first?.wasted ?? 0) >= 200_000, "\(found.first?.extras ?? [])")

        var group = DupeGroup(size: 10, paths: ["/a", "/b", "/c"])
        check("copies: one stays to begin with", group.extras == ["/b", "/c"] && group.wasted == 20, "")
        group.set("/a", stays: false)
        check("copies: the last one cannot be ticked away", group.stays == ["/a"] && !group.canGo("/a") && group.canGo("/b"), "")
        group.set("/c", stays: true); group.set("/a", stays: false)
        check("copies: another may stay in its place", group.stays == ["/c"] && group.extras == ["/a", "/b"], "")
        check("copies: if that one is gone by now, the best of the rest stays", group.without { $0 == "/c" }?.stays == ["/a"], "")
        check("copies: a single one is no longer listed", group.without { $0 != "/c" } == nil, "")
    }

    // MARK: data of apps that are gone

    private static func appData(_ home: String, _ check: Check) {
        let support = "/Library/Application Support/", containers = "/Library/Containers/", groups = "/Library/Group Containers/"
        func data(_ path: String, days: Double = 100) { file(home + path + "/a/b/c/data.bin", 200_000); ageAll(home + path, days * day) }
        for path in [support + "Old Tool", containers + "com.gone.editor", groups + "ABCDE12345.com.gone.editor"] { data(path) }
        for path in [support + "BraveSoftware", support + "Figma", containers + "com.figma.Desktop.helper", containers + "com.known.app.share",
                     groups + "UBF8T346G9.Office", groups + "group.shared", support + "com.apple.something", support + "Black Magic", support + "Native_Instruments",
                     containers + "0A1B2C3D-0000-4000-8000-00AA11BB22CC"] { data(path) }
        data(support + "Still Used"); age(home + support + "Still Used/a/b/c/data.bin", day)
        let installed = [Analysis.InstalledApp(name: "Brave Browser", bundleID: "com.brave.Browser"), .init(name: "Figma", bundleID: "com.figma.Desktop"),
                         .init(name: "Resolve", bundleID: "com.black-magic.Resolve"), .init(name: "Kontakt 7", bundleID: "com.native-instruments.Kontakt")]
        let found = Analysis.orphans(installed: installed, home: home, minimumBytes: 100_000, isInstalled: { $0 == "com.known.app" })
        let names = Set(found.map { ($0.path as NSString).lastPathComponent })
        check("app data: finds what a removed app left", names.isSuperset(of: ["Old Tool", "com.gone.editor", "ABCDE12345.com.gone.editor"]), names.sorted().joined(separator: ", "))
        check("app data: knows an app by its maker’s name", !names.contains("BraveSoftware"), "")
        check("app data: also when the maker’s name is written with a dash or a space", !names.contains("Black Magic") && !names.contains("Native_Instruments"), "")
        check("app data: a folder that is only a number says nothing about its app", !names.contains("0A1B2C3D-0000-4000-8000-00AA11BB22CC"), "")
        check("app data: an app’s helpers belong to the app", !names.contains("com.figma.Desktop.helper") && !names.contains("com.known.app.share"), "")
        check("app data: a shared folder that names no app is left out", !names.contains("UBF8T346G9.Office") && !names.contains("group.shared"), "")
        check("app data: a file changed deep inside means it is in use", !names.contains("Still Used"), "")
        let folder = home + "/Some Applications", elsewhere = home + "/Elsewhere/Linked.app"
        for app in [folder + "/Real.app", folder + "/Suite/Inner.app", elsewhere] { file(app + "/Contents/Info.plist", 100) }
        try? FileManager.default.createSymbolicLink(atPath: folder + "/Linked.app", withDestinationPath: elsewhere)
        let removable = Analysis.removableApps(in: [folder])
        check("apps: one that is only a link is not offered for removal", removable == [folder + "/Real.app", folder + "/Suite/Inner.app"],
              removable.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
        check("apps: Safari is not offered for removal", !Analysis.removableApps().contains { $0.hasSuffix("/Safari.app") }, "")
        check("app data: nothing of macOS or of an installed app", names.count == 3 && found.allSatisfy { $0.idleDays >= 99 }, names.sorted().joined(separator: ", "))
    }

    // MARK: sizes

    private static func measuring(_ home: String, _ check: Check) {
        file(home + "/pair/one.bin", 100_000); link(home + "/pair/one.bin", home + "/pair/two.bin")
        file(home + "/apart/one.bin", 100_000); link(home + "/apart/one.bin", home + "/outside.bin")
        let pair = Analysis.measure(home + "/pair"), apart = Analysis.measure(home + "/apart")
        check("sizes: a file with two names in a folder counts once", pair.reclaimable >= 100_000 && pair.reclaimable < 150_000 && pair.allocated == pair.reclaimable, "\(pair.reclaimable)")
        check("sizes: a file that keeps a name elsewhere frees nothing", apart.reclaimable == 0 && apart.allocated >= 100_000 && Analysis.sizeOf(home + "/outside.bin") == 0, "\(apart.reclaimable)")
        file(home + "/old/a/b/c.txt"); ageAll(home + "/old", 50 * day)
        let before = Analysis.measure(home + "/old").idleDays()
        age(home + "/old/a/b/c.txt", 3 * day)
        check("sizes: the latest change is found however deep", before == 50 && Analysis.measure(home + "/old").idleDays() == 3, "\(before)")
    }

    // MARK: who is using it

    private static func openFiles(_ home: String, _ check: Check) {
        file(home + "/cache/open.log"); folder(home + "/cache-two")
        let tail = Process()
        tail.executableURL = URL(fileURLWithPath: "/usr/bin/tail")
        tail.arguments = ["-f", home + "/cache/open.log"]
        tail.standardOutput = FileHandle.nullDevice
        tail.currentDirectoryURL = URL(fileURLWithPath: home + "/cache-two")
        guard (try? tail.run()) != nil else { check("open files: could start a helper", false, ""); return }
        defer { tail.terminate(); tail.waitUntilExit() }
        var uses: [OpenFiles.Use] = []
        for _ in 0..<40 {
            uses = OpenFiles.snapshot()
            if OpenFiles.inUse(home + "/cache", in: uses) != nil { break }
            usleep(50_000)
        }
        check("open files: sees a program with a file open", OpenFiles.inUse(home + "/cache", in: uses) == "tail is using it", "\(uses.count) seen")
        check("open files: sees a program working in a folder", OpenFiles.inUse(home + "/cache-two", in: uses) == "tail is using it", "")
        check("open files: sees the file a program was started from", OpenFiles.inUse("/usr/bin/tail", in: uses) != nil, "")
        check("open files: a folder nobody uses is free", OpenFiles.inUse(home + "/nothing", in: uses) == nil, "")
        let named = [OpenFiles.Use(pid: 1, program: "x", path: "/a/cache-two/file")]
        check("open files: a longer name is another folder", OpenFiles.inUse("/a/cache", in: named) == nil && OpenFiles.inUse("/a/cache-two", in: named) != nil, "")
        check("open files: says so when there was no time to look at every program", OpenFiles.snapshot(budget: -1).contains { $0.pid == OpenFiles.Use.unchecked.pid }
              && OpenFiles.inUse("/a/free", in: named + [.unchecked])?.contains("could not check") == true, "")
    }

    // MARK: compiled tests

    private static func hash(_ n: Int) -> String { "abcdef0123456789abcdef0123456789abcd" + String(format: "%04x", n) }

    private static func footer(_ source: String, imports: Int = 0) -> Data {
        // The way Vitest writes it: values once, referred to by row.
        let rows: [Any] = [["file": "1", "id": "2", "url": "2"], source, source] + (0..<imports).map { "/imported/module-\($0).ts" as Any }
        return Data("export default 1\n//# vitestCache=".utf8) + (try! JSONSerialization.data(withJSONObject: rows, options: [.withoutEscapingSlashes, .sortedKeys])).base64EncodedData()
    }

    private static func deadTests(_ home: String, _ check: Check) {
        let project = home + "/Documents/game"
        let cache = project + "/node_modules/.vitest-cache"
        folder(project + "/.git")
        file(project + "/src/alive.ts")
        file(cache + "/" + hash(1), contents: footer(project + "/src/gone.ts"))
        file(cache + "/" + hash(2), contents: footer(project + "/src/alive.ts"))
        file(cache + "/" + hash(3), contents: Data("no footer here".utf8))
        file(cache + "/" + hash(4), contents: footer(project + "/.claude/worktrees/old/src/a.ts?v=12"))
        file(cache + "/" + hash(5), contents: footer("/Volumes/Backup/src/a.ts")); file(cache + "/" + hash(11), contents: footer("/opt/work/src/a.ts"))
        file(cache + "/" + hash(6), contents: footer("src/relative.ts"))
        file(cache + "/_metadata.json", contents: footer(project + "/src/gone.ts"))
        file(cache + "/" + hash(7), contents: footer(project + "/src/gone.ts"))
        link(cache + "/" + hash(7), home + "/second-name")
        // A footer far from the end of a large file still counts.
        file(cache + "/" + hash(8), contents: Data(repeating: 65, count: 30_000) + footer(project + "/src/removed.ts", imports: 600))

        check("tests: finds the project", ProjectLeftovers.projects(home: home) == [project], "")
        guard let item = Cleaner.deadTests(project: project), case .files(let batch) = item.work else { check("tests: finds compiled tests without a source", false, ""); return }
        let found = Set(batch.files.map(\.name))
        check("tests: finds exactly the ones whose source is gone", found == [hash(1), hash(4), hash(8)], found.sorted().joined(separator: " "))
        check("tests: are chosen to begin with and may be cleaned without asking", item.ticked && item.isDead, "")

        var older = TestSources(), ignored: Set<String> = []
        older.set(OpenFiles.realPath(cache) ?? cache, [hash(5): "/Volumes/Backup/src/a.ts"])
        let again = Cleaner.deadTests(project: project, sources: &older, seen: &ignored)
        check("tests: a source on another disk is never judged, remembered or not", again?.count == item.count, "\(again?.count ?? 0)")

        // The index: each file is opened once, and looking again needs none of them.
        func look() -> Set<String> {
            var sources = TestSources.load(home: home), seen: Set<String> = []
            let item = Cleaner.deadTests(project: project, sources: &sources, seen: &seen)
            sources.save(home: home)
            guard case .files(let batch)? = item?.work else { return [] }
            return Set(batch.files.map(\.name))
        }
        let index = TestSources.url(home: home).path
        check("index: the first look finds the same and remembers it", look() == found && exists(index), "")
        check("index: only you can read it", (try? fm.attributesOfItem(atPath: index)[.posixPermissions] as? Int) == 0o600, "")
        for n in 1...8 { chmod(cache + "/" + hash(n), 0) }
        check("index: a second look opens no file", look() == found, "")
        for n in 1...8 { chmod(cache + "/" + hash(n), 0o644) }
        file(cache + "/" + hash(9), contents: footer(project + "/src/new-and-gone.ts")); file(cache + "/" + hash(1)); try? fm.removeItem(atPath: cache + "/" + hash(4))
        check("index: new files are read, deleted ones forgotten", look() == [hash(1), hash(8), hash(9)] && !(try! String(contentsOfFile: index, encoding: .utf8)).contains(hash(4)), "\(look().sorted())")
        let live = (try! String(contentsOfFile: index, encoding: .utf8)).replacingOccurrences(of: "S\(project)/src/alive.ts\n", with: "S\(project)/src/lie.ts\n")
        try? live.write(toFile: index, atomically: true, encoding: .utf8)
        var lying = TestSources.load(home: home), seen: Set<String> = []
        if let wrong = Cleaner.deadTests(project: project, sources: &lying, seen: &seen), case .files(let batch) = wrong.work {
            let report = Cleaner.clean([wrong], home: home, log: false, pause: false)
            check("index: one that lies cannot delete a test that is still in use", batch.files.contains { $0.name == hash(2) } && exists(cache + "/" + hash(2)) && report.count == 2, "\(report.count) deleted")
        } else { check("index: the wrong entry is listed for the test", false, "") }
        try? fm.removeItem(atPath: index)
        for (n, source) in [(1, "/src/gone.ts"), (4, "/.claude/worktrees/old/src/a.ts?v=12"), (8, "/src/removed.ts")] { file(cache + "/" + hash(n), contents: footer(project + source)) }
        let long = footer(project + "/src/a b/é.ts", imports: 40)
        let marker = long.range(of: Data("vitestCache=".utf8))!
        check("tests: the quick reading and the full one agree", Cleaner.source(fromStartOf: long[marker.upperBound...]) == project + "/src/a b/é.ts"
              && Cleaner.source(fromFooter: long[marker.upperBound...]) == project + "/src/a b/é.ts", "")
        guard let item = Cleaner.deadTests(project: project) else { check("tests: finds them again", false, ""); return }

        // One source comes back between looking and cleaning.
        file(project + "/src/gone.ts")
        let report = Cleaner.clean([item], home: home, log: false, pause: false)
        check("tests: a source that came back keeps its test", exists(cache + "/" + hash(1)) && report.skipped == 1, "\(report.skipped)")
        check("tests: the others are deleted", report.count == 2 && !exists(cache + "/" + hash(4)) && !exists(cache + "/" + hash(8)), "\(report.count)")
        check("tests: everything else is untouched", [2, 3, 5, 6, 7, 11].allSatisfy { exists(cache + "/" + hash($0)) } && exists(cache + "/_metadata.json"), "")
        check("tests: nothing left to clean leaves no item", { try? fm.removeItem(atPath: project + "/node_modules"); return Cleaner.deadTests(project: project) == nil }(), "")
    }

    // MARK: replaced files

    private static func oldVersions(_ home: String, _ check: Check) {
        let project = home + "/Documents/game", cache = project + "/node_modules/.cache/cards"
        folder(project + "/.git")
        func card(_ name: String, _ seconds: TimeInterval, _ bytes: Int = 40_000) { file(cache + "/" + name, bytes); age(cache + "/" + name, seconds) }
        card("tokyo-aaaaaaaaaaaa1111.jpg", 9 * day); card("tokyo-bbbbbbbbbbbb2222.jpg", 3 * day); card("tokyo-cccccccccccc3333.jpg", hour)
        card("paris-aaaaaaaaaaaa1111.jpg", 90 * day)                                    // the only one
        card("rome-aaaaaaaaaaaa1111.jpg", 5 * hour); card("rome-bbbbbbbbbbbb2222.jpg", hour) // too recent
        card("oslo-aaaaaaaaaaaa1111.jpg", 9 * day); card("oslo-bbbbbbbbbbbb2222.jpg", hour, 200) // the new one looks cut short
        card("shot-20261201120000.jpg", 9 * day); card("shot-20261202120000.jpg", hour)   // dates, not hashes
        card("tokyo-dddddddddddd4444.png", 9 * day)                                      // another format
        card("chunk-aaaaaaaaaaaa1111.js", 9 * day); card("chunk-bbbbbbbbbbbb2222.js", hour) // two parts of a program
        card("clip-aaaaaaaaaaaa1111.mp4", 9 * day); card("clip-bbbbbbbbbbbb2222.mp4", hour) // takes long to make again
        card("lima-aaaaaaaaaaaa1111.jpg", 9 * day); card("lima-bbbbbbbbbbbb2222.jpg", 9 * day - 600) // two sizes, made in one go
        for n in 1...18 { card("city\(n)-aaaaaaaaaaaa1111.jpg", 9 * day); card("city\(n)-bbbbbbbbbbbb2222.jpg", 2 * hour) }
        check("versions: a few names with two files prove nothing", Cleaner.oldVersions(project: project, now: Date()).isEmpty, "")
        card("city19-aaaaaaaaaaaa1111.jpg", 9 * day); card("city19-bbbbbbbbbbbb2222.jpg", 2 * hour)
        let items = Cleaner.oldVersions(project: project, now: Date())
        guard items.count == 1, case .files(let batch) = items[0].work else { check("versions: finds replaced pictures", false, "\(items.count)"); return }
        let expected = (1...19).map { "city\($0)-aaaaaaaaaaaa1111.jpg" } + ["tokyo-aaaaaaaaaaaa1111.jpg", "tokyo-bbbbbbbbbbbb2222.jpg"]
        check("versions: finds exactly the replaced ones", batch.files.map(\.name).sorted() == expected.sorted(), batch.files.map(\.name).sorted().joined(separator: " "))
        // The newest disappears before cleaning, so the old ones are the only copies left.
        try? fm.moveItem(atPath: cache + "/tokyo-cccccccccccc3333.jpg", toPath: home + "/away.jpg")
        let first = Cleaner.clean(items, home: home, log: false, pause: false)
        check("versions: keeps old ones when the new one is gone", first.count == 19 && first.skipped == 2 && exists(cache + "/tokyo-aaaaaaaaaaaa1111.jpg") && !exists(cache + "/city1-aaaaaaaaaaaa1111.jpg")
              && exists(cache + "/city1-bbbbbbbbbbbb2222.jpg"), "\(first.count)")
        try? fm.moveItem(atPath: home + "/away.jpg", toPath: cache + "/tokyo-cccccccccccc3333.jpg")
        let report = Cleaner.clean(items, home: home, log: false, pause: false)
        check("versions: deletes the replaced ones", report.count == 2 && !exists(cache + "/tokyo-aaaaaaaaaaaa1111.jpg") && exists(cache + "/tokyo-cccccccccccc3333.jpg"), "\(report.count)")
        check("versions: a name without a hash has no versions", Cleaner.versionKey("a-123456789012.jpg") == nil && Cleaner.versionKey("photo-1.jpg") == nil
              && Cleaner.versionKey("abcdef123456.jpg") == nil && Cleaner.versionKey("x-abcdef123456") == nil && Cleaner.versionKey("x-abcdef123456.jpg") != nil, "")
    }

    // MARK: caches a tool fills again

    private static func caches(_ home: String, _ check: Check) {
        let holding = home + "/.fastmac/deleting"
        file(home + "/.npm/_cacache/content/a", 50_000); ageAll(home + "/.npm/_cacache", 20 * day)
        file(home + "/.npm/_npx/tool/index.js")
        file(home + "/Library/Caches/pip/http/a", 50_000); ageAll(home + "/Library/Caches/pip", 2 * day)
        file(home + "/Library/Caches/Homebrew/x.tar", 50_000)
        file(home + "/elsewhere/precious.txt"); ageAll(home + "/elsewhere", 30 * day)
        folder(home + "/.bun/install")
        try? fm.createSymbolicLink(atPath: home + "/.bun/install/cache", withDestinationPath: home + "/elsewhere")
        func item(_ id: String, uses: [OpenFiles.Use] = []) -> CleanItem? {
            Cleaner.cache(CacheRule.all.first { $0.id == id }!, home: home, uses: uses, now: Date())
        }
        check("caches: one unchanged for two weeks is chosen", item("npm")?.ticked == true && item("npm")?.blocked == nil && item("npm")?.detail.hasPrefix("Last changed 20 days ago.") == true, item("npm")?.detail ?? "")
        check("caches: one used this week is offered but not chosen", item("pip")?.ticked == false && item("pip")?.blocked == nil, item("pip")?.detail ?? "")
        check("caches: one written a moment ago is held back", item("homebrew")?.blocked == "It changed a moment ago", item("homebrew")?.blocked ?? "")
        file(home + "/Library/Developer/Xcode/iOS DeviceSupport/17.0/Symbols/a", 50_000); ageAll(home + "/Library/Developer/Xcode/iOS DeviceSupport", 300 * day)
        check("caches: what only comes back with an old device is never chosen by itself", item("device-support")?.ticked == false, item("device-support")?.detail ?? "")
        file(home + "/Library/Caches/pnpm/v11/metadata/registry/a.json", 50_000); file(home + "/Library/Caches/pnpm/dlx/tool/index.js", 50_000); ageAll(home + "/Library/Caches/pnpm", 40 * day)
        let details = item("pnpm").map { Cleaner.clean([$0], home: home, holding: holding, uses: [], log: false) }
        check("caches: pnpm loses its lists, not the programs beside them", details?.count == 1 && !exists(home + "/Library/Caches/pnpm/v11/metadata") && exists(home + "/Library/Caches/pnpm/dlx/tool/index.js"), details?.sentence ?? "")
        file(home + "/elsewhere/cargo/registry/crate", 50_000); linkFolder(home + "/.cargo", to: home + "/elsewhere/cargo")
        check("caches: a link in a cache's place, or on the way to it, is ignored", item("bun") == nil && item("cargo") == nil, "")
        check("caches: a tool that is not installed is left out", item("yarn") == nil, "")
        let inUse = [OpenFiles.Use(pid: 1, program: "node", path: (OpenFiles.realPath(home) ?? home) + "/.npm/_cacache/content/a")]
        check("caches: one a program has open is held back", item("npm", uses: inUse)?.blocked == "node is using it", item("npm", uses: inUse)?.blocked ?? "")

        guard let npm = item("npm") else { return }
        let busy = Cleaner.clean([npm], home: home, holding: holding, uses: inUse, log: false)
        check("caches: opened since the list was made, it stays", busy.count == 0 && exists(home + "/.npm/_cacache/content/a") && busy.refused.count == 1, busy.sentence)
        var seen: Int64 = 0
        let report = Cleaner.clean([npm], home: home, holding: holding, uses: [], log: false, progress: { seen += $0 })
        check("caches: deletes the cache and nothing beside it", report.count == 1 && !exists(home + "/.npm/_cacache") && exists(home + "/.npm/_npx/tool/index.js"), report.sentence)
        check("caches: reports what came back, and leaves nothing behind", report.bytes >= 50_000 && seen >= 50_000 && !exists(holding), "\(report.bytes) \(seen)")

        lock(home + "/Library/Caches/pip/http/a"); age(home + "/Library/Caches/pip/http", 2 * day)
        if let pip = item("pip") {
            let partly = Cleaner.clean([pip], home: home, holding: holding, uses: [], log: false)
            check("caches: what would not go is said, and not counted as freed", partly.bytes == 0 && partly.sentence.contains("1 item in there would not go"), partly.sentence)
            restore(holding); try? fm.removeItem(atPath: holding)
        } else { check("caches: pip is still listed", false, "") }

        // A list made by faulty code must not be able to take anything else along.
        let forged = CleanItem(id: "cache:npm", kind: .cache, title: "forged", detail: "", place: "", bytes: 1, count: 1, ticked: true,
                               work: .folders(targets([home + "/elsewhere"])))
        let trashForged = CleanItem(id: "trash", kind: .trash, title: "forged", detail: "", place: "", bytes: 1, count: 1, ticked: true,
                                    work: .folders(targets([home + "/elsewhere/precious.txt"])))
        _ = Cleaner.clean([forged, trashForged], home: home, holding: holding, uses: [], log: false)
        check("caches: accepts only the paths its own rules name", exists(home + "/elsewhere/precious.txt"), "")
        let risky = ["/.npm", "/.npm/_npx", "/Library", "/Library/Caches", "/Documents", "/.cargo", "/.gradle", "/.config", "/.ssh", "/.claude", "/.codex", "/.ollama"]
        check("caches: no rule names a folder that holds more than a cache", CacheRule.all.flatMap(\.paths).allSatisfy { !risky.contains($0) && $0.hasPrefix("/") && !$0.contains("..") }, "")
        check("caches: every rule has its own id and says what happens next", Set(CacheRule.all.map(\.id)).count == CacheRule.all.count && CacheRule.all.allSatisfy { $0.after.hasSuffix(".") }, "")
    }

    // MARK: browser profiles

    private static func profiles(_ base: String, _ check: Check) {
        let temporary = base + "/tmp", holding = base + "/holding"
        func profile(_ name: String) -> String {
            file(temporary + "/\(name)/Local State", 30_000); file(temporary + "/\(name)/Last Version", 20); ageAll(temporary + "/" + name, 2 * hour)
            return temporary + "/" + name
        }
        let idle = profile("run-x7Kq2P"), open = profile("run-b9Tz4W"), last = profile("run-T7bZ2m"), mine = profile("chrome-debug")
        file(temporary + "/my-notes/Default/notes.txt"); ageAll(temporary + "/my-notes", 2 * hour)
        let uses = [OpenFiles.Use(pid: 1, program: "Chrome", path: (OpenFiles.realPath(open) ?? open) + "/Local State")]
        func clean(_ item: CleanItem) -> Cleaner.Report { Cleaner.clean([item], temporary: [temporary], holding: holding, uses: uses, log: false) }
        let items = Cleaner.browserProfiles([temporary], uses: uses, now: Date())
        guard items.count == 2, case .profiles(let paths) = items[0].work, case .profiles(let hand) = items[1].work else { check("profiles: found", false, "\(items.count)"); return }
        check("profiles: finds the idle ones, not the one with open files", paths == [last, idle] && items[0].ticked && items[0].isDead, paths.joined(separator: " "))
        check("profiles: one with a name somebody picked is asked about by itself", hand == [mine] && !items[1].ticked && !items[1].isDead && items[1].detail.contains("sign-ins"), items[1].detail)
        let all = CleanItem(id: "profiles", kind: .browserProfiles, title: "3 browser profiles left by tests", detail: "", place: "", bytes: 1, count: 3, ticked: true, work: .profiles([idle, open, mine]))
        let report = clean(all)
        check("profiles: opened since the list was made, it stays", report.count == 1 && !exists(idle) && exists(open) && exists(temporary + "/my-notes/Default/notes.txt"), "")
        check("profiles: a hand-picked one never goes along with the others", exists(mine), "")
        check("profiles: says how many stayed, and leaves nothing half deleted", report.bytes >= 30_000 && report.sentence.contains("2 browser profiles stayed: in use again") && !exists(holding), report.sentence)
        let none = clean(all)
        check("profiles: says so when none could go", none.count == 0 && none.sentence.contains("in use again"), none.sentence)
        let asked = clean(items[1])
        check("profiles: goes when that was agreed to", asked.count == 1 && !exists(mine), asked.sentence)
    }

    // MARK: the whole list

    private static func whole(_ home: String, _ check: Check) {
        let project = home + "/Documents/game", temporary = home + "/tmp"
        folder(project + "/.git"); folder(temporary)
        for i in 0..<30 { file(project + "/node_modules/.vitest-cache/" + hash(i), contents: Data(repeating: 65, count: 20_000) + footer(project + "/gone-\(i).ts")) }
        file(home + "/.npm/_cacache/a", 400_000); ageAll(home + "/.npm/_cacache", 30 * day)
        file(home + "/Library/Caches/pip/a", 900_000); ageAll(home + "/Library/Caches/pip", day)
        file(home + "/.cache/hyperframes/tiny", 5_000)
        file(home + "/.Trash/old.zip", 700_000); file(home + "/.Trash/.DS_Store")
        file(home + "/Documents/thesis.txt", 500_000)
        // A second copy of the project that shares the first one's packages.
        folder(home + "/Documents/game-two/.git"); linkFolder(home + "/Documents/game-two/node_modules", to: project + "/node_modules")
        let items = Cleaner.look(home: home, temporary: [temporary], minimumBytes: 100_000, uses: [])
        check("list: dead files first and only once, then caches by size, the Trash last", items.map(\.id).map { $0.components(separatedBy: ":" + home)[0] }
              == ["tests", "cache:pip", "cache:npm", "trash"], items.map(\.id).joined(separator: " "))
        check("list: chosen are only what nothing needs", items.filter(\.ticked).map(\.kind) == [.testCache, .cache] && items.last?.count == 1, "")
        let report = Cleaner.clean(items.filter(\.ticked), home: home, temporary: [temporary], holding: home + "/.fastmac/deleting", uses: [], log: false, pause: false)
        check("list: cleaning the chosen ones leaves the rest", report.count == 31 && report.refused.isEmpty && exists(home + "/.Trash/old.zip")
              && exists(home + "/Library/Caches/pip/a") && exists(home + "/Documents/thesis.txt"), "\(report.count) \(report.sentence)")
        let trash = items.filter { $0.kind == .trash }
        let emptied = Cleaner.clean(trash, home: home, temporary: [temporary], holding: home + "/.fastmac/deleting", uses: [], log: false)
        check("list: emptying the Trash empties only the Trash", emptied.count == 1 && !exists(home + "/.Trash/old.zip") && exists(home + "/.Trash") && exists(home + "/Documents/thesis.txt"), "")
        check("list: a second look finds nothing chosen", Cleaner.look(home: home, temporary: [temporary], minimumBytes: 100_000, uses: []).filter(\.ticked).isEmpty, "")
        check("list: the sentence says what came back", Cleaner.Report(bytes: 3 << 30, count: 2).sentence == "Deleted 3.0 GiB." && Cleaner.Report().sentence.hasPrefix("Nothing was deleted"),
              Cleaner.Report(bytes: 3 << 30, count: 2).sentence)
    }
}
