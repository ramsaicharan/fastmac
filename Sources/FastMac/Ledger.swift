import Darwin
import Foundation

/// What your programs really hold, counted to the project they work in.
///
/// The usual memory column shows what sits in memory this second. A preview server nobody
/// opened since yesterday shows 5 MB there. The other 900 MB it holds were compressed or moved
/// to swap, on the same disk that is running full. This reads the footprint instead, the number
/// Activity Monitor calls "Memory".
///
/// Only your own processes are read, and only their names, folders, ports and counters. Never
/// their arguments, which can hold passwords.
struct Ledger {
    struct Process: Equatable {
        let identity: ProcessIdentity
        let parent: pid_t
        var folder: String?
        var bytes: Int64
        /// Seconds of CPU time since it started.
        var cpu: Double = 0
        /// Ports it answers on, and the connections it has open.
        var ports: [Int] = []
        var links: [Link] = []
        /// The agent that `node` is running here, when it is running one.
        var agentInside: String?

        var name: String { (identity.path as NSString).lastPathComponent }
        var startedAt: Date { Date(timeIntervalSince1970: identity.started) }
        var agent: String? { identity.agentName ?? agentInside }
        var isAgent: Bool { agent != nil }
        var isTestBrowser: Bool {
            ["/ms-playwright/", "/puppeteer/", "Chrome for Testing", "chrome-headless-shell"].contains { identity.path.contains($0) }
        }
    }

    /// One end of an open connection.
    struct Link: Hashable {
        enum Kind { case here, away, caller }
        /// Between two programs on this Mac, with another computer, or from a program that
        /// opened a socket file this one answers on.
        let kind: Kind
        /// Ports for a network connection, the kernel's numbers for a socket file.
        let own: UInt64, other: UInt64
    }

    /// A server and everything it started, as one reading found them.
    struct Group {
        let members: [Process]
        let ports: Set<Int>
        let visitors: Int
        /// It uses the network by itself.
        let reachesOut: Bool

        var bytes: Int64 { members.reduce(0) { $0 + $1.bytes } }
        var cpu: Double { members.reduce(0) { $0 + $1.cpu } }
        var family: Set<ProcessIdentity> { Set(members.map(\.identity)) }
    }

    /// Who started whom.
    struct Tree {
        let all: [Process]
        private let byPID: [pid_t: Process]

