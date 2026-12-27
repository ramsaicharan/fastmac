import Foundation

/// Things a person picked to remove, waiting for one answer.
struct RemovalRequest: Identifiable {
    let id = UUID()
    let targets: [Remover.Target]
    /// What was picked but cannot go, and why.
    var refused: [(name: String, why: String)] = []
    /// Why these may only go to the Trash. nil offers both.
    var trashOnly: String?
    /// By path, the ones that rule out more, each with its reason.
    var reasons: [String: String] = [:]

    var bytes: Int64 { targets.reduce(0) { $0 + $1.bytes } }

    /// Sorts out what may go, and measures it. Reads the disk, so not on the main thread.
    /// `copies` names, for each extra copy of a file, the one that stays.
    static func make(_ paths: [String], copies: [String: String] = [:], trashOnly: String? = nil, home: String = Safety.home) -> RemovalRequest {
        var targets: [Remover.Target] = [], refused: [(String, String)] = []
        // Folders come before what is in them, so what goes along with its folder is listed once.
        for path in Set(paths.map { ($0 as NSString).expandingTildeInPath }).sorted() {
            if targets.contains(where: { path.hasPrefix($0.path + "/") }) { continue }
            let name = (path as NSString).lastPathComponent
            let gate = Safety.canDelete(path, home: home)
            var st = stat()
            if !gate.ok {
                refused.append((name, gate.why))
            } else if lstat(path, &st) != 0 {
                refused.append((name, "it is already gone"))
            } else if st.st_mode & S_IFMT == S_IFREG, st.st_nlink > 1 {
                refused.append((name, "the same file has another name elsewhere, so nothing would be freed"))
            } else if FolderEntry.isLocked(st.st_flags) {
                refused.append((name, "it is locked; unlock it in Finder first"))
            } else if let target = Remover.Target(path, bytes: Analysis.sizeOf(path), copyOf: copies[path]) {
                targets.append(target)
            } else {
                refused.append((name, "it is a link, or belongs to another user"))
            }
        }
        targets.sort { $0.bytes > $1.bytes }
        if let trashOnly { return RemovalRequest(targets: targets, refused: refused, trashOnly: trashOnly) }
        // Said now, while there still is a choice, rather than refused later.
        let reasons = Dictionary(targets.compactMap { target in Remover.whyOnlyTrash(target, home: home).map { (target.path, $0) } }, uniquingKeysWith: { one, _ in one })
        return RemovalRequest(targets: targets, refused: refused, trashOnly: sentence(reasons, of: targets), reasons: reasons)
    }

    private static func sentence(_ reasons: [String: String], of targets: [Remover.Target]) -> String? {
        guard let first = targets.first(where: { reasons[$0.path] != nil }), let why = reasons[first.path] else { return nil }
        if targets.count == 1 { return "This can only go to the Trash: \(why)." }
        if reasons.count == targets.count { return "These can only go to the Trash." }
        let name = (first.path as NSString).lastPathComponent
        return reasons.count == 1 ? "“\(name)” can only go to the Trash. Leave it out to delete the rest right away."
                                  : "\(reasons.count) of these can only go to the Trash. Leave them out to delete the rest right away."
    }
}

/// How a removal is carried out. Tests swap in their own folders.
struct RemovalEngine {
    var delete: ([Remover.Target]) -> Remover.Outcome = { Remover.deleteForGood($0) }
    var trash: ([Remover.Target]) -> Remover.Outcome = { Remover.moveToTrash($0) }
    var free: () -> Int64 = { MemoryProbe.diskFree().free }
}

/// A removal under way.
struct Removing: Equatable {
    var forGood: Bool
    var count: Int
    var goal: Int64
    var done: Int64 = 0
    /// Still taking things out of their places. After that, quitting FastMac is harmless:
    /// it empties the rest the next time it starts.
    var isTaking = true

    var title: String {
        let what = "\(count) item\(count == 1 ? "" : "s")"
        return forGood ? "Deleting \(what)… \(fmt(done)) of \(fmt(goal))" : "Moving \(what) to the Trash…"
    }
}

extension Remover.Outcome {
    /// What happened, in one or two sentences.
    func sentence(forGood: Bool, free: Int64) -> String {
        var parts: [String] = []
        let what = removed.count == 1 ? "“\((removed[0] as NSString).lastPathComponent)”" : "\(removed.count) items"
        if !removed.isEmpty {
            parts.append(forGood ? "Deleted \(what), \(fmt(bytes)).\(free > 0 ? " \(fmt(free)) free now." : "")"
                                 : "Moved \(what) to the Trash. Empty it to free \(fmt(bytes)).")
        }
        if let first = refused.first {
            parts.append(refused.count == 1 ? "“\(first.name)” stayed: \(first.why)." : "\(refused.count) stayed, the first because \(first.why).")
        }
        if left > 0 { parts.append("\(left) item\(left == 1 ? "" : "s") in there would not go and stayed in ~/.fastmac/deleting.") }
        return parts.isEmpty ? "Nothing was removed." : parts.joined(separator: " ")
    }
}
