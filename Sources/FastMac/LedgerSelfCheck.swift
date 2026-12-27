import Darwin
import Foundation

/// The ledger decides what is counted to a project and which servers may be stopped. A
/// mistake in the first misleads; a mistake in the second stops something in use. The rules
/// run on made-up processes, the kernel readers on this process, and stopping on programs
/// started here.
enum LedgerSelfCheck {
    static func run() -> [String] {
        var out: [String] = []
        func check(_ ok: Bool, _ what: String, _ detail: String = "") { out.append("\(ok ? "PASS" : "FAIL")  \(what)\(ok || detail.isEmpty ? "" : ": \(detail)")") }
        rules(check)
        projects(check)
        kernel(check)
        MainActor.assumeIsolated { monitor(check); stopping(check) }
        return out
    }

    private typealias Check = (Bool, String, String) -> Void
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let mib: Int64 = 1 << 20

    private static func process(_ pid: pid_t, _ parent: pid_t, _ path: String, folder: String?, mib size: Int64 = 100, hoursAgo: Double = 5,
                                cpu: Double = 1, ports: [Int] = [], connected: [Int] = [], links: [Ledger.Link] = []) -> Ledger.Process {
        let started = now.timeIntervalSince1970 - hoursAgo * 3_600
        return Ledger.Process(identity: ProcessIdentity(pid: pid, uid: getuid(), startedSeconds: UInt64(started), startedMicroseconds: UInt64(pid), path: path),
                              parent: parent, folder: folder, bytes: size * mib, cpu: cpu, ports: ports,
                              links: links + connected.map { .init(kind: .here, own: UInt64($0), other: 60_000) })
    }