        init(_ all: [Process]) {
            self.all = all
            byPID = Dictionary(all.map { ($0.identity.pid, $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// The process and what started it, nearest first. A reused number cannot join in: a
        /// parent is always older than its child.
        func line(_ process: Process) -> [Process] {
            var out = [process], seen: Set<pid_t> = [process.identity.pid]
            while out.count < 32, let parent = byPID[out.last!.parent], seen.insert(parent.identity.pid).inserted,
                  parent.identity.started <= out.last!.identity.started { out.append(parent) }
            return out
        }

        /// The process and everything it started.
        func family(_ id: ProcessIdentity) -> [Process] { all.filter { line($0).contains { $0.identity == id } } }

        /// How many are connected to a family from outside it. Its own programs talk to each
        /// other over the same ports. Those connections show up from both ends and don't count.
        func visitors(_ family: [Process]) -> Int {
            let ports = Set(family.flatMap(\.ports).map(UInt64.init)), own = family.flatMap(\.links)
            func ends(_ a: UInt64, _ b: UInt64) -> [UInt64] { [a, b] }
            let inside = Set(own.map { ends($0.other, $0.own) })
            func isOutside(_ link: Link) -> Bool { !inside.contains(ends(link.own, link.other)) }
            return all.reduce(0) { $0 + $1.links.filter { $0.kind != .caller && ports.contains($0.own) && isOutside($0) }.count }
                + own.filter { $0.kind == .caller && isOutside($0) }.count
        }

        func group(_ id: ProcessIdentity) -> Group {
            let members = family(id), ports = Set(members.flatMap(\.ports))
            return Group(members: members, ports: ports, visitors: visitors(members),
                         reachesOut: members.contains { $0.links.contains { $0.kind == .away && !ports.contains(Int(clamping: $0.own)) } })
        }
    }

    struct Owner: Identifiable, Equatable {
        enum Kind: Hashable { case project(String), app(String), other }
        let kind: Kind
        let name: String
        var bytes: Int64 = 0
        var processes: [Process] = []
        var servers = 0

        var id: Kind { kind }
        var isProject: Bool { if case .project = kind { true } else { false } }

        /// "3 Claude Code sessions, 2 servers, 14 other programs"
        var detail: String {
            func many(_ n: Int, _ one: String, _ more: String? = nil) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : more ?? one + "s")" }
            guard isProject else { return many(processes.count, "process", "processes") ?? "" }
            let agents = Dictionary(grouping: processes.filter(\.isAgent)) { $0.agent! }
            let browsers = processes.filter { $0.isTestBrowser }
            // A browser is one program to a person, however many helpers it starts.
            let browserCount = max(browsers.isEmpty ? 0 : 1, browsers.filter { !$0.name.contains("Helper") }.count)
            let rest = processes.count - agents.values.reduce(0) { $0 + $1.count } - browsers.count - servers
            return (agents.sorted { $0.key < $1.key }.map { many($1.count, "\($0) session") }
                + [many(servers, "server"), many(browserCount, "test browser"), many(max(0, rest), "other program")]).compactMap { $0 }.joined(separator: ", ")
        }
    }

    /// Something in one of your projects that waits for connections: a dev server, a preview.
    struct Server: Identifiable, Equatable {
        let process: Process
        let project: String
        /// The project copy it runs in, when that is not the project itself.
        let copy: String?
        /// All ports it and what it started answer on.
        var ports: [Int] = []
        /// How many are connected to it, or to anything it started.
        var connections = 0
        /// Its own footprint and that of everything it started.
        var bytes: Int64 = 0
        /// Its folder was deleted, so it can only serve what it already loaded.
        let folderIsGone: Bool
        /// A coding agent that is still running started it.
        let sessionIsOpen: Bool
        /// It uses the network by itself: a tunnel, a bot, something that waits for work.
        var reachesOut = false
        /// It and everything it started, and the CPU seconds they used together.
        var family: Set<ProcessIdentity> = []
        var cpu: Double = 0
        /// When FastMac last saw somebody connected to it.
        var visitedAt: Date?
        /// Since when it has done nothing, as far as FastMac watched. Filled in by the monitor.
        var quietSince: Date?

        var id: ProcessIdentity { process.identity }
        var title: String { copy.map { "\(project), \($0)" } ?? project }

        static let idleAfter: TimeInterval = 3_600
        static let quietEnough: TimeInterval = 3_600
        /// An open page asks again every few seconds or minutes and hangs up in between.
        static let visitCounts: TimeInterval = 600

        func isIdle(now: Date) -> Bool {
            connections == 0 && now.timeIntervalSince(visitedAt ?? .distantPast) >= Self.visitCounts
                && (folderIsGone || now.timeIntervalSince(process.startedAt) >= Self.idleAfter)
        }

        /// The same server as this reading found it.
        func seen(_ group: Group, at: Date) -> Server {
            var server = self
            server.ports = group.ports.sorted(); server.connections = group.visitors; server.bytes = group.bytes
            server.reachesOut = group.reachesOut; server.family = group.family; server.cpu = group.cpu
            server.visitedAt = server.connections > 0 ? at : nil
            return server
        }

        /// Between two readings nobody came, nothing started or ended in it, and it hardly ran.
        func didNothing(since old: Server, in seconds: TimeInterval) -> Bool {
            visitedAt == nil && !reachesOut && family == old.family && cpu - old.cpu <= max(0.1, seconds * 0.005)
        }

        /// Chosen to begin with: only after FastMac itself has watched it do nothing for an
        /// hour. That nobody is connected right now does not say it is not working.
        func isChosen(now: Date) -> Bool {
            isIdle(now: now) && !reachesOut && now.timeIntervalSince(quietSince ?? now) >= Self.quietEnough
        }

        /// The ports somebody chose. macOS hands out the high ones, and they change every time.
        var knownPorts: [Int] { let low = ports.filter { $0 < 49_152 }; return low.isEmpty ? ports : low }

        func detail(now: Date) -> String {
            let place = "\(process.name) on port \(knownPorts.map(String.init).joined(separator: ", "))."
            let up = "Up \(Ledger.span(now.timeIntervalSince(process.startedAt)))"
            let quiet = now.timeIntervalSince(quietSince ?? now), visit = visitedAt.map(now.timeIntervalSince)
            let state = connections > 0 ? "\(connections) connected" : quiet >= Self.quietEnough ? "nobody seen for \(Ledger.span(quiet))"
                : visit.map { $0 < 60 ? "visited just now" : "last visited \(Ledger.span($0)) ago" } ?? "nothing connected"
            return "\(place) \(up), \(state)." + (reachesOut ? " It also uses the network by itself, as a tunnel or a bot does." : "")
                + (folderIsGone ? " Its folder was deleted." : sessionIsOpen ? " Started by a session that is still open." : "")
        }
    }

    var at = Date()
    /// Largest first.
    var owners: [Owner] = []
    var servers: [Server] = []

    var total: Int64 { owners.reduce(0) { $0 + $1.bytes } }

    /// Who is behind the memory in use.
    struct Cause: Equatable {
        let name: String
        let bytes: Int64
        /// nil when it is merely the largest.
        let grew: Int64?
    }
    static let growthWorthNaming: Int64 = 512 << 20

    /// What grew most since an earlier reading, or the largest if nothing grew much.
    func cause(since earlier: [Owner.Kind: Int64]?) -> Cause? {
        let named = owners.filter { $0.kind != .other }
        if let earlier, let most = named.map({ ($0, $0.bytes - (earlier[$0.kind] ?? 0)) }).max(by: { $0.1 < $1.1 }), most.1 >= Self.growthWorthNaming {
            return Cause(name: most.0.name, bytes: most.0.bytes, grew: most.1)
        }
        return named.max { $0.bytes < $1.bytes }.map { Cause(name: $0.name, bytes: $0.bytes, grew: nil) }
    }
    func bytes(ofApp key: String) -> Int64? { owners.first { $0.kind == .app(key) }?.bytes }

    static func read(now: Date = Date()) -> Ledger { build(processes(), now: now) }

    /// Which of these has a visitor this moment. Looks only at the programs they are made of.
    static func visited(_ servers: [Server]) -> Set<ProcessIdentity> {
        Set(servers.filter { server in
            let members = server.family.map { one in
                let found = sockets(one.pid)
                return Process(identity: one, parent: 0, bytes: 0, ports: found.ports, links: found.links)
            }
            return Tree(members).visitors(members) > 0
        }.map(\.id))
    }

    /// "40 minutes", "5 hours", "2 days"
    static func span(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded())), hours = minutes / 60, days = hours / 24
        func text(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s")" }
        return days >= 2 ? text(days, "day") : hours >= 1 ? text(hours, "hour") : text(minutes, "minute")
    }

