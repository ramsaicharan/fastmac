import Foundation
import Darwin

/// One entry of a folder, with what `stat` would say about it.
struct FolderEntry {
    enum Kind { case file, folder, link, other }
    var name: String
    var kind: Kind
    /// Bytes on disk (`st_blocks`), and the length Finder shows (`st_size`).
    var allocated: Int64
    var logical: Int64
    var modified: time_t
    var links: UInt32
    var fileID: UInt64
    var flags: UInt32

    /// Locked in Finder or by macOS: it cannot be moved, changed or deleted until unlocked.
    var isLocked: Bool { FolderEntry.isLocked(flags) }
    static func isLocked(_ flags: UInt32) -> Bool {
        flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED | SF_NOUNLINK) != 0
    }
}

/// Lists a folder together with its entries' sizes.
///
/// The usual way asks macOS once for the names and then once more for every single file.
/// `getattrlistbulk` returns both, a few hundred files per call, which cut a scan of this
/// developer's home folder by about a third. Anything it cannot read that way falls back to
/// the usual way, and `--reader-check` holds the two to the same answers.
enum FolderReader {
    static let bufferSize = 256 * 1024
    /// Only for `--bench <path> stat`, which measures what the quick way saves.
    static var usesTheUsualWay = false

    /// Scratch memory for one thread. Allocate once and reuse it for a whole walk.
    final class Scratch {
        let memory = UnsafeMutableRawPointer.allocate(byteCount: FolderReader.bufferSize, alignment: 16)
        deinit { memory.deallocate() }
    }

    /// Opens a folder without following a link in its place. Returns -1 with `errno` set.
    static func open(_ path: String) -> Int32 {
        Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    /// Calls `body` for each entry until it returns false. `fd` stays open and is the
    /// caller's to close. Returns false when the folder could not be read to the end.
    @discardableResult
    static func forEach(fd: Int32, scratch: Scratch, _ body: (FolderEntry) -> Bool) -> Bool {
        if usesTheUsualWay { return forEachByStat(fd: fd, body) }
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        wanted.fileattr = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE) | attrgroup_t(ATTR_FILE_DATALENGTH)
        let buffer = scratch.memory
        var first = true
        while true {
            let count = getattrlistbulk(fd, &wanted, buffer, bufferSize, 0)
            if count == 0 { return true }
            if count < 0 {
                if errno == EINTR { continue }
                // Nothing was handed out yet, so starting over the slow way repeats nothing.
                return first ? forEachByStat(fd: fd, body) : false
            }
            first = false
            var entry = buffer
            for _ in 0..<count {
                let next = entry + Int(entry.loadUnaligned(as: UInt32.self))
                if let parsed = parse(entry, fd: fd), !body(parsed) { return true }
                entry = next
            }
        }
    }