    private static func rules(_ check: (Bool, String, String) -> Void) {
        let game = "/h/me/Game", site = "/h/me/Site", copy = game + "/.claude/worktrees/bikes"
        let node = "/opt/homebrew/bin/node", claude = "/h/me/Library/Application Support/Claude/claude-code/2/claude.app/Contents/MacOS/claude"
        let all = [
            process(10, 1, "/Applications/Claude.app/Contents/MacOS/Claude", folder: "/", mib: 300, hoursAgo: 50),
            process(11, 10, claude, folder: game, mib: 700, hoursAgo: 40),
            process(12, 11, "/bin/zsh", folder: copy, mib: 2, hoursAgo: 30),
            process(13, 12, node, folder: copy, mib: 80, hoursAgo: 30),                                   // npm run preview
            process(14, 13, node, folder: copy, mib: 900, hoursAgo: 30, ports: [5173]),
            process(15, 14, "/h/me/Game/node_modules/esbuild/bin/esbuild", folder: copy, mib: 50, hoursAgo: 30),
            process(16, 11, node, folder: game, mib: 60, hoursAgo: 40, ports: [9000]),                     // the session's own helper
            process(17, 10, node, folder: "/h/me", mib: 40, hoursAgo: 49),                                 // a helper of the app
            process(20, 1, "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal", folder: "/", mib: 90, hoursAgo: 60),
            process(21, 20, "/bin/zsh", folder: site, mib: 3, hoursAgo: 60),
            process(22, 21, node, folder: site, mib: 500, hoursAgo: 20, ports: [3000]),
            process(23, 22, node, folder: site, mib: 400, hoursAgo: 20, ports: [3000], connected: [3000]),   // its worker
            process(24, 21, "/h/me/Library/Caches/ms-playwright/chromium-1/Chromium.app/Contents/MacOS/Chromium", folder: "/", mib: 200, hoursAgo: 1, ports: [9222]),
            process(25, 24, "/h/me/Library/Caches/ms-playwright/chromium-1/Chromium.app/Contents/Frameworks/Chromium Helper.app/Contents/MacOS/Chromium Helper", folder: "/", mib: 100, hoursAgo: 1),
            process(30, 1, node, folder: "/h/me/Gone/.claude/worktrees/old", mib: 600, hoursAgo: 0.2, ports: [8080]),
            process(31, 1, node, folder: game, mib: 100, hoursAgo: 0.5, ports: [5200]),                    // just started
            process(40, 1, "/opt/homebrew/bin/postgres", folder: "/opt/homebrew/var/postgres", mib: 70, hoursAgo: 90, ports: [5432]),
            process(41, 1, "/usr/libexec/rapportd", folder: "/", mib: 5, hoursAgo: 90, ports: [49_152]),
            process(50, 51, "/usr/bin/tail", folder: "/", mib: 1, hoursAgo: 9), process(51, 1, node, folder: game, mib: 1, hoursAgo: 1),   // 51 was reused: younger than its "child"
        ]
        let ledger = Ledger.build(all, home: "/h/me", now: now, project: { folder in
            [game, site, "/h/me/Gone"].first { folder == $0 || folder.hasPrefix($0 + "/") }
        }, isGone: { $0.contains("/Gone") })
        func owner(_ name: String) -> Ledger.Owner? { ledger.owners.first { $0.name == name } }
        func pids(_ name: String) -> [pid_t] { owner(name)?.processes.map(\.identity.pid).sorted() ?? [] }

        check(ledger.total == all.reduce(0) { $0 + $1.bytes }, "every byte is counted once", "\(ledger.total)")
        check(pids("Game") == [11, 12, 13, 14, 15, 16, 31, 51], "a session, its copy and all they start count to the project", "\(pids("Game"))")
        check(pids("Claude") == [10, 17], "an app keeps its own helpers, not the session it runs for a project", "\(pids("Claude"))")
        check(pids("Site") == [21, 22, 23, 24, 25] && pids("Terminal") == [20], "work in a terminal counts to its project, test browsers too", "\(pids("Site"))")
        check(pids("Everything else") == [40, 41, 50], "the rest stays together, and a reused process number adopts nothing", "\(pids("Everything else"))")
        check(owner("Game")?.detail == "1 Claude Code session, 2 servers, 5 other programs", "says what the project runs", owner("Game")?.detail ?? "missing")
        check(owner("Site")?.detail == "1 server, 1 test browser, 2 other programs", "counts a browser once, not each helper", owner("Site")?.detail ?? "missing")
        check(owner("Claude")?.detail == "2 processes", "an app is just its processes", owner("Claude")?.detail ?? "missing")
        check(ledger.owners.map(\.bytes) == ledger.owners.map(\.bytes).sorted(by: >), "largest first", "")

        func server(_ port: Int) -> Ledger.Server? { ledger.servers.first { $0.ports.contains(port) } }
        check(Set(ledger.servers.flatMap(\.ports)) == [5173, 3000, 8080, 5200], "lists servers in projects, not databases, system services, test browsers or a session's helpers", "\(ledger.servers.flatMap(\.ports))")
        check(ledger.servers.filter { $0.ports == [3000] }.map(\.process.identity.pid) == [22], "a server and the worker sharing its port are one entry", "")
        check(server(5173)?.bytes == 950 * mib && server(3000)?.bytes == 900 * mib, "a server's size includes what it started", "")
        check(server(5173)?.title == "Game, bikes" && server(3000)?.title == "Site", "names the project and the copy", server(5173)?.title ?? "")
        check(server(5173)?.isIdle(now: now) == true && server(5173)?.sessionIsOpen == true, "30 hours up with nothing connected is idle", "")
        check(ledger.servers.allSatisfy { !$0.isChosen(now: now) }, "but none is chosen before FastMac has watched it", "")
        check(server(3000)?.isIdle(now: now) == false && server(3000)?.connections == 1, "a connection to the worker keeps the server busy", "")
        check(server(5200)?.isIdle(now: now) == false, "a server started half an hour ago is left alone", "")
        check(server(8080)?.isIdle(now: now) == true, "a server whose folder was deleted counts as idle at once", "")
        check(server(8080)?.detail(now: now) == "node on port 8080. Up 12 minutes, nothing connected. Its folder was deleted.", "says so", server(8080)?.detail(now: now) ?? "")
        check(server(5173)?.detail(now: now) == "node on port 5173. Up 30 hours, nothing connected. Started by a session that is still open.", "says who still has it", server(5173)?.detail(now: now) ?? "")

        // Agents whose file is not called like them.
        let updated = process(70, 1, "/h/me/.local/share/claude/versions/2.1.331", folder: game), cursor = process(71, 1, "/h/me/.local/share/cursor-agent/versions/2026.12.01/node", folder: game)
        check(updated.agent == "Claude Code" && cursor.agent == "Cursor agent" && process(72, 1, node, folder: game).agent == nil, "knows agents that keep themselves in a folder of versions", "")
        var npm = process(73, 1, node, folder: game); npm.agentInside = "Claude Code"
        let through = [npm, process(74, 73, "/bin/zsh", folder: game), process(75, 74, node, folder: game, ports: [4_000]), process(76, 73, node, folder: game, ports: [4_001])]
        let found = Ledger.build(through, home: "/h/me", now: now, project: { _ in game }, isGone: { _ in false })
        check(found.servers.map(\.ports) == [[4_000]] && found.servers[0].sessionIsOpen && found.owners.first?.detail == "1 Claude Code session, 1 server, 2 other programs",
              "an agent run by node keeps its own helpers, and what it started through a shell is a server", found.owners.first?.detail ?? "")

        // Who counts as a visitor, for a server that is several programs.
        func family(_ outer: [Ledger.Link], _ inner: [Ledger.Link], more: [Ledger.Process] = []) -> Ledger.Server? {
            Ledger.build([process(60, 1, node, folder: game, cpu: 3, ports: [8_787], links: outer), process(61, 60, "/x/workerd", folder: game, cpu: 4, ports: [8_789, 9_230], links: inner)] + more,
                         home: "/h/me", now: now, project: { _ in game }, isGone: { _ in false }).servers.first
        }
        let toInner = Ledger.Link(kind: .here, own: 50_001, other: 8_789), fromOuter = Ledger.Link(kind: .here, own: 8_789, other: 50_001)
        let own = family([toInner], [fromOuter])
        check(Ledger.build([process(60, 1, node, folder: game, ports: [54_000]), process(61, 60, "/x/workerd", folder: game, ports: [8_789, 54_001])], home: "/h/me", now: now,
                           project: { _ in game }, isGone: { _ in false }).servers.map { [$0.ports, $0.knownPorts] } == [[[8_789, 54_000, 54_001], [8_789]]],
              "a server and what it started are one entry, named by the ports somebody chose", "")
        check(own?.connections == 0 && own?.isIdle(now: now) == true, "its own programs talking to each other are no visitors", "\(own?.connections ?? -1)")
        check(own?.family.count == 2 && own?.cpu == 7 && own?.bytes == 200 * mib, "what it started counts to it, with its memory and its work", "\(own?.cpu ?? -1)")
        check(family([toInner], [fromOuter, .init(kind: .here, own: 9_230, other: 50_002)])?.connections == 1, "someone connected to a part of it is one, on whatever port", "")
        check(family([.init(kind: .away, own: 8_787, other: 50_003)], [])?.connections == 1, "so is a phone on the same network", "")
        check(family([.init(kind: .caller, own: 1 << 60, other: 2 << 60)], [])?.connections == 1, "and a program that opened its socket file", "")
        check(family([.init(kind: .caller, own: 1 << 60, other: 2 << 60)], [.init(kind: .here, own: 2 << 60, other: 1 << 60)])?.connections == 0, "unless that program is one of its own", "")
        let visited = family([.init(kind: .here, own: 8_787, other: 50_011)], [])
        var after = visited
        after?.connections = 0
        check(visited?.visitedAt == now && after?.isIdle(now: now.addingTimeInterval(599)) == false && after?.isIdle(now: now.addingTimeInterval(601)) == true,
              "a server somebody was connected to in the past ten minutes is not idle", "")
        check(after?.detail(now: now).contains("visited just now") == true && after?.detail(now: now.addingTimeInterval(1_500)).contains("last visited 25 minutes ago") == true, "and says when", after?.detail(now: now) ?? "")
        var bot = family([.init(kind: .away, own: 50_004, other: 443)], []), quiet = own
        bot?.quietSince = now.addingTimeInterval(-9_000); quiet?.quietSince = now.addingTimeInterval(-9_000)
        check(quiet?.isChosen(now: now) == true && quiet?.detail(now: now).contains("nobody seen for 2 hours") == true, "after an hour of nothing it is chosen", "")
        check(bot?.isIdle(now: now) == true && bot?.isChosen(now: now) == false && bot?.detail(now: now).contains("uses the network by itself") == true, "a tunnel or a bot is listed, never chosen", bot?.detail(now: now) ?? "")
        check([30, 5_000, 7_300, 100_000, 200_000].map(Ledger.span) == ["1 minute", "1 hour", "2 hours", "27 hours", "2 days"], "says how long in plain words", "\([30, 5_000, 7_300, 100_000, 200_000].map(Ledger.span))")
    }

