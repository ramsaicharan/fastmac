import Darwin
import Foundation

/// The one place that removes things from this Mac.
///
/// Deleting for good happens in two steps. First the item is moved, in one instant, into a
/// holding folder on the same disk: it is gone from where it was, and nothing can be left
/// half-deleted in place. Then the holding folder is emptied in the background. If FastMac
/// quits before that is finished, it carries on the next time it starts.
enum Remover {
    /// What an item was when the person agreed to delete it.
    struct Target: Equatable {
        let path: String
        let real: String
        let device: Int32
        let inode: UInt64
        let isFolder: Bool
        /// Nobody can move or delete it until it is unlocked.
        let isLocked: Bool
        var bytes: Int64
        /// For an extra copy of a file: the copy that stays.
        var copyOf: String?

        /// nil for something missing, a link, or not this user's own.
        init?(_ path: String, bytes: Int64 = 0, copyOf: String? = nil, anyOwner: Bool = false) {
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT != S_IFLNK, anyOwner || st.st_uid == getuid(),
                  let real = OpenFiles.realPath(path) else { return nil }
            self.path = path
            self.real = real
            device = st.st_dev
            inode = st.st_ino
            isFolder = st.st_mode & S_IFMT == S_IFDIR
            isLocked = FolderEntry.isLocked(st.st_flags)
            self.bytes = bytes
            self.copyOf = copyOf
        }

        /// The same item, in the same place, reached the same way.
        var unchanged: Bool {
            guard let now = Target(path, anyOwner: true) else { return false }
            return now.real == real && now.device == device && now.inode == inode && now.isFolder == isFolder
        }
    }

    struct Refusal: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    static var holding: String { NSHomeDirectory() + "/.fastmac/deleting" }