    /// Fields arrive packed, in a fixed order, and only those the file system filled in.
    private static func parse(_ start: UnsafeMutableRawPointer, fd: Int32) -> FolderEntry? {
        var at = start + 4
        let got = at.loadUnaligned(as: attribute_set_t.self)
        at += MemoryLayout<attribute_set_t>.size
        func has(_ bit: Int32) -> Bool { got.commonattr & attrgroup_t(bit) != 0 }
        func hasFile(_ bit: Int32) -> Bool { got.fileattr & attrgroup_t(bit) != 0 }
        var failed = false
        if got.commonattr & attrgroup_t(ATTR_CMN_ERROR) != 0 { failed = at.loadUnaligned(as: UInt32.self) != 0; at += 4 }
        guard has(ATTR_CMN_NAME) else { return nil }
        let reference = at.loadUnaligned(as: attrreference_t.self)
        let name = String(cString: (at + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
        at += MemoryLayout<attrreference_t>.size
        if failed { return byStat(name, fd: fd) }
        guard has(ATTR_CMN_OBJTYPE) else { return byStat(name, fd: fd) }
        let type = at.loadUnaligned(as: fsobj_type_t.self); at += MemoryLayout<fsobj_type_t>.size
        var modified = timespec()
        if has(ATTR_CMN_MODTIME) { modified = at.loadUnaligned(as: timespec.self); at += MemoryLayout<timespec>.size }
        var flags: UInt32 = 0
        if has(ATTR_CMN_FLAGS) { flags = at.loadUnaligned(as: UInt32.self); at += 4 }
        var fileID: UInt64 = 0
        if has(ATTR_CMN_FILEID) { fileID = at.loadUnaligned(as: UInt64.self); at += 8 }
        let kind: FolderEntry.Kind
        switch type {
        case UInt32(VREG.rawValue): kind = .file
        case UInt32(VDIR.rawValue): kind = .folder
        case UInt32(VLNK.rawValue): kind = .link
        default: kind = .other
        }
        guard kind == .file else {
            // Sizes of links and devices are not file attributes; nobody sums them.
            return FolderEntry(name: name, kind: kind, allocated: 0, logical: 0, modified: modified.tv_sec, links: 1, fileID: fileID, flags: flags)
        }
        guard hasFile(ATTR_FILE_LINKCOUNT), hasFile(ATTR_FILE_ALLOCSIZE), hasFile(ATTR_FILE_DATALENGTH) else { return byStat(name, fd: fd) }
        let links = at.loadUnaligned(as: UInt32.self); at += 4
        let allocated = at.loadUnaligned(as: off_t.self); at += 8
        let logical = at.loadUnaligned(as: off_t.self)
        return FolderEntry(name: name, kind: .file, allocated: allocated, logical: logical, modified: modified.tv_sec, links: links, fileID: fileID, flags: flags)
    }

    private static func byStat(_ name: String, fd: Int32) -> FolderEntry? {
        var st = stat()
        guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        let kind: FolderEntry.Kind
        switch st.st_mode & S_IFMT {
        case S_IFREG: kind = .file
        case S_IFDIR: kind = .folder
        case S_IFLNK: kind = .link
        default: kind = .other
        }
        return FolderEntry(name: name, kind: kind, allocated: kind == .file ? Int64(st.st_blocks) * 512 : 0,
                           logical: kind == .file ? Int64(st.st_size) : 0, modified: st.st_mtimespec.tv_sec,
                           links: UInt32(st.st_nlink), fileID: st.st_ino, flags: st.st_flags)
    }

    /// The usual way: names first, then one question per entry.
    static func forEachByStat(fd: Int32, _ body: (FolderEntry) -> Bool) -> Bool {
        // fdopendir takes ownership of what it is given, so hand it a duplicate.
        let copy = dup(fd)
        guard copy >= 0, let dir = fdopendir(copy) else { if copy >= 0 { close(copy) }; return false }
        rewinddir(dir)
        defer { closedir(dir) }
        while let raw = readdir(dir) {
            var bytes = raw.pointee.d_name
            let name = withUnsafePointer(to: &bytes) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(raw.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if let entry = byStat(name, fd: fd), !body(entry) { return true }
        }
        return true
    }
}

/// The fast reader must agree with `stat` exactly: every size FastMac shows, and every
/// decision about what is worth deleting, rests on it.
enum FolderReaderSelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") { out.append("\(ok ? "PASS" : "FAIL")  folder reader: \(label)\(detail.isEmpty ? "" : " (\(detail))")") }
        let fm = FileManager.default
        let root = NSTemporaryDirectory() + "fastmac-reader-\(UUID().uuidString)"
        defer { chflags(root + "/locked.txt", 0); try? fm.removeItem(atPath: root) }
        try? fm.createDirectory(atPath: root + "/sub folder", withIntermediateDirectories: true)
        for i in 0..<1_500 { fm.createFile(atPath: root + "/file-\(i).txt", contents: Data(repeating: 1, count: i * 37 % 9_000)) }
        fm.createFile(atPath: root + "/ünïcode 📁 name.txt", contents: Data(repeating: 1, count: 5_000))
        fm.createFile(atPath: root + "/" + String(repeating: "n", count: 250), contents: Data(repeating: 1, count: 10))
        try? fm.createSymbolicLink(atPath: root + "/link", withDestinationPath: "/etc/hosts")
        try? fm.linkItem(atPath: root + "/file-7.txt", toPath: root + "/hard-link.txt")
        mkfifo(root + "/pipe", 0o600)
        let sparse = open(root + "/sparse.img", O_CREAT | O_RDWR, 0o600)
        if sparse >= 0 { ftruncate(sparse, 40 << 20); close(sparse) }
        let extra = root + "/with-attributes.txt"
        fm.createFile(atPath: extra, contents: Data(repeating: 1, count: 20))
        let resource = [UInt8](repeating: 3, count: 70_000)
        setxattr(extra, "com.apple.ResourceFork", resource, resource.count, 0, 0)
        fm.createFile(atPath: root + "/locked.txt", contents: Data(repeating: 1, count: 20))
        chflags(root + "/locked.txt", UInt32(UF_IMMUTABLE))

        func read(_ path: String, fast: Bool) -> [String: FolderEntry] {
            let fd = FolderReader.open(path)
            guard fd >= 0 else { return [:] }
            defer { close(fd) }
            var found: [String: FolderEntry] = [:]
            let body: (FolderEntry) -> Bool = { found[$0.name] = $0; return true }
            if fast { FolderReader.forEach(fd: fd, scratch: FolderReader.Scratch(), body) } else { _ = FolderReader.forEachByStat(fd: fd, body) }
            return found
        }
        func differences(_ path: String) -> [String] {
            let a = read(path, fast: true), b = read(path, fast: false)
            return Set(a.keys).union(b.keys).filter { name in
                guard let x = a[name], let y = b[name] else { return true }
                return x.kind != y.kind || x.allocated != y.allocated || x.logical != y.logical || x.modified != y.modified
                    || x.fileID != y.fileID || x.flags != y.flags || (x.kind == .file && x.links != y.links)
            }.sorted()
        }
        let made = read(root, fast: true)
        check("finds every entry across many calls", made.count == 1_509, "\(made.count)")
        check("agrees with stat on every made-up entry", differences(root).isEmpty, differences(root).prefix(4).joined(separator: ", "))
        check("a sparse file counts what it uses, not its length", made["sparse.img"].map { $0.logical == 40 << 20 && $0.allocated < 1 << 20 } == true)
        check("a second name for a file is counted as one", made["hard-link.txt"]?.links == 2)
        check("a locked file is seen as locked, and only that one", made.values.filter(\.isLocked).map(\.name) == ["locked.txt"])
        check("a link is never followed", made["link"]?.kind == .link && FolderReader.open(root + "/link") < 0)
        // Real folders with every kind of oddity macOS has. Files may change while reading,
        // so a difference has to survive a second look.
        for path in ["/Applications", "/usr/bin", "/System/Library/CoreServices", "/Library", NSHomeDirectory() + "/Library/Preferences"] {
            let again = differences(path).isEmpty ? [] : differences(path)
            check("agrees with stat in \(path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))", again.isEmpty, again.prefix(3).joined(separator: ", "))
        }
        return out
    }
}
