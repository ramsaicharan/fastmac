import Foundation

/// Picking things and deleting them, from the question to the corrected map. Everything
/// happens in a throwaway home folder made for the purpose.
enum RemovalSelfCheck {
    private static let fm = FileManager.default

    static func run() -> [String] {
        var out: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
            out.append("\(ok ? "PASS" : "FAIL")  \(label)" + (ok || detail().isEmpty ? "" : " — \(detail())"))
        }
        let base = NSTemporaryDirectory() + "fastmac-removal-check-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: base) }
        guard (try? fm.createDirectory(atPath: base, withIntermediateDirectories: true)) != nil else { return ["FAIL  could not make a test folder"] }
        request(base, check)
        MainActor.assumeIsolated { flow(base + "/flow", check) }
        return out
    }

    private typealias Check = (String, Bool, @autoclosure () -> String) -> Void

    private static func file(_ path: String, _ bytes: Int = 8_192) {
        try? fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        fm.createFile(atPath: path, contents: Data(repeating: 7, count: bytes))
    }
    private static func exists(_ path: String) -> Bool { var st = stat(); return lstat(path, &st) == 0 }

    // MARK: what the sheet will ask about

    private static func request(_ home: String, _ check: Check) {
        let d = home + "/Documents/"
        file(d + "big/inner/data.bin", 400_000); file(d + "small.txt"); file(d + "one.bin"); file(d + "target.bin")
        link(d + "one.bin", d + "same.bin"); symlink(d + "target.bin", d + "pointer")
        let made = RemovalRequest.make([d + "small.txt", d + "big", d + "big/inner", d + "small.txt", d + "gone.txt", d + "one.bin", d + "pointer", home],
                                       copies: [d + "small.txt": d + "other.txt"], home: home)
        let names = made.targets.map { ($0.path as NSString).lastPathComponent }
        check("each thing is asked about once, largest first", names == ["big", "small.txt"], names.joined(separator: ", "))
        check("everything is measured now, not taken from an old scan", made.targets.last?.bytes == 8_192 && (made.targets.first?.bytes ?? 0) >= 400_000, "\(made.targets.first?.bytes ?? 0)")
        check("an extra copy remembers which one stays", made.targets.last?.copyOf == d + "other.txt" && made.targets.first?.copyOf == nil, "")
        check("the total is what the sheet adds up to", made.bytes == made.targets.reduce(0) { $0 + $1.bytes }, "")
        func why(_ name: String) -> String { made.refused.first { $0.name == name }?.why ?? "" }
        check("something already gone is named", why("gone.txt").contains("already gone"), why("gone.txt"))
        check("a file with a second name is left alone", why("one.bin").contains("another name"), why("one.bin"))
        check("a link is left alone", why("pointer").contains("link"), why("pointer"))
        check("a protected folder is left alone, but not what was picked inside it", why((home as NSString).lastPathComponent).contains("only what is inside"), "")
        check("nothing was touched by asking", exists(d + "big/inner/data.bin") && exists(d + "small.txt"), "")
        let none = RemovalRequest.make([d + "gone.txt"], home: home)
        check("a request can come out empty", none.targets.isEmpty && none.refused.count == 1, "")
        check("a request that may only go to the Trash says why", RemovalRequest.make([d + "small.txt"], trashOnly: "because", home: home).trashOnly == "because", "")
        // What a delete would refuse is said while there still is a choice.
        file(d + "work/client/app/site/.hg/x"); file(d + "keys/id_rsa"); file(d + "locked.txt"); lchflags(d + "locked.txt", UInt32(UF_IMMUTABLE))
        let one = RemovalRequest.make([d + "work"], home: home), some = RemovalRequest.make([d + "work", d + "small.txt"], home: home)
        let two = RemovalRequest.make([d + "work", d + "keys", d + "small.txt"], home: home), all = RemovalRequest.make([d + "work", d + "keys"], home: home)
        check("a folder with a project in it can only go to the Trash, and the sheet says so",
              one.trashOnly == "This can only go to the Trash: “site” inside it is a project with its history.", one.trashOnly ?? "")
        check("with others it is named", some.trashOnly == "“work” can only go to the Trash. Leave it out to delete the rest right away." && some.reasons.keys.sorted() == [d + "work"], some.trashOnly ?? "")
        check("several are counted, each with its own reason", two.trashOnly?.hasPrefix("2 of these can only go") == true && all.trashOnly == "These can only go to the Trash."
              && two.reasons[d + "keys"]?.contains("keys or sign-ins") == true && two.reasons[d + "small.txt"] == nil, two.trashOnly ?? "")
        check("ordinary things can be deleted right away", RemovalRequest.make([d + "small.txt", d + "big"], home: home).trashOnly == nil, "")
        let locked = RemovalRequest.make([d + "locked.txt"], home: home)
        check("something locked is not asked about", locked.targets.isEmpty && locked.refused.first?.why.contains("locked") == true, locked.refused.first?.why ?? "")
        lchflags(d + "locked.txt", 0)
        try? fm.removeItem(atPath: d)
    }

    // MARK: the answer, and what the window shows afterwards

    @MainActor private static func flow(_ home: String, _ check: Check) {
        let d = home + "/Documents/", holding = home + "/holding", bin = home + "/bin"
        file(d + "a/one.bin", 40_000); file(d + "a/two.bin", 40_000); file(d + "b/three.bin", 40_000); file(d + "c/four.bin", 40_000)
        try? fm.createDirectory(atPath: bin, withIntermediateDirectories: true)
        final class Main: @unchecked Sendable { var used = false }
        let main = Main()
        let store = AppStore(removal: RemovalEngine(
            delete: {
                if Thread.isMainThread { main.used = true }
                let outcome = Remover.deleteForGood($0, home: home, holding: holding, log: false)
                // Locked after the check, so it cannot go once it is held.
                for slot in outcome.held { lchflags(slot + "/stuck/locked.txt", UInt32(UF_IMMUTABLE)) }
                return outcome
            },
            trash: { Remover.moveToTrash($0, home: home, trash: { try fm.moveItem(atPath: $0.path, toPath: bin + "/" + $0.lastPathComponent) }, log: false) },
            free: { usleep(100_000); return 5 << 30 }))         // slow, as on a busy Mac

        // A map of the folder, the way a scan leaves it.
        let root = FSNode(name: "Documents", path: home + "/Documents", isDir: true)
        root.children = ["a", "b", "c"].map { name in
            let node = FSNode(name: name, path: d + name, isDir: true)
            node.parent = root; node.size = 40_960; node.logical = 40_960; node.files = name == "a" ? 2 : 1
            if name == "a" { node.size *= 2; node.logical *= 2 }
            return node
        }
        root.size = root.children.reduce(0) { $0 + $1.size }; root.logical = root.size; root.files = 4; root.dirs = 3
        store.result = ScanResult(root: root, bytes: root.size, files: 4, dirs: 3, errors: 0, elapsed: 0,
                                  bigFiles: [BigFile(path: d + "a/one.bin", size: 40_960, mtime: 0), BigFile(path: d + "c/four.bin", size: 40_960, mtime: 0)],
                                  bySize: [40_000: [d + "a/one.bin", d + "c/four.bin"]])
        store.current = root.children[0]; store.picks = [d + "a": 81_920]
        func wait() { let end = Date().addingTimeInterval(8); while store.removing != nil, Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }

        let first = RemovalRequest.make([d + "a"], home: home)
        store.removal = first
        store.remove(first, forGood: true)
        check("answering closes the sheet and shows progress at once", store.removal == nil && store.removing?.count == 1, "")
        store.remove(RemovalRequest.make([d + "b"], home: home), forGood: true)
        check("a second removal waits its turn", store.removing?.count == 1 && exists(d + "b"), "")
        wait()
        check("a deleted folder is gone, and so is everything held", !exists(d + "a") && ((try? fm.contentsOfDirectory(atPath: holding)) ?? []).isEmpty, "")
        check("the window stays free while files go", !main.used, "")
        check("the map's totals follow", store.result?.bytes == 81_920 && store.result?.files == 2 && root.children.map(\.name) == ["b", "c"], "\(store.result?.bytes ?? 0)")
        check("the view steps out of a folder that is gone", store.current === root, "")
        check("lists made from the scan follow too", store.result?.bigFiles.map(\.path) == [d + "c/four.bin"] && store.result?.bySize.isEmpty == true, "")
        check("nothing stays picked", store.picks.isEmpty, "")
        check("the result says what was freed", store.removalOutcome?.hasPrefix("Deleted “a”") == true && store.removalOutcome?.contains("free now") == true, store.removalOutcome ?? "")

        let second = RemovalRequest.make([d + "b", d + "c"], home: home)
        try? fm.removeItem(atPath: d + "c"); file(d + "c/new.bin")          // replaced after the sheet was shown
        store.remove(second, forGood: false); wait()
        check("the Trash keeps the thing whole", exists(bin + "/b/three.bin") && !exists(d + "b"), "")
        check("something replaced meanwhile is left alone and named", exists(d + "c/new.bin") && store.removalOutcome?.contains("“c” stayed") == true, store.removalOutcome ?? "")
        check("the Trash is not called freed space", store.removalOutcome?.contains("Empty it to free") == true, store.removalOutcome ?? "")

        // The only folder in its parent: stepping out must still work when nothing is left there.
        file(d + "solo/only/x.bin")
        let solo = FSNode(name: "solo", path: d + "solo", isDir: true), only = FSNode(name: "only", path: d + "solo/only", isDir: true)
        solo.parent = root; only.parent = solo; solo.children = [only]; root.children.append(solo)
        store.open(solo); store.open(only)
        store.current = only
        store.remove(RemovalRequest.make([only.path], home: home), forGood: true); wait()
        check("stepping out works from a folder's only child", store.current === solo && store.crumbs.last === solo && !exists(only.path), "")

        file(d + "stuck/locked.txt", 40_000); file(d + "stuck/free.txt", 40_000)
        store.remove(RemovalRequest.make([d + "stuck"], home: home), forGood: true); wait()
        check("what would not go is said and not counted", store.removalOutcome?.contains("1 item in there would not go") == true
              && store.removalOutcome?.hasPrefix("Deleted “stuck”, \(fmt(40_960))") == true, store.removalOutcome ?? "")
        for item in fm.enumerator(atPath: holding)?.allObjects as? [String] ?? [] { lchflags(holding + "/" + item, 0) }

        file(d + "work/.git/HEAD"); file(d + "work/code.txt")
        let parent = RemovalRequest(targets: [Remover.Target(d + "work", bytes: 1)].compactMap { $0 })
        store.remove(parent, forGood: true); wait()
        check("a git project is never deleted for good", exists(d + "work/.git/HEAD") && exists(d + "work/code.txt"), store.removalOutcome ?? "")
    }
}