    /// Moves `target` out of its place. The caller has checked that it may go.
    /// Returns where it waits to be emptied.
    static func take(_ target: Target, holding: String = Remover.holding) throws -> String {
        guard target.unchanged else { throw Refusal("it changed after you chose it") }
        let id = UUID().uuidString
        // Only folders named by an ID alone are ever emptied. This one gets that name last,
        // once it is certain what is in it.
        let arriving = holding + "/arriving-" + id, slot = holding + "/" + id
        try FileManager.default.createDirectory(atPath: arriving, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let held = arriving + "/" + (target.path as NSString).lastPathComponent
        guard rename(target.real, held) == 0 else {
            let reason = errno
            rmdir(arriving)
            switch reason {
            case EXDEV: throw Refusal("it is on another disk; use the Trash")   // a move would copy everything first
            case EACCES, EPERM: throw Refusal("macOS did not allow it")
            default: throw Refusal(String(cString: strerror(reason)))
            }
        }
        // Between the check and the move, something else could have taken that name.
        var st = stat()
        guard lstat(held, &st) == 0, st.st_ino == target.inode, st.st_dev == target.device,
              rename(arriving, slot) == 0 else { throw putBack(held, to: target.real) }
        return slot
    }

    /// Returns something that should not have been taken. Whatever is in its old place by now
    /// is never replaced: then it stays where it is held, under a name that is never emptied.
    static func putBack(_ held: String, to place: String) -> Refusal {
        let folder = (held as NSString).deletingLastPathComponent
        if renamex_np(held, place, UInt32(RENAME_EXCL)) == 0 {
            rmdir(folder)
            return Refusal("it changed while it was being removed")
        }
        return Refusal("it changed while it was being removed, and its place is taken now. It is safe in \(folder.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
    }

    /// Empties one held item. Returns the number of entries that would not go.
    @discardableResult
    static func empty(_ path: String, removed: (Int64) -> Void = { _ in }) -> Int {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        if st.st_mode & S_IFMT != S_IFDIR {
            guard unlink(path) == 0 else { return 1 }
            removed(Int64(st.st_blocks) * 512)
            return 0
        }
        let parent = open((path as NSString).deletingLastPathComponent, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parent >= 0 else { return 1 }
        defer { close(parent) }
        return emptyFolder((path as NSString).lastPathComponent, in: parent, disk: st.st_dev, scratch: FolderReader.Scratch(), removed: removed)
    }

    /// Works from open folders, never from paths, so a link swapped in halfway cannot lead
    /// it anywhere else, and never crosses into another disk mounted inside.
    private static func emptyFolder(_ name: String, in parent: Int32, disk: Int32, scratch: FolderReader.Scratch, removed: (Int64) -> Void) -> Int {
        var fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0, errno == EACCES {                       // Go's module cache is read-only on purpose
            fchmodat(parent, name, 0o700, AT_SYMLINK_NOFOLLOW)
            fd = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard fd >= 0 else { return 1 }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_dev == disk else { close(fd); return 1 }
        var left = 0
        var folders: [String] = []
        var files: [(name: String, bytes: Int64)] = []
        FolderReader.forEach(fd: fd, scratch: scratch) { entry in
            if entry.kind == .folder { folders.append(entry.name) } else { files.append((entry.name, entry.allocated)) }
            return true
        }
        for file in files {
            if unlinkat(fd, file.name, 0) != 0 {
                if errno == EACCES { fchmod(fd, 0o700) }
                if unlinkat(fd, file.name, 0) != 0, errno != ENOENT { left += 1; continue }
            }
            removed(file.bytes)
        }
        for folder in folders { left += emptyFolder(folder, in: fd, disk: disk, scratch: scratch, removed: removed) }
        close(fd)
        if left > 0 { return left }                        // the folder itself has to stay for them
        if unlinkat(parent, name, AT_REMOVEDIR) != 0 {
            if errno == EACCES { fchmod(parent, 0o700) }
            if unlinkat(parent, name, AT_REMOVEDIR) != 0, errno != ENOENT { left += 1 }
        }
        return left
    }

    /// Finishes what an earlier run of FastMac had started. Only slots this code named, and
    /// only when the holding folder is a real folder: a link there would lead elsewhere.
    static func finishEarlierWork(holding: String = Remover.holding) {
        guard let folder = Target(holding), folder.isFolder else { return }
        for slot in (try? FileManager.default.contentsOfDirectory(atPath: holding)) ?? [] where UUID(uuidString: slot) != nil {
            empty(holding + "/" + slot)
        }
        rmdir(holding)                                      // only succeeds once it is empty
    }

    /// What `take` had to leave behind: something that changed while it was being removed and
    /// whose place was taken by then. It is never emptied, so somebody has to be told.
    static func strays(holding: String = Remover.holding) -> [String] {
        func inside(_ folder: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted().map { folder + "/" + $0 } }
        let slots = inside(holding).filter { ($0 as NSString).lastPathComponent.hasPrefix("arriving-") }
        return slots.flatMap(inside)
    }

    // MARK: Things a person picked

    /// Why this may only go to the Trash. nil when it may be deleted right away. The same
    /// answer decides what the sheet offers and, later, what a delete accepts.
    static func whyOnlyTrash(_ target: Target, home: String = Safety.home) -> String? {
        // As it was picked, and where it really is: a link on the way may lead into the Library.
        for path in Set([target.path, target.real]) { if let why = Precious.reason(path, home: home) { return why } }
        var st = stat()
        if stat(home, &st) != 0 || st.st_dev != target.device { return "it is on another disk" }
        if FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: target.path)) { return "it is in iCloud Drive, so it also goes from your other devices" }
        return target.isFolder ? reasonToKeep(target.path) : nil
    }

    /// Looks through a folder for what a delete without the Trash should never take along: a
    /// project's history, keys, mail, a photo library, something locked, or a folder it cannot
    /// see into. nil means it saw everything in there and found none of these.
    static func reasonToKeep(_ path: String, limit: Int = 400_000) -> String? {
        if (path as NSString).pathExtension.lowercased() == "app", access(path + "/Contents/Info.plist", F_OK) == 0 { return nil }
        let scratch = FolderReader.Scratch(), me = getuid()
        var queue = [(path, namesMatter: !Precious.isAmongPackages(path))], seen = 0, found: String?
        while let (folder, namesMatter) = queue.popLast(), found == nil {
            let what = folder == path ? "it" : "“\((folder as NSString).lastPathComponent)” inside it"
            let fd = FolderReader.open(folder)
            guard fd >= 0 else {
                if errno == ENOENT { continue }             // gone since its parent was read
                return "FastMac could not look into \(what)"
            }
            defer { close(fd) }
            var st = stat()
            if fstat(fd, &st) != 0 || (st.st_uid != me && faccessat(fd, ".", W_OK | X_OK, 0) != 0) { return "\(what) belongs to another user" }
            var bare: Set<String> = []                      // a repository without a working copy
            let complete = FolderReader.forEach(fd: fd, scratch: scratch) { entry in
                seen += 1
                if Safety.histories.contains(entry.name) { found = "\(what) is a project with its history"; return false }
                if entry.isLocked { found = "“\(entry.name)” inside it is locked"; return false }
                if ["HEAD", "objects", "refs"].contains(entry.name) { bare.insert(entry.name) }
                if namesMatter, let holds = Precious.byName(entry.name) { found = "“\(entry.name)” inside it \(holds)"; return false }
                if entry.kind == .folder {
                    let child = folder + "/" + entry.name
                    queue.append((child, namesMatter: namesMatter && !Precious.holdsPackages(child)))
                }
                return true
            }
            if found == nil, bare.count == 3 { found = "\(what) is a git repository" }
            if found == nil, !complete { return "FastMac could not read all of it" }
            if seen > limit { return "it is too large to check completely" }
        }
        return found
    }

    /// Whether two files hold the same bytes right now. The search may be hours old, and
    /// afterwards the copy that stays is the only one left, so both are read once more. Any
    /// doubt counts as different.
    static func sameContents(_ one: String, _ other: String) -> Bool {
        let first = open(one, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK), second = open(other, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        defer { if first >= 0 { close(first) }; if second >= 0 { close(second) } }
        func state(_ fd: Int32) -> stat? { var st = stat(); return fd >= 0 && fstat(fd, &st) == 0 && st.st_mode & S_IFMT == S_IFREG ? st : nil }
        guard let a = state(first), let b = state(second), a.st_size == b.st_size, a.st_dev != b.st_dev || a.st_ino != b.st_ino else { return false }
        let size = 1 << 20
        let left = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384), right = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16_384)
        defer { left.deallocate(); right.deallocate() }
        for fd in [first, second] { _ = fcntl(fd, F_NOCACHE, 1) }
        /// Fills the buffer unless the file ends. nil when reading failed.
        func fill(_ fd: Int32, _ buffer: UnsafeMutableRawPointer) -> Int? {
            var have = 0
            while have < size {
                let got = read(fd, buffer + have, size - have)
                if got < 0 { if errno == EINTR { continue }; return nil }
                if got == 0 { break }
                have += got
            }
            return have
        }
        var compared: Int64 = 0
        while true {
            guard let x = fill(first, left), let y = fill(second, right), x == y, memcmp(left, right, x) == 0 else { return false }
            compared += Int64(x)
            if x < size { break }
        }
        // Neither was written to in the meantime.
        func same(_ old: stat, _ now: stat?) -> Bool {
            guard let now else { return false }
            return now.st_size == old.st_size && now.st_mtimespec.tv_sec == old.st_mtimespec.tv_sec && now.st_mtimespec.tv_nsec == old.st_mtimespec.tv_nsec
        }
        return compared == Int64(a.st_size) && same(a, state(first)) && same(b, state(second))
    }

    struct Outcome {
        var removed: [String] = []
        var bytes: Int64 = 0
        var refused: [(name: String, why: String)] = []
        /// Emptied afterwards, in the background.
        var held: [String] = []
        /// What would not go when it was emptied.
        var left = 0
    }

    static func moveToTrash(_ targets: [Target], home: String = Safety.home,
                            trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                            log: Bool = true) -> Outcome {
        remove(targets, home: home, log: log ? "trashed" : nil) { target, _ in try trash(URL(fileURLWithPath: target.path)) }
    }

    static func deleteForGood(_ targets: [Target], home: String = Safety.home, holding: String = Remover.holding,
                              uses: [OpenFiles.Use]? = nil, log: Bool = true) -> Outcome {
        var uses = OpenFiles.Current(uses)
        return remove(targets, home: home, log: log ? "deleted" : nil) { target, outcome in
            if let why = whyOnlyTrash(target, home: home) { throw Refusal("\(why); use the Trash") }
            // Last, since looking through a large folder takes a while.
            if let why = OpenFiles.inUse(target.path, in: uses.now()) { throw Refusal("\(why); use the Trash, or try again later") }
            outcome.held.append(try take(target, holding: holding))
        }
    }

    private static func remove(_ targets: [Target], home: String, log: String?,
                               _ act: (Target, inout Outcome) throws -> Void) -> Outcome {
        var outcome = Outcome()
        for target in targets {
            let name = (target.path as NSString).lastPathComponent
            let gate = Safety.canDelete(target.path, home: home)
            guard gate.ok else { outcome.refused.append((name, gate.why)); continue }
            guard !target.isLocked else { outcome.refused.append((name, "it is locked; unlock it in Finder first")); continue }
            if let kept = target.copyOf, !sameContents(target.path, kept) {
                outcome.refused.append((name, "it is no longer the same as the copy that stays")); continue
            }
            guard target.unchanged else { outcome.refused.append((name, "it changed after you chose it")); continue }
            do {
                try act(target, &outcome)
                outcome.removed.append(target.path)
                outcome.bytes += target.bytes
                if let log { Audit.log(log, bytes: target.bytes, path: target.path) }
            } catch let refusal as Refusal {
                outcome.refused.append((name, refusal.description))
            } catch {
                outcome.refused.append((name, error.localizedDescription))
            }
        }
        return outcome
    }
}