    // MARK: Sorting processes to their owners

    static func build(_ processes: [Process], home: String = NSHomeDirectory(), now: Date = Date(),
                      project: ((String) -> String?)? = nil, isGone: (String) -> Bool = Cleaner.isGone) -> Ledger {
        let tree = Tree(processes)
        var known: [String: String?] = [:]
        func projectPath(_ folder: String?) -> String? {
            guard let folder else { return nil }
            if let hit = known[folder] { return hit }
            let found = project.map { $0(folder) } ?? Self.project(of: folder, home: home)
            known[folder] = .some(found)
            return found
        }

        var owners: [Owner.Kind: Owner] = [:]
        var projectOf: [pid_t: String] = [:]
        for process in processes {
            var kind: Owner.Kind?, name = ""
            for step in tree.line(process) {
                if let app = installedApp(step.identity.path) { kind = .app(app.bundle); name = app.name; break }
                if let path = projectPath(step.folder) { kind = .project(path); name = (path as NSString).lastPathComponent; break }
            }
            if kind == nil, process.identity.path.contains(".app/") {
                let app = MemoryProbe.appOwner(path: process.identity.path)
                kind = .app(app.bundle); name = app.name
            }
            let owner = kind ?? .other
            if case .project(let path) = owner { projectOf[process.identity.pid] = path }
            var entry = owners[owner] ?? Owner(kind: owner, name: kind == nil ? "Everything else" : name)
            entry.bytes += process.bytes
            entry.processes.append(process)
            owners[owner] = entry
        }

        // Servers, once each: whatever a server starts is a part of it, also when that answers
        // on ports of its own.
        let listening = processes.filter { !$0.ports.isEmpty && !$0.isAgent && !$0.isTestBrowser && projectOf[$0.identity.pid] != nil }
        let listeners = Set(listening.map(\.identity.pid))
        var servers: [Server] = []
        for process in listening {
            let above = tree.line(process).dropFirst()
            if above.contains(where: { listeners.contains($0.identity.pid) }) { continue }
            // What an agent starts through its shell is a server. What it starts directly is one
            // of its own helpers, and stopping that would break the session.
            var below = process, agent: Process?
            for step in above { if step.isAgent { agent = step; break }; below = step }
            if agent != nil, !["zsh", "bash", "sh", "fish", "login"].contains(below.name) { continue }
            let path = projectOf[process.identity.pid]!, folder = process.folder ?? path
            servers.append(Server(process: process, project: (path as NSString).lastPathComponent, copy: copyName(folder, project: path),
                                  folderIsGone: isGone(folder), sessionIsOpen: agent != nil)
                .seen(tree.group(process.identity), at: now))
            owners[.project(path)]?.servers += 1
        }
        return Ledger(at: now, owners: owners.values.sorted { $0.bytes > $1.bytes }.map { owner in
            var owner = owner; owner.processes.sort { $0.bytes > $1.bytes }; return owner
        }, servers: servers.sorted { $0.bytes > $1.bytes })
    }

