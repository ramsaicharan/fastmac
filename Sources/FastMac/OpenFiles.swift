import Darwin
import Foundation

/// Which files and folders the user's own programs have open right now.
///
/// A program's name says little: npm, Homebrew and pip show up as `node`, `bash` and
/// `Python`. What a program has open, and the folder it is working in, is the real answer
/// to "is anything using this?". Only names and paths are read, never arguments, which can
/// hold passwords, and never another user's processes, where the kernel call can hang.
enum OpenFiles {
    struct Use {
        let pid: pid_t; let program: String; let path: String
        /// Stands for the programs there was no time to look at.
        static let unchecked = Use(pid: 0, program: "", path: "")
    }

    /// The list below, made again once it is ten seconds old. Deleting many things can take
    /// minutes, and a program may open the last of them meanwhile.
    struct Current {
        private var uses: [Use]?, readAt = Date()
        private let isFixed: Bool

        /// Tests hand in a list of their own, which stays as it is.
        init(_ given: [Use]? = nil) { uses = given; isFixed = given != nil }

        mutating func now() -> [Use] {
            if let uses, isFixed || abs(readAt.timeIntervalSinceNow) < 10 { return uses }
            let fresh = OpenFiles.snapshot()
            uses = fresh; readAt = Date()
            return fresh
        }
    }

    static func snapshot(budget: TimeInterval = 4) -> [Use] {
        let start = Date()
        var uses: [Use] = []
        for pid in ownProcesses() where pid != getpid() {
            if Date().timeIntervalSince(start) > budget { uses.append(.unchecked); break }
            let program = name(of: pid)
            if let file = executable(of: pid) { uses.append(Use(pid: pid, program: program, path: file)) }
            if let folder = workingFolder(of: pid), folder != "/" { uses.append(Use(pid: pid, program: program, path: folder)) }
            let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard needed > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
            let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
            guard got > 0 else { continue }
            for file in files.prefix(Int(got) / stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
                var info = vnode_fdinfowithpath()
                let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
                guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, size) == size else { continue }
                // A file watcher holds a file only to hear about changes. That is not using it.
                if info.pfi.fi_openflags & UInt32(O_EVTONLY) != 0 { continue }
                let path = string(&info.pvip.vip_path)
                if !path.isEmpty { uses.append(Use(pid: pid, program: program, path: path)) }
            }
        }
        return uses
    }

    /// Why this file, or something inside this folder, counts as in use. nil when it is free.
    static func inUse(_ path: String, in uses: [Use]) -> String? {
        let real = realPath(path) ?? path
        if let use = uses.first(where: { $0.path == real || $0.path.hasPrefix(real + "/") }) { return "\(use.program) is using it" }
        return uses.contains { $0.pid == Use.unchecked.pid } ? "FastMac could not check in time whether it is in use" : nil
    }

    // MARK: kernel helpers

    static func ownProcesses() -> [pid_t] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let got = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        guard got > 0 else { return [] }
        return pids.prefix(Int(got)).filter { pid in
            guard pid > 0 else { return false }
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size && info.pbsi_uid == getuid()
        }
    }

    static func name(of pid: pid_t) -> String {
        var buffer = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : "A program"
    }

    private static func executable(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }

    static func workingFolder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        let path = string(&info.pvi_cdir.vip_path)
        return path.isEmpty ? nil : path
    }

    private static func string<T>(_ field: inout T) -> String {
        withUnsafePointer(to: &field) {
            $0.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<T>.size) { String(cString: $0) }
        }
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