    private static func projects(_ check: (Bool, String, String) -> Void) {
        let home = NSTemporaryDirectory() + "fastmac-ledger-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: home) }
        let fm = FileManager.default
        for folder in ["Game/.git/worktrees/bikes", "Game/src/deep", "bikes-copy/src", "Loose/lib", "plain/x"] { try? fm.createDirectory(atPath: home + "/" + folder, withIntermediateDirectories: true) }
        try? "gitdir: \(home)/Game/.git/worktrees/bikes\n".write(toFile: home + "/bikes-copy/.git", atomically: true, encoding: .utf8)
        try? "{}".write(toFile: home + "/Loose/package.json", atomically: true, encoding: .utf8)
        try? "{}".write(toFile: home + "/Game/src/package.json", atomically: true, encoding: .utf8)
        func project(_ folder: String) -> String? { Ledger.project(of: home + "/" + folder, home: home).map { String($0.dropFirst(home.count + 1)) } }
        check(project("Game/src/deep") == "Game", "a repository is the project, whatever package sits inside it", "\(project("Game/src/deep") ?? "nil")")
        check(project("bikes-copy/src") == "Game", "a git worktree counts to the project it was made from", "\(project("bikes-copy/src") ?? "nil")")
        check(project("Game/.claude/worktrees/gone/src") == "Game", "so does an agent's copy, even after it was deleted", "")
        check(project("Loose/lib") == "Loose", "a package without git is a project too", "")
        check(project("plain/x") == nil && Ledger.project(of: home, home: home) == nil && Ledger.project(of: "/usr/lib", home: home) == nil, "other folders, home itself and the system are not", "")
        check(Ledger.copyName(home + "/Game/.claude/worktrees/bikes/src", project: home + "/Game") == "bikes"
              && Ledger.copyName(home + "/Game/src", project: home + "/Game") == nil && Ledger.copyName(home + "/bikes-copy", project: home + "/Game") == "bikes-copy", "names the copy, and only when there is one", "")
        check(Ledger.installedApp("/opt/homebrew/Frameworks/Python.framework/Versions/3/Resources/Python.app/Contents/MacOS/Python") == nil
              && Ledger.installedApp("/Applications/Safari.app/Contents/MacOS/Safari")?.name == "Safari"
              && Ledger.installedApp("/Users/me/Applications/Chat.app/Contents/MacOS/Chat")?.name == "Chat", "Python's own bundle is a tool, not an app", "")
    }