    /// The app a program belongs to, when it is one a person installed. Test browsers and even
    /// Python ship as `.app` bundles too, and those belong to whoever started them.
    static func installedApp(_ path: String) -> (name: String, bundle: String)? {
        guard path.contains(".app/"), !AppProcessOwnership.isClaudeCodingWorker(path) else { return nil }
        let owner = MemoryProbe.appOwner(path: path)
        return owner.bundle.contains("/Applications/") || owner.bundle.hasPrefix("/System/") ? owner : nil
    }

    /// The project a folder belongs to. A worktree counts to the project it was made from,
    /// also after its folder was deleted.
    static func project(of folder: String, home: String) -> String? {
        guard folder.hasPrefix(home + "/") else { return nil }
        if let marker = folder.range(of: "/.claude/worktrees/") { return String(folder[..<marker.lowerBound]) }
        var path = folder, manifest: String?
        while path.count > home.count {
            var info = stat()
            if lstat(path + "/.git", &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG, let text = try? String(contentsOfFile: path + "/.git", encoding: .utf8),
                      let start = text.range(of: "gitdir: "), let end = text.range(of: "/.git/worktrees/"), start.upperBound < end.lowerBound else { return path }
                return String(text[start.upperBound..<end.lowerBound])
            }
            if manifest == nil, ["package.json", "Package.swift", "Cargo.toml", "pyproject.toml", "go.mod", "Gemfile"].contains(where: { access(path + "/" + $0, F_OK) == 0 }) {
                manifest = path
            }
            path = (path as NSString).deletingLastPathComponent
        }
        return manifest
    }

    static func copyName(_ folder: String, project: String) -> String? {
        if let marker = folder.range(of: "/.claude/worktrees/") {
            return folder[marker.upperBound...].split(separator: "/").first.map(String.init)
        }
        return folder == project || folder.hasPrefix(project + "/") ? nil : (folder as NSString).lastPathComponent
    }

    // MARK: Reading the kernel's tables

    static func processes() -> [Process] {
        OpenFiles.ownProcesses().compactMap { pid in
            var info = proc_bsdshortinfo()
            let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
            guard let identity = ProcessIdentity.capture(pid: pid), identity.uid == getuid(),
                  proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, let usage = usage(pid) else { return nil }
            var process = Process(identity: identity, parent: pid_t(bitPattern: info.pbsi_ppid), folder: OpenFiles.workingFolder(of: pid),
                                  bytes: usage.bytes, cpu: usage.cpu)
            // Only something outside an installed app can be a server of yours.
            if installedApp(identity.path) == nil { (process.ports, process.links) = sockets(pid) }
            if ["node", "bun", "deno"].contains(process.name) { process.agentInside = agentByTitle(pid) }
            return process
        }
    }

