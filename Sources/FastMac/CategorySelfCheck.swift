import Foundation

/// The "check first" findings, tested on made-up folders only. Reading this Mac's real
/// folders here made the result depend on whatever happened to be on the disk that day.
enum CategorySelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ label: String, _ ok: @autoclosure () -> Bool) { out.append("\(ok() ? "PASS" : "FAIL")  \(label)") }
        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "fastmac-categories-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: root) }
        func folder(_ path: String) { try? fm.createDirectory(atPath: root + path, withIntermediateDirectories: true) }
        func file(_ path: String, bytes: Int = 16) {
            folder((path as NSString).deletingLastPathComponent)
            fm.createFile(atPath: root + path, contents: Data(repeating: 7, count: bytes))
        }
        func age(_ path: String, days: Double) {
            try? fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: root + path)
        }

        // Folders macOS will not open are reported, not shown as empty.
        check("a missing folder reads as missing", Categories.readStatus("/no/such/path/\(UUID())") == .missing)
        folder("/locked"); try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root + "/locked")
        check("a folder that cannot be opened reads as denied", Categories.readStatus(root + "/locked") == .denied)
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root + "/locked")

        // Installers: the whole name has to match, and a zip is never one.
        let same = Categories.installerMatches
        check("a versioned installer matches its app", same("Google Chrome", "Google Chrome-131.0.6778.109 (1).dmg"))
        check("a platform suffix is ignored", same("Docker", "Docker-mac-arm64.dmg") && same("Figma", "figma_installer.dmg"))
        check("part of a name is not a match", !same("Google Chrome", "Chrome.dmg") && !same("Notes", "Note.dmg") && !same("Photos", "family photos 2019.dmg"))
        file("/Downloads/Figma.dmg", bytes: 8_192); file("/Downloads/Figma.zip", bytes: 8_192); file("/Downloads/Other.pkg", bytes: 8_192)
        let installers = Categories.oldInstallers(folder: root + "/Downloads", installed: ["Figma"], minimumBytes: 1).findings
        check("zips are never listed as installers", Set(installers.map(\.title)) == ["Figma.dmg", "Other.pkg"])
        check("an installer says whether its app is there",
              installers.first { $0.title == "Figma.dmg" }?.detail.contains("Figma is installed") == true
              && installers.first { $0.title == "Other.pkg" }?.detail.contains("No installed app") == true)

        // Old projects: judged by the project's own files, not the dependency folder's date.
        func text(_ path: String, _ text: String, days: Double) {
            folder((path as NSString).deletingLastPathComponent)
            fm.createFile(atPath: root + path, contents: Data(text.utf8)); age(path, days: days)
        }
        func project(_ name: String, output: String, manifest: String?, editedDaysAgo: Double, ignores: String? = nil) {
            if let ignores { text("/code/\(name)/.git/HEAD", "ref", days: editedDaysAgo); text("/code/\(name)/.gitignore", ignores, days: editedDaysAgo) }
            file("/code/\(name)/\(output)/pad.bin", bytes: 64_000)
            file("/code/\(name)/src/main.js"); age("/code/\(name)/src/main.js", days: editedDaysAgo); age("/code/\(name)/src", days: editedDaysAgo)
            if let manifest { file("/code/\(name)/\(manifest)"); age("/code/\(name)/\(manifest)", days: editedDaysAgo) }
            age("/code/\(name)/\(output)", days: 200)
        }
        project("old-site", output: "node_modules", manifest: "package.json", editedDaysAgo: 120)
        file("/code/old-site/node_modules/pkg/node_modules/pad.bin", bytes: 64_000); age("/code/old-site/node_modules", days: 200)
        project("daily", output: "node_modules", manifest: "package.json", editedDaysAgo: 1)
        project("house-plans", output: "build", manifest: nil, editedDaysAgo: 400)
        project("rusty", output: "target", manifest: "Cargo.toml", editedDaysAgo: 100)
        text("/code/rusty/target/CACHEDIR.TAG", "Signature: 8a477f597d28d172789f06886806bc55", days: 100)
        project("committed", output: "dist", manifest: "package.json", editedDaysAgo: 300, ignores: "dist/\n"); file("/code/committed/.git/index")
        // "build", "dist" and "target" can also be somebody's own work.
        project("ignored", output: "build", manifest: "package.json", editedDaysAgo: 300, ignores: "# output\n/build\n")
        project("no-git", output: "build", manifest: "package.json", editedDaysAgo: 300)
        project("own-scripts", output: "build", manifest: "package.json", editedDaysAgo: 300, ignores: "node_modules\n*.log\n")
        project("taken-back", output: "dist", manifest: "package.json", editedDaysAgo: 300, ignores: "dist/*\n!dist/keep.js\n")
        project("mono", output: "docs", manifest: nil, editedDaysAgo: 300, ignores: "dist\n/build\n")
        for output in ["dist", "build"] {
            file("/code/mono/packages/app/\(output)/pad.bin", bytes: 64_000); text("/code/mono/packages/app/package.json", "{}", days: 300)
            age("/code/mono/packages/app/\(output)/pad.bin", days: 300); age("/code/mono/packages/app/\(output)", days: 300)
        }
        project("busy-scripts", output: "node_modules", manifest: "package.json", editedDaysAgo: 300)
        file("/code/busy-scripts/build/release.sh"); age("/code/busy-scripts/build", days: 300)
        file("/code/plain/venv/readme.txt", bytes: 64_000)
        let stale = Categories.staleBuildOutput(root: root + "/code", minimumBytes: 1)
        let names = Set(stale.findings.map(\.title))
        check("packages of an untouched project are listed once", stale.findings.filter { $0.title == "old-site" }.first?.paths == [root + "/code/old-site/node_modules"])
        check("a project edited yesterday is left out, however old its packages look", !names.contains("daily"))
        check("a folder that is only called build is left alone", !names.contains("house-plans"))
        check("Cargo’s own mark, or a line in .gitignore, makes it build output", names.contains("rusty") && names.contains("ignored"))
        check("without git, nobody said the folder can be made again", !names.contains("no-git"))
        check("a folder of scripts that git keeps is not build output", !names.contains("own-scripts"))
        check("a folder git keeps in part is left alone", !names.contains("taken-back"))
        check("in a larger repository its .gitignore counts, and “/build” only means the top one",
              stale.findings.first { $0.title == "app" }?.paths == [root + "/code/mono/packages/app/dist"])
        check("work on a project’s own build scripts is work on the project", !names.contains("busy-scripts"))
        check("a recent commit counts as work on the project", !names.contains("committed"))
        check("a folder called venv is only listed when it is one", !names.contains("plain"))

        // Virtual machine disks.
        file("/vm/disk.raw"); file("/vm/a/b/nested.qcow2"); file("/vm/notes.txt")
        var disks: [String] = []
        Categories.findExtensions(in: root + "/vm", exts: ["raw", "qcow2"], into: &disks, depth: 5)
        check("virtual machine disks are found below the first level, and nothing else is",
              Set(disks) == [root + "/vm/disk.raw", root + "/vm/a/b/nested.qcow2"])
        check("a sparse disk says what it really uses", Categories.sparseDescription(logical: 10 << 30, allocated: 1 << 30).contains(fmt(1 << 30)))
        check("a finding keeps the larger size only when it differs",
              CategoryFinding(id: "a", title: "", detail: "", paths: [], size: 100, logicalSize: 100).logicalSize == nil
              && CategoryFinding(id: "b", title: "", detail: "", paths: [], size: 100, logicalSize: 1_000).logicalSize == 1_000)

        // Phone backups are found and named by the review list, so nothing else may claim them.
        check("developer data lists only what does not come back by itself",
              Categories.devDataDefs.allSatisfy { !$0.cost.isEmpty && !CacheRule.all.flatMap(\.paths).contains(where: $0.relPaths.contains) })
        check("every analyzer has its own id", Set(Categories.analyzers.map(\.id)).count == Categories.analyzers.count)
        return out
    }
}