    /// Listens on a free port of this Mac's own loopback address.
    private static func listener() -> (fd: Int32, port: Int)? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) == 0 && listen(fd, 4) == 0 && getsockname(fd, $0, &size) == 0 }
        }
        guard ok else { close(fd); return nil }
        return (fd, Int(address.sin_port.byteSwapped))
    }

    private static func connect(to port: Int) -> Int32? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1"); address.sin_port = in_port_t(port).byteSwapped
        let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
        guard ok else { close(fd); return nil }
        return fd
    }

    /// A socket file somebody has just opened: the end that answers and the end that called.
    private static func socketFile(_ path: String) -> (answers: Int32, calls: Int32)? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX); address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Array(path.utf8)) }
        let answers = socket(AF_UNIX, SOCK_STREAM, 0), calls = socket(AF_UNIX, SOCK_STREAM, 0), size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let ok = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(answers, $0, size) == 0 && listen(answers, 4) == 0 && Darwin.connect(calls, $0, size) == 0 } }
        guard ok else { close(answers); close(calls); return nil }
        return (answers, calls)
    }

    private static func kernel(_ check: (Bool, String, String) -> Void) {
        guard let (server, port) = listener() else { check(false, "could open a port for the test", ""); return }
        defer { close(server) }
        let quiet = Ledger.sockets(getpid())
        func taken(_ found: (ports: [Int], links: [Ledger.Link])) -> [Ledger.Link] { found.links.filter { $0.own == UInt64(port) } }
        check(quiet.ports.contains(port) && taken(quiet).isEmpty, "finds a port this process listens on", "\(quiet)")
        guard let client = connect(to: port) else { check(false, "could connect for the test", ""); return }
        let visitor = accept(server, nil, nil)
        let busy = Ledger.sockets(getpid())
        check(taken(busy).map(\.kind) == [.here], "sees that someone connected", "\(busy)")
        check(busy.links.contains { $0.other == UInt64(port) && $0.own == taken(busy).first?.other }, "and both ends when both are in reach", "\(busy)")
        close(client); close(visitor)

        // An agent run by node is known by its title, which is the first thread's name.
        var name = [CChar](repeating: 0, count: 64)
        pthread_getname_np(pthread_self(), &name, name.count)
        pthread_setname_np("claude"); let agent = Ledger.agentByTitle(getpid())
        pthread_setname_np("npm exec claude"); let other = Ledger.agentByTitle(getpid())
        pthread_setname_np(name)
        check(agent == "Claude Code" && other == nil, "knows an agent by the title it gave itself, and only by the whole title", "\(agent ?? "nil") \(other ?? "nil")")

        // A socket file, and a port nobody can be seen to connect to.
        let file = NSTemporaryDirectory() + "fastmac-\(getpid()).sock"
        if let (answers, calls) = socketFile(file) {
            let taker = accept(answers, nil, nil)
            let links = Ledger.sockets(getpid()).links, caller = links.first { $0.kind == .caller }
            check(caller != nil && links.contains { $0.kind == .here && $0.own == caller?.other && $0.other == caller?.own }, "sees who opened a socket file, from both ends", "\(links)")
            close(taker); close(calls); close(answers); unlink(file)
        } else { check(false, "could open a socket file for the test", "") }
        let before = Ledger.sockets(getpid()).links.filter { $0.kind == .away }.count, udp = socket(AF_INET, SOCK_DGRAM, 0)
        var any = sockaddr_in(); any.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); any.sin_family = sa_family_t(AF_INET); any.sin_addr.s_addr = inet_addr("127.0.0.1")
        _ = withUnsafePointer(to: &any) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(udp, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        check(Ledger.sockets(getpid()).links.filter { $0.kind == .away }.count == before + 1, "an open UDP port counts as using the network", "")
        close(udp)
        let me = Ledger.usage(getpid())
        check((me?.bytes ?? 0) > mib && (me?.cpu ?? 0) > 0 && (me?.cpu ?? 0) < 600, "reads this process's own footprint and CPU time", "\(String(describing: me))")
        let start = Date()
        let real = Ledger.read()
        let took = Date().timeIntervalSince(start) * 1_000
        check(real.owners.flatMap(\.processes).contains { $0.identity.pid == getpid() }, "a real reading includes this process", "")
        check(took < 2_000, "a real reading is quick", String(format: "%.0f ms", took))
        let begun = Date()
        _ = Ledger.visited(real.servers)
        check(Date().timeIntervalSince(begun) < 0.5, "looking who is connected is quicker still", String(format: "%.1f ms for %d servers", Date().timeIntervalSince(begun) * 1_000, real.servers.count))
    }

    @MainActor
    private static func monitor(_ check: (Bool, String, String) -> Void) {
        /// A server and one program it started, as found at a minute.
        func reading(_ minute: Double, cpu: Double = 10, connected: [Int] = [], links: [Ledger.Link] = [], part: pid_t = 8, partCPU: Double = 1) -> Ledger {
            var ledger = Ledger.build([process(7, 1, "/bin/node", folder: "/h/me/Game", hoursAgo: 5, cpu: cpu, ports: [80], connected: connected, links: links),
                                       process(part, 7, "/bin/node", folder: "/h/me/Game", hoursAgo: 5, cpu: partCPU)],
                                      home: "/h/me", now: now.addingTimeInterval(minute * 60), project: { _ in "/h/me/Game" }, isGone: { _ in false })
            ledger.at = now.addingTimeInterval(minute * 60)
            return ledger
        }
        /// Two quiet minutes, then whatever comes next.
        func after(_ what: (LedgerMonitor) -> Void) -> Double {
            let monitor = LedgerMonitor(read: nil)
            for minute in 0...2 { monitor.take(reading(Double(minute))) }
            what(monitor)
            return monitor.ledger!.at.timeIntervalSince(monitor.ledger!.servers[0].quietSince!)
        }
        let long = LedgerMonitor(read: nil)
        for minute in 0...120 {
            long.take(reading(Double(minute), cpu: 10 + Double(minute) * 0.02))
            for second in [10.0, 20, 30, 40, 50] { long.note([], at: now.addingTimeInterval(Double(minute) * 60 + second)) }
        }
        let server = long.ledger!.servers[0], end = now.addingTimeInterval(7_200)
        check(server.isChosen(now: end) && server.detail(now: end).contains("nobody seen for 2 hours"), "a server that hardly runs is chosen after an hour, and the list says for how long", server.detail(now: end))
        check(after { _ in } == 120, "the watch counts from the first look", "")
        check(after { $0.take(reading(3, cpu: 15)) } == 0, "work in between starts the count again", "")
        check(after { $0.take(reading(3, partCPU: 5)) } == 0, "so does work in something it started", "")
        check(after { $0.take(reading(3, part: 9, partCPU: 0)) } == 0, "so does starting something new, even when less time adds up than before", "")
        check(after { $0.take(reading(3, connected: [80])) } == 0, "so does a visitor", "")
        check(after { $0.take(reading(3, links: [.init(kind: .away, own: 50_001, other: 443)])); $0.take(reading(4)) } == 60, "so does a connection of its own, also once that has ended", "")
        var seen: Date?
        let gone = after {
            $0.note([$0.ledger!.servers[0].id], at: now.addingTimeInterval(140))
            $0.take(reading(3)); seen = $0.ledger!.servers[0].visitedAt
        }
        check(gone == 40 && seen == now.addingTimeInterval(140), "so does somebody seen between two readings", "\(gone)")
        check(after { $0.take(reading(600)) } == 0, "after a night asleep it starts again: nobody watched", "")
    }

    /// Only programs started here are ever stopped.
    @MainActor
    private static func stopping(_ check: (Bool, String, String) -> Void) {
        func start(_ path: String, _ arguments: [String]) -> Foundation.Process? {
            let child = Foundation.Process()
            child.executableURL = URL(fileURLWithPath: path); child.arguments = arguments
            child.standardInput = Pipe(); child.standardOutput = FileHandle.nullDevice; child.standardError = FileHandle.nullDevice
            return (try? child.run()) == nil ? nil : child
        }
        func wait(_ seconds: Double = 6, _ what: () -> Bool) { let end = Date().addingTimeInterval(seconds); while !what(), Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) } }
        // All at once, so that no two are the same.
        let free = (0..<4).compactMap { _ in listener() }
        free.forEach { close($0.fd) }
        guard free.count == 4 else { check(false, "could pick ports for the test", ""); return }
        let ports = free.map(\.port)
        func answers(_ port: Int, _ more: String = "") -> Foundation.Process? { start("/usr/bin/nc", ["-l" + more, "127.0.0.1", "\(port)"]) }
        guard let idle = start("/bin/sleep", ["60"]), let kept = start("/bin/sleep", ["60"]), let used = answers(ports[0]),
              // This one does not answer itself. A program it started does, on a port its entry never named.
              let outer = start("/bin/sh", ["-c", "/usr/bin/nc -l 127.0.0.1 \(ports[1]); exit 0"]),
              let left = answers(ports[2], "k"), let byHand = answers(ports[3], "k"),
              // These two go when asked, but leave something they started behind. The second one's will not quit.
              let parent = start("/bin/sh", ["-c", "/bin/sleep 60 & exec /bin/sleep 61"]),
              let stubborn = start("/bin/sh", ["-c", "trap '' TERM; /bin/sleep 7 & trap - TERM; exec /bin/sleep 61"]),
              let worked = start("/bin/sleep", ["60"]), let workedByHand = start("/bin/sleep", ["60"]) else { check(false, "could start programs for the test", ""); return }
        let all = [idle, kept, used, outer, left, byHand, parent, stubborn, worked, workedByHand]
        defer { for child in all where child.isRunning { child.terminate() } }
        func identity(_ child: Foundation.Process) -> ProcessIdentity? { ProcessIdentity.capture(pid: child.processIdentifier) }
        func isListening(_ port: Int) -> Bool { Ledger.processes().contains { $0.ports.contains(port) } }
        wait { ports.allSatisfy(isListening) && [parent, stubborn].allSatisfy { identity($0)?.path == "/bin/sleep" } }

        // The list is made while nothing is connected.
        let tree = Ledger.Tree(Ledger.processes()), long = Date().addingTimeInterval(-90_000)
        func entry(_ child: Foundation.Process) -> Ledger.Server? {
            guard let identity = identity(child), let process = tree.group(identity).members.first(where: { $0.identity == identity }) else { return nil }
            var server = Ledger.Server(process: process, project: "Game", copy: nil, folderIsGone: true, sessionIsOpen: false).seen(tree.group(identity), at: Date())
            server.quietSince = long
            return server
        }
        var servers = all.compactMap(entry)
        // As if these two had worked for ten seconds since the list was made.
        for index in servers.indices.suffix(2) { servers[index].cpu -= 10 }
        guard servers.count == all.count else { check(false, "could identify the test programs", "\(servers.count)"); return }
        let behind = (servers[6].family.union(servers[7].family)).subtracting([servers[6].id, servers[7].id])
        defer { for one in behind where PerfActions.isStillRunning(one) { kill(one.pid, SIGKILL) } }
        check(behind.count == 2 && servers[3].family.count == 2, "sees what each of them started", "\(behind.count), \(servers[3].family.count)")
        let monitor = LedgerMonitor(read: nil)
        monitor.seed(Ledger(at: Date(), owners: [], servers: servers))
        monitor.toggle(servers[1])
        for one in [5, 9] { monitor.toggle(servers[one]); monitor.toggle(servers[one]) }          // out and in again: now a person ticked it
        check(monitor.chosen.map(\.id) == servers.map(\.id).filter { $0 != servers[1].id }, "a server can be left out by hand", "")

        // A look while somebody is connected to two of them, who then hangs up.
        let short = ports[2...].compactMap(connect)
        wait { Ledger.visited(servers).count == 2 }
        let seen = Ledger.visited(servers)
        monitor.note(seen, at: Date())
        short.forEach { close($0) }
        wait { Ledger.visited(servers).isEmpty }
        check(seen == [servers[4].id, servers[5].id] && Ledger.visited(servers).isEmpty, "a look finds who is connected to a real server, and nobody once they hung up", "\(seen.count)")
        check(monitor.chosen.map(\.id) == [0, 2, 3, 6, 7, 8, 9].map { servers[$0].id }, "a server with a visitor a moment ago is no longer offered, ticked by hand or not", "")

        // Then two pages are opened, which the list does not know yet.
        let visitors = [connect(to: ports[0]), connect(to: ports[1])]
        defer { for case let visitor? in visitors { close(visitor) } }  // hanging up ends the inner program too
        usleep(100_000)
        monitor.stopChosen(); monitor.stopChosen()
        check(monitor.stopping, "stopping starts at once, and only once", "")
        wait(12) { !monitor.stopping }
        check(!idle.isRunning, "the idle one has stopped", "")
        check(kept.isRunning, "the one left out still runs", "")
        check(used.isRunning && visitors[0] != nil, "the one someone connected to since was left alone", "")
        check(outer.isRunning && visitors[1] != nil, "so was the one where the visitor is at a program it started", "")
        check(left.isRunning && byHand.isRunning, "and the two that had a visitor", "")
        check(worked.isRunning && !workedByHand.isRunning, "one FastMac ticked has to be unused still, one a person ticked only needs to have no visitor", "")
        check(!parent.isRunning && !PerfActions.isStillRunning(behind.first { servers[6].family.contains($0) }!), "what a server leaves behind is asked to quit too", "")
        check(!stubborn.isRunning && PerfActions.isStillRunning(behind.first { servers[7].family.contains($0) }!), "nothing is forced", "")
        let said = monitor.outcome ?? "nothing"
        check(said.hasPrefix("Stopped 4 servers that held ") && said.hasSuffix(". 1 program started by them kept running. 3 are in use and kept running."), "and it says exactly that", said)
        monitor.stop([servers[0]])
        wait { !monitor.stopping }
        check(monitor.outcome == "1 had already stopped.", "one that ended before it was asked is not counted as stopped", monitor.outcome ?? "nothing")
        check(LedgerMonitor.Outcome(stopped: 1, bytes: 500 * mib, left: 1).sentence == "Stopped 1 server that held \(fmt(500 * mib)). 1 has not stopped yet.", "a server that needs longer is not counted as stopped", "")
    }
}