    /// Agents installed with npm all run as `node`, but give themselves a title, which macOS
    /// shows as the name of the first thread. Other programs put their whole command line there,
    /// passwords included, so it is compared with the known names and goes no further.
    static func agentByTitle(_ pid: pid_t) -> String? {
        var threads = [UInt64](repeating: 0, count: 256)
        let got = proc_pidinfo(pid, PROC_PIDLISTTHREADS, 0, &threads, Int32(threads.count * MemoryLayout<UInt64>.stride))
        guard got > 0 else { return nil }
        for thread in threads.prefix(Int(got) / MemoryLayout<UInt64>.stride) {
            var info = proc_threadinfo()
            let size = Int32(MemoryLayout<proc_threadinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTHREADINFO, thread, &info, size) == size else { continue }
            let name = withUnsafeBytes(of: info.pth_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            if let agent = ProcessIdentity.agent(called: name) { return agent }
        }
        return nil
    }

    /// Ask only about your own processes: for others this call can block for good.
    static func usage(_ pid: pid_t) -> (bytes: Int64, cpu: Double)? {
        var info = rusage_info_v0()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V0, $0) }
        }
        guard result == 0 else { return nil }
        return (Int64(clamping: info.ri_phys_footprint), Double(info.ri_user_time + info.ri_system_time) * secondsPerTick)
    }

    private static let secondsPerTick: Double = {
        var base = mach_timebase_info_data_t()
        mach_timebase_info(&base)
        return base.denom == 0 ? 1e-9 : Double(base.numer) / Double(base.denom) / 1e9
    }()

    /// The TCP ports a process answers on, and its end of each open connection.
    static func sockets(_ pid: pid_t) -> (ports: [Int], links: [Link]) {
        let needed = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard needed > 0 else { return ([], []) }
        let stride = MemoryLayout<proc_fdinfo>.stride
        var files = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(needed) / stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(files.count * stride))
        guard got > 0 else { return ([], []) }
        func port(_ side: Int32) -> Int { Int(UInt16(truncatingIfNeeded: side).byteSwapped) }
        var ports = Set<Int>(), links: [Link] = []
        for file in files.prefix(Int(got) / stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_SOCKET) {
            var info = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDSOCKETINFO, &info, size) == size else { continue }
            switch Int(info.psi.soi_kind) {
            case SOCKINFO_TCP:
                let tcp = info.psi.soi_proto.pri_tcp, ends = tcp.tcpsi_ini
                if tcp.tcpsi_state == Int32(TSI_S_LISTEN) { ports.insert(port(ends.insi_lport)) }
                guard tcp.tcpsi_state == Int32(TSI_S_ESTABLISHED) else { continue }
                links.append(Link(kind: isThisMac(ends) ? .here : .away, own: UInt64(port(ends.insi_lport)), other: UInt64(port(ends.insi_fport))))
            case SOCKINFO_IN where info.psi.soi_protocol == IPPROTO_UDP:
                // Nobody "connects" over UDP, so its use cannot be seen. Some tunnels work this
                // way. Port 5353 only looks up names on the local network.
                if ![0, 5_353].contains(port(info.psi.soi_proto.pri_in.insi_lport)) { links.append(Link(kind: .away, own: 0, other: 0)) }
            case SOCKINFO_UN:
                // Whoever opens a socket file has no name of its own. The end that has one is
                // the program that answers.
                let ends = info.psi.soi_proto.pri_un
                guard ends.unsi_conn_so != 0 else { continue }
                links.append(Link(kind: ends.unsi_addr.ua_sun.sun_path.0 == 0 ? .here : .caller, own: info.psi.soi_so, other: ends.unsi_conn_so))
            default: continue
            }
        }
        return (ports.sorted(), links)
    }

    /// A connection that never leaves this Mac has the same address at both ends.
    private static func isThisMac(_ ends: in_sockinfo) -> Bool {
        if Int32(ends.insi_vflag) & INI_IPV4 != 0 { return ends.insi_faddr.ina_46.i46a_addr4.s_addr == ends.insi_laddr.ina_46.i46a_addr4.s_addr }
        return withUnsafeBytes(of: ends.insi_faddr) { other in withUnsafeBytes(of: ends.insi_laddr) { $0.elementsEqual(other) } }
    }
}

/// Reads the ledger once a minute, remembers which servers nobody used in between, and stops the
/// ones you choose.
@MainActor
final class LedgerMonitor: ObservableObject {
    /// For previews and render checks: reads nothing and stops nothing.
    static let inert = LedgerMonitor(read: nil)
    static let interval: TimeInterval = 60
    /// In between it only looks whether somebody is connected to a server. That takes about a
    /// millisecond, and most visits last for some seconds.
    static let glance: TimeInterval = 10
    /// Less than this in total is not worth a card in the popup.
    nonisolated static let worthStopping: Int64 = 256 << 20

