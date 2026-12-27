import Foundation

/// Remembers which source file each cached test was compiled from.
///
/// A cache file is named after a hash of what is in it, so the answer never changes, and each
/// file has to be opened only once. Without this, every look opens some 50,000 files.
///
/// Only looking uses it. Before anything is deleted, the file itself is read again, so a
/// wrong or edited list can never decide what goes.
struct TestSources {
    /// Cache folder → cache file name → source path. Empty when the file does not say.
    private(set) var folders: [String: [String: String]] = [:]
    private var changed = false

    static func url(home: String) -> URL { URL(fileURLWithPath: home + "/.fastmac/test-sources.txt") }

    func known(_ folder: String) -> [String: String] { folders[folder] ?? [:] }

    /// Replaces what is known about a folder with the files that are there now.
    mutating func set(_ folder: String, _ sources: [String: String]) {
        if folders[folder] != sources { folders[folder] = sources; changed = true }
    }

    /// Forgets folders that no longer exist.
    mutating func keep(only seen: Set<String>) {
        let gone = Set(folders.keys).subtracting(seen)
        if !gone.isEmpty { for folder in gone { folders[folder] = nil }; changed = true }
    }

    // One line per folder ("F" and its path), then one per source ("S" and its path) followed
    // by the names of the files made from it. Paths repeat a lot, so this stays small.

    static func load(home: String) -> TestSources {
        var out = TestSources()
        guard let data = try? Data(contentsOf: url(home: home), options: .mappedIfSafe), data.count < 64 << 20 else { return out }
        var folder = "", source = "", names: [String: String] = [:]
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            var start = 0
            while start < raw.count {
                let end = raw[start...].firstIndex(of: UInt8(ascii: "\n")) ?? raw.count
                defer { start = end + 1 }
                guard end > start else { continue }
                let line = UnsafeRawBufferPointer(rebasing: raw[start..<end])
                switch line[0] {
                case UInt8(ascii: "F"):
                    if !folder.isEmpty { out.folders[folder] = names }
                    folder = String(decoding: line.dropFirst(), as: UTF8.self); names = [:]
                case UInt8(ascii: "S"): source = String(decoding: line.dropFirst(), as: UTF8.self)
                default: if line.count == 40 { names[String(decoding: line, as: UTF8.self)] = source }
                }
            }
        }
        if !folder.isEmpty { out.folders[folder] = names }
        return out
    }

    func save(home: String) {
        guard changed else { return }
        var text = Data()
        for (folder, names) in folders where !folder.contains("\n") {
            text.append(contentsOf: "F\(folder)\n".utf8)
            for (source, entries) in Dictionary(grouping: names, by: \.value) where !source.contains("\n") {
                text.append(contentsOf: "S\(source)\n".utf8)
                for entry in entries { text.append(contentsOf: entry.key.utf8); text.append(UInt8(ascii: "\n")) }
            }
        }
        let url = Self.url(home: home)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: url, options: .atomic)
        // Paths are nobody else's business.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
