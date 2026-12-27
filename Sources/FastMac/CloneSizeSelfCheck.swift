import Foundation

/// APFS clones share blocks, so `st_blocks` makes every copy look full-size while deleting
/// one frees almost nothing. These checks build real clones in a temp folder and pin that
/// the "would free" figure ignores shared blocks, an ordinary copy keeps its full size,
/// and the scan still accounts for every byte while labelling the shared part.
enum CloneSizeSelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ label: String) { out.append("\(ok ? "PASS" : "FAIL") clone size: \(label)") }

        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "fastmac-clonecheck-\(UUID().uuidString)"
        guard (try? fm.createDirectory(atPath: root, withIntermediateDirectories: true)) != nil else {
            return ["FAIL clone size: could not create a temp folder"]
        }
        defer { try? fm.removeItem(atPath: root) }

        let mib: Int64 = 1 << 20
        let original = root + "/original.bin"
        let clone = root + "/clone.bin"
        let copy = root + "/copy.bin"
        let small = root + "/small.bin"
        let smallClone = root + "/small-clone.bin"

        // Random bytes: APFS must not be able to compress or sparsify them away.
        var bytes = [UInt8](repeating: 0, count: Int(8 * mib))
        for i in bytes.indices { bytes[i] = UInt8.random(in: 0...255) }
        fm.createFile(atPath: original, contents: Data(bytes))
        fm.createFile(atPath: small, contents: Data(bytes[0..<Int(2 * mib)]))
        // An ordinary copy with its own blocks. Not FileManager.copyItem: on APFS that clones.
        fm.createFile(atPath: copy, contents: Data(bytes))

        guard clonefile(original, clone, 0) == 0 else {
            check(true, "volume cannot clone files here, checks skipped")
            return out
        }
        _ = clonefile(small, smallClone, 0)

        func allocated(_ p: String) -> Int64 {
            var st = stat(); return lstat(p, &st) == 0 ? Int64(st.st_blocks) * 512 : 0
        }
        let full = allocated(original)
        check(full >= 8 * mib, "the test file really occupies 8 MiB")
        check(allocated(clone) == full, "du-style size counts a clone in full (the blind spot)")

        // Private size of each file.
        let cloneOwned = CloneSize.privateBytes(path: clone) ?? -1
        let originalOwned = CloneSize.privateBytes(path: original) ?? -1
        let copyOwned = CloneSize.privateBytes(path: copy) ?? -1
        check(cloneOwned >= 0 && cloneOwned < full / 20, "a clone owns about nothing")
        check(originalOwned >= 0 && originalOwned < full / 20, "so does the original while a clone shares it")
        check(copyOwned >= full * 95 / 100, "an ordinary copy owns its full size")
        check(CloneSize.reclaimable(allocated: full, name: clone) < full / 20, "reclaimable ignores shared blocks")
        check(CloneSize.reclaimable(allocated: full, name: copy) >= full * 95 / 100, "reclaimable keeps an ordinary copy")
        check(CloneSize.reclaimable(allocated: full, name: root + "/missing") == full,
              "an unreadable file falls back to its allocated size")
        check(CloneSize.privateBytes(path: root + "/missing") == nil, "a missing file reports no private size")
        check(CloneSize.reclaimable(allocated: allocated(smallClone), name: smallClone)
              == allocated(smallClone), "files under 4 MiB are not asked and keep allocated size")

        // Folder totals: sizeOf is what a delete frees, allocatedSizeOf counts every block.
        let cloneOnly = root + "/clone-only"
        try? fm.createDirectory(atPath: cloneOnly, withIntermediateDirectories: true)
        _ = clonefile(original, cloneOnly + "/c.bin", 0)
        check(Analysis.sizeOf(cloneOnly) < full / 20, "a folder holding only a clone would free about nothing")
        check(Analysis.allocatedSizeOf(cloneOnly) == full, "allocatedSizeOf reports the shared blocks too")
        check(Analysis.sizeOf(copy) >= full * 95 / 100 && Analysis.sizeOf(clone) < full / 20,
              "sizeOf on a single file follows its private size")

        let whole = Analysis.sizeOf(root)
        let allocatedWhole = Analysis.allocatedSizeOf(root)
        // The 2 MiB files sit under the 4 MiB cutoff and keep their allocated size.
        let smalls = allocated(small) + allocated(smallClone)
        check(whole >= full * 95 / 100 + smalls && whole < full * 105 / 100 + smalls,
              "a folder of original + clone + copy frees about one copy, not three")
        check(allocatedWhole >= 3 * full, "while its allocated total still counts all three")

        // Scan: totals still account for every byte; the shared part is labelled.
        let scanned = Scanner(progress: ScanProgress()).scan(root: root)
        let node = scanned.root
        check(node.size == allocatedWhole,
              "the scan keeps allocated totals")
        check(node.shared >= 2 * full * 95 / 100 && node.shared <= node.size,
              "the scan labels the bytes shared with clones")
        check(node.shared <= node.size - full * 95 / 100,
              "an ordinary copy is not labelled shared")

        // Extra copies: two that share their space are nothing to gain, whatever Finder shows.
        let size = Int64(bytes.count)
        check(Analysis.duplicates(bySize: [size: [original, clone]]).isEmpty, "copies that share their space are not offered as duplicates")
        let second = root + "/clone copy.bin"
        fm.createFile(atPath: second, contents: Data(bytes))
        let real = Analysis.duplicates(bySize: [size: [second, original, clone]])
        check(real.count == 1 && real[0].paths == [clone, original, second] && real[0].wasted >= full * 95 / 100 && real[0].wasted < full * 105 / 100,
              "an ordinary copy is, with what it frees, and a clone beside it adds nothing")
        try? fm.removeItem(atPath: second)
        try? Data([1]).write(to: URL(fileURLWithPath: root + "/short.bin"))
        check(Analysis.duplicates(bySize: [size: [copy, root + "/short.bin"]]).isEmpty, "a file that is another size by now is left out")

        // Delete the clone: the original is the only owner again and reports full size.
        try? fm.removeItem(atPath: clone)
        try? fm.removeItem(atPath: cloneOnly)
        let after = CloneSize.privateBytes(path: original) ?? -1
        check(after >= full * 95 / 100, "after the clone is deleted the original owns its blocks again")
        return out
    }
}