    @Published private(set) var ledger: Ledger?
    @Published private(set) var stopping = false
    @Published var outcome: String?
    /// Servers the person ticked or unticked by hand; the rest follow `isChosen`.
    @Published private var picked: [ProcessIdentity: Bool] = [:]

    /// What each owner held in the past ten minutes, so an alert can name what grew.
    private var earlier: [(at: Date, bytes: [Ledger.Owner.Kind: Int64])] = []

    private let read: (@Sendable () -> Ledger)?
    private var timer: Timer?
    private var ticks = 0
    private var reading = false
    private var lookedAt: Date?

    init(read: (@Sendable () -> Ledger)? = { Ledger.read() }) { self.read = read }

    var idle: [Ledger.Server] { ledger?.servers.filter { $0.isIdle(now: Date()) } ?? [] }
    var chosen: [Ledger.Server] { idle.filter(isPicked) }
    func isPicked(_ server: Ledger.Server) -> Bool { picked[server.id] ?? server.isChosen(now: Date()) }
    func toggle(_ server: Ledger.Server) { picked[server.id] = !isPicked(server) }

    func start() {
        guard read != nil, timer == nil else { return }
        refresh()
        let timer = Timer(timeInterval: Self.glance, repeats: true) { [weak self] _ in Task { @MainActor in self?.tick() } }
        timer.tolerance = Self.glance / 6
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func tick() {
        ticks += 1
        if Double(ticks) * Self.glance >= Self.interval { return refresh() }
        guard !reading, let servers = ledger?.servers, !servers.isEmpty else { return }
        reading = true
        Task { [weak self] in
            let visited = await Task.detached(priority: .utility) { Ledger.visited(servers) }.value
            guard let self else { return }
            self.reading = false
            self.note(visited, at: Date())
        }
    }

    /// Skipped while a reading is seconds old, so opening the popup twice costs nothing.
    func refreshIfStale(_ age: TimeInterval = 5) {
        if let at = ledger?.at, Date().timeIntervalSince(at) < age { return }
        refresh()
    }

    func refresh() {
        guard let read, !reading else { return }
        reading = true; ticks = 0
        Task { [weak self] in
            let next = await Task.detached(priority: .utility) { read() }.value
            guard let self else { return }
            self.reading = false
            self.take(next)
        }
    }

    /// After a gap in the watching, such as a night asleep, nobody can say what happened in it.
    private func wasWatching(at: Date) -> Bool {
        defer { lookedAt = at }
        return at.timeIntervalSince(lookedAt ?? at) <= Self.interval * 1.5
    }

    /// What a look between two readings found.
    func note(_ visited: Set<ProcessIdentity>, at: Date) {
        guard var now = ledger else { return }
        let watched = wasWatching(at: at)
        for index in now.servers.indices {
            let came = visited.contains(now.servers[index].id)
            if came { now.servers[index].visitedAt = at }
            if came || !watched { now.servers[index].quietSince = at }
        }
        if now.servers != ledger?.servers { ledger = now }
    }

    /// Carries over since when each server has been quiet: nobody connected, nothing started or
    /// ended in it, and hardly any CPU time used since the reading before.
    func take(_ next: Ledger) {
        let before = Dictionary((ledger?.servers ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var next = next
        let gap = next.at.timeIntervalSince(ledger?.at ?? next.at), watched = wasWatching(at: next.at)
        next.servers = next.servers.map { server in
            var server = server
            guard let old = before[server.id] else { server.quietSince = server.quietSince ?? next.at; return server }
            server.quietSince = watched && server.didNothing(since: old, in: gap) ? old.quietSince ?? next.at : next.at
            server.visitedAt = server.visitedAt ?? old.visitedAt
            return server
        }
        ledger = next
        earlier.removeAll { next.at.timeIntervalSince($0.at) > SpaceRules.window || $0.at > next.at }
        earlier.append((next.at, Dictionary(next.owners.map { ($0.kind, $0.bytes) }, uniquingKeysWith: +)))
        let alive = Set(next.servers.map(\.id))
        picked = picked.filter { alive.contains($0.key) }
    }

    func cause(now: Date) -> Ledger.Cause? { ledger?.cause(since: earlier.count > 1 ? earlier.first?.bytes : nil) }

    func stopChosen() { stop(chosen) { self.picked[$0.id] == nil ? .unused : .picked } }

    /// How sure someone is that a server may go.
    enum Word {
        /// FastMac ticked it by itself, so it has to be as unused now as it was then.
        case unused
        /// A person ticked or named it. It stays only while somebody is connected.
        case picked
        /// A person picked it after reading that somebody is connected.
        case evenInUse
    }

    /// Asks each server to quit and never forces it. Whatever the list said, each one and all
    /// it started are looked at again first: there may be a visitor by now.
    func stop(_ servers: [Ledger.Server], _ word: (Ledger.Server) -> Word = { _ in .picked }) {
        guard !stopping, !servers.isEmpty else { return }
        stopping = true; outcome = nil
        let asked = servers.map { ($0, word($0)) }, listed = ledger?.at ?? Date()
        Task { [weak self] in
            let now = await Task.detached(priority: .userInitiated) { Ledger.Tree(Ledger.processes()) }.value
            let at = Date()
            var result = Outcome()
            await withTaskGroup(of: Outcome.self) { group in
                for (server, word) in asked {
                    group.addTask { @MainActor in
                        let members = now.group(server.id), fresh = server.seen(members, at: at)
                        if members.members.isEmpty { return Outcome(gone: 1) }
                        let isBusy = switch word {
                        case .unused: !fresh.didNothing(since: server, in: at.timeIntervalSince(listed))
                        case .picked: fresh.connections > 0
                        case .evenInUse: false
                        }
                        return isBusy ? Outcome(busy: 1) : await Self.end(server, members.members)
                    }
                }
                for await one in group { result.add(one) }
            }
            guard let self else { return }
            self.stopping = false; self.picked = [:]
            self.outcome = result.sentence
            self.refresh()
        }
    }

    /// Asks a server to quit, then whatever it started that is still there a moment later. Never
    /// an agent or an app. Counts the memory of what really ended: the largest part can be a
    /// program the server left behind.
    private static func end(_ server: Ledger.Server, _ members: [Ledger.Process]) async -> Outcome {
        func gone(_ ones: [ProcessIdentity], within seconds: Double) async -> Bool {
            for _ in 0..<Int(seconds * 10) {
                if !ones.contains(where: PerfActions.isStillRunning) { return true }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return !ones.contains(where: PerfActions.isStillRunning)
        }
        _ = await PerfActions.terminate(identity: server.id, name: server.title, force: false)
        guard await gone([server.id], within: 2) else { return Outcome(left: 1) }
        let rest = members.filter { $0.identity != server.id && !$0.isAgent && Ledger.installedApp($0.identity.path) == nil }.map(\.identity)
        if !(await gone(rest, within: 0.5)) {
            await withTaskGroup(of: Void.self) { group in
                for one in rest where PerfActions.isStillRunning(one) {
                    group.addTask { @MainActor in _ = await PerfActions.terminate(identity: one, name: server.title, force: false) }
                }
            }
        }
        let freed = members.filter { !PerfActions.isStillRunning($0.identity) }.reduce(Int64(0)) { $0 + $1.bytes }
        return Outcome(stopped: 1, bytes: freed, behind: rest.filter(PerfActions.isStillRunning).count)
    }

    struct Outcome: Sendable {
        var stopped = 0, bytes: Int64 = 0, busy = 0
        /// Ended by themselves since they were listed.
        var gone = 0
        /// Servers, and programs a stopped server had started, that did not quit when asked.
        var left = 0, behind = 0

        mutating func add(_ other: Outcome) {
            stopped += other.stopped; bytes += other.bytes; busy += other.busy; gone += other.gone; left += other.left; behind += other.behind
        }

        var sentence: String {
            var parts: [String] = []
            if stopped > 0 { parts.append("Stopped \(stopped) server\(stopped == 1 ? "" : "s") that held \(fmt(bytes)).") }
            if behind > 0 { parts.append("\(behind) program\(behind == 1 ? "" : "s") started by \(stopped == 1 ? "it" : "them") kept running.") }
            if gone > 0 { parts.append("\(gone) had already stopped.") }
            if busy > 0 { parts.append("\(busy) \(busy == 1 ? "is" : "are") in use and kept running.") }
            if left > 0 { parts.append("\(left) \(left == 1 ? "has" : "have") not stopped yet.") }
            return parts.joined(separator: " ")
        }
    }

    /// Sets a reading directly, for checks and drawings.
    func seed(_ ledger: Ledger, outcome: String? = nil) { take(ledger); self.outcome = outcome }
}
