import Foundation

/// The commands on made-up items, and one real delete in a throwaway home.
enum CommandSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(label)" + (ok || detail.isEmpty ? "" : ": \(detail)"))
        }
        func mistake(_ words: String...) -> String? {
            do { _ = try Command.parse(words); return nil } catch { return (error as? Command.Mistake)?.text }
        }

        // Reading the words
        check("clean alone deletes nothing", (try? Command.parse(["clean"])) == .init(name: .clean))
        check("only --yes deletes", (try? Command.parse(["clean", "--yes"]))?.acts == true)
        check("names can follow --only in both forms",
              (try? Command.parse(["clean", "--only", "npm,tests"]))?.only == ["npm", "tests"] && (try? Command.parse(["clean", "--only=npm", "--only=pip"]))?.only == ["npm", "pip"])
        check("a mistyped flag stops everything", mistake("clean", "--onyl", "npm", "--yes") != nil && mistake("clean", "-y") != nil && mistake("clean", "npm", "--yes") != nil)
        check("--only without a name stops everything", mistake("clean", "--only", "--yes") != nil && mistake("clean", "--only=", "--yes") != nil && mistake("clean", "--only") != nil)
        check("a name that does not exist stops everything, and the names are listed", mistake("clean", "--only", "npm,documents", "--yes")?.contains("trash") == true)
        check("--yes means nothing to servers, and --stop nothing to clean", mistake("servers", "--yes") != nil && mistake("clean", "--stop") != nil)
        check("the browser profiles that may be somebody's own have a name too", (try? Command.parse(["clean", "--only", "other-profiles"]))?.only == ["other-profiles"])
        check("--stop takes ports in both forms", (try? Command.parse(["servers", "--stop", "5173,4173"]))?.ports == [5_173, 4_173] && (try? Command.parse(["servers", "--stop=3000", "--json"]))?.ports == [3_000])
        check("--stop without a port stops nothing", mistake("servers", "--stop")?.contains("needs the ports") == true && mistake("servers", "--stop", "--json") != nil
              && mistake("servers", "--stop=") != nil && mistake("servers", "--stop", "5173,all") != nil)

        check("login takes one of two words, or none to ask", (try? Command.parse(["login", "on"]))?.opensAtLogin == true && (try? Command.parse(["login", "off"]))?.opensAtLogin == false
              && (try? Command.parse(["login"])) == .init(name: .login) && mistake("login", "yes") != nil && mistake("login", "on", "off") != nil && mistake("clean", "on") != nil)

        // When it is a command at all
        var tools = Command.Tools()
        tools.look = { [] }; tools.free = { (10 << 30, 100 << 30) }; tools.swap = { 3 << 30 }; tools.lastLook = { nil }
        func said(_ arguments: [String]) -> (code: Int32?, text: String) {
            var all: [String] = []
            let code = Command.run(arguments, tools: tools) { all.append($0) }
            return (code, all.joined(separator: "\n"))
        }
        let app = "/Applications/FastMac.app/Contents/MacOS/FastMac"
        check("opening the app is not a command", said([app]).code == nil && said([app, "-NSDocumentRevisionsDebugMode", "YES"]).code == nil && said([app, "--dashboard"]).code == nil)
        check("the app's own program understands the commands", said([app, "clean"]).code == 0)
        check("fastmac by itself explains itself", said(["/usr/local/bin/fastmac"]) == (0, Command.usage))
        check("an unknown command is an error", said(["fastmac", "purge"]).code == 64)

        // Opening at login
        var told: [Bool?] = []
        tools.login = { told.append($0); return $0 == false ? .notRegistered : .enabled }
        check("asking about login changes nothing", said(["fastmac", "login"]) == (0, "FastMac opens when you log in.") && told == [nil], "\(told)")
        check("login on and off do what they say", said(["fastmac", "login", "on"]).text.contains("opens when") && said(["fastmac", "login", "off"]).text.contains("does not open") && told == [nil, true, false], "\(told)")
        tools.login = { _ in .requiresApproval }
        check("login says when macOS still waits for a yes", said(["fastmac", "login", "on"]).text.contains("your approval") && said(["fastmac", "login", "--json"]).text.contains("\"needsApproval\" : true"))
        tools.login = { _ in throw Command.Mistake(text: "No.") }
        check("a refusal is an error, not a success", said(["fastmac", "login", "on"]) == (1, "No."))

        // What it lists and what it deletes
        let mib = Int64(1) << 20
        func item(_ id: String, _ kind: CleanItem.Kind, _ size: Int64, ticked: Bool, blocked: String? = nil) -> CleanItem {
            CleanItem(id: id, kind: kind, title: "Title of \(id)", detail: "Why.", place: "/tmp", bytes: size * mib, count: 3, ticked: ticked, blocked: blocked, work: .folders([]))
        }
        var asked: [String] = []
        tools.look = { [item("tests:/w/Game", .testCache, 300, ticked: true), item("cache:chrome", .cache, 900, ticked: true, blocked: "Quit Google Chrome first."), item("cache:npm", .cache, 800, ticked: false)] }
        tools.clean = { items in asked = items.map(\.id); return Cleaner.Report(bytes: items.reduce(0) { $0 + $1.bytes }, count: items.count, cleaned: Set(items.map(\.id))) }
        let listed = said(["fastmac", "clean"])
        check("the list marks what would go, what is left out and what is blocked",
              listed.text.contains("[x]  300.0 MiB  tests") && listed.text.contains("[-]  900.0 MiB  chrome") && listed.text.contains("Quit Google Chrome first.") && listed.text.contains("[ ]  800.0 MiB  npm"), listed.text)
        check("it ends with the exact command that deletes, and has deleted nothing", listed.text.hasSuffix("fastmac clean --yes") && listed.text.contains("300.0 MiB, for good") && asked.isEmpty)
        check("the offered command keeps the chosen names", said(["fastmac", "clean", "--only", "npm"]).text.hasSuffix("fastmac clean --only npm --yes"))
        _ = said(["fastmac", "clean", "--yes"])
        check("--yes takes only what was marked", asked == ["tests:/w/Game"], "\(asked)")
        _ = said(["fastmac", "clean", "--only", "npm", "--yes"])
        check("--only takes the named ones and nothing else", asked == ["cache:npm"], "\(asked)")
        asked = []
        let blocked = said(["fastmac", "clean", "--only", "chrome", "--yes"])
        check("something blocked is never deleted, even by name", asked.isEmpty && blocked.text.contains("Quit Google Chrome first."), blocked.text)
        check("a name with nothing behind it says so", said(["fastmac", "clean", "--only", "pip"]).text.contains("Nothing to clean for pip."))
        let reply = (try? JSONSerialization.jsonObject(with: Data(said(["fastmac", "clean", "--json"]).text.utf8))) as? [String: Any]
        check("--json gives the same list", (reply?["items"] as? [[String: Any]])?.count == 3 && reply?["chosenBytes"] as? Int64 == 300 * mib && reply?["deleted"] as? Bool == false && asked.isEmpty)

        func deleted(_ report: Cleaner.Report) -> Bool? {
            tools.clean = { _ in report }
            let reply = (try? JSONSerialization.jsonObject(with: Data(said(["fastmac", "clean", "--yes", "--json"]).text.utf8))) as? [String: Any]
            return reply?["deleted"] as? Bool
        }
        check("--json says deleted only when something went", deleted(.init(bytes: 5, count: 1, cleaned: ["tests:/w/Game"])) == true && deleted(.init(refused: ["It changed a moment ago."])) == false)

        // Servers
        let now = Date(), gib = Int64(1) << 30
        func server(_ pid: Int32, hours: Double, connections: Int, open: Bool = false) -> Ledger.Server {
            let process = Ledger.Process(identity: ProcessIdentity(pid: pid, uid: 501, startedSeconds: UInt64(now.timeIntervalSince1970 - hours * 3_600), startedMicroseconds: 0, path: "/usr/local/bin/node"), parent: 1, bytes: gib)
            return .init(process: process, project: "Game", copy: nil, ports: [Int(5_000 + pid)], connections: connections, bytes: gib, folderIsGone: false, sessionIsOpen: open)
        }
        var stopped: [Int32] = []
        tools.now = { now }
        tools.stop = { stopped = $0.map(\.process.identity.pid); return "Stopped." }
        tools.ledger = { Ledger(at: now, owners: [.init(kind: .project("/w/Game"), name: "Game", bytes: 5 * gib)], servers: [server(1, hours: 30, connections: 0), server(2, hours: 30, connections: 1), server(3, hours: 0.5, connections: 0), server(4, hours: 30, connections: 0, open: true)]) }
        let shown = said(["fastmac", "servers"])
        check("servers lists all of them and stops none", shown.text.components(separatedBy: "\n").count == 5 && stopped.isEmpty && shown.text.hasSuffix("fastmac servers --stop 5001"), shown.text)
        check("--stop by itself stops nothing", said(["fastmac", "servers", "--stop"]).code == 64 && stopped.isEmpty)
        let some = said(["fastmac", "servers", "--stop", "5004,9999"])
        check("--stop takes the servers on the named ports, and says which port has none", stopped == [4] && some.text == "No server in your projects answers on port 9999. Stopped.", some.text)
        stopped = []
        check("a port nobody uses stops nothing", said(["fastmac", "servers", "--stop", "9999"]).text == "No server in your projects answers on port 9999." && stopped.isEmpty)
        let status = said(["fastmac", "status"]).text
        check("status shows space, swap, memory by project and idle servers",
              status.contains("10.0 GiB free of 100.0 GiB") && status.contains("3.0 GiB of memory moved") && status.contains("5.0 GiB  Game") && status.contains("2 idle, holding 2.0 GiB"), status)

        // One real stop. Both servers belong to this check.
        let gone = Listener(), visited = Listener()
        defer { gone?.end(); visited?.end() }
        if let gone, let visited, let visitor = Listener.connect(to: visited.port) {
            defer { close(visitor) }
            let seen = Ledger.sockets(visited.pid)
            check("a server's port and its visitor are both seen", seen.ports == [visited.port] && seen.links.contains { $0.own == UInt64(visited.port) }, "\(seen)")
            let outcome = Command.stop([gone.server(now), visited.server(now)].compactMap { $0 })
            check("a real idle server is stopped, and one with a visitor keeps running", !gone.isRunning && visited.isRunning, outcome)
            check("it says both", outcome.contains("Stopped 1 server") && outcome.contains("1 is in use and kept running."), outcome)
        } else {
            check("two servers could be started for this check", false)
        }

        // One real delete
        let home = NSTemporaryDirectory() + "fastmac-command-\(UUID().uuidString)", files = FileManager.default
        defer { try? files.removeItem(atPath: home) }
        for path in ["/.npm/_cacache", "/.npm/_npx", "/Documents"] {
            try? files.createDirectory(atPath: home + path, withIntermediateDirectories: true)
            files.createFile(atPath: home + path + "/one.bin", contents: Data(count: 200_000), attributes: [.modificationDate: Date(timeIntervalSinceNow: -30 * 86_400)])
        }
        tools.look = { Cleaner.look(home: home, roots: [], temporary: [], minimumBytes: 1, now: Date(timeIntervalSinceNow: 3_600), includeTrash: false, uses: []) }
        tools.clean = { Cleaner.clean($0, home: home, temporary: [], holding: home + "/holding", now: { Date(timeIntervalSinceNow: 3_600) }, uses: [], log: false, pause: false) }
        _ = said(["fastmac", "clean", "--only", "npm"])
        check("listing a real folder leaves it alone", files.fileExists(atPath: home + "/.npm/_cacache/one.bin"))
        let done = said(["fastmac", "clean", "--only", "npm", "--yes"])
        check("deleting takes that folder's contents and nothing beside it",
              !files.fileExists(atPath: home + "/.npm/_cacache/one.bin") && files.fileExists(atPath: home + "/.npm/_npx/one.bin") && files.fileExists(atPath: home + "/Documents/one.bin") && done.text.contains("Deleted"), done.text)
        return lines
    }

    /// A real server on a port macOS picks, started by the check that uses it.
    private final class Listener {
        private let process = Process(), input = Pipe()
        private(set) var port = 0
        var pid: pid_t { process.processIdentifier }
        var isRunning: Bool { process.isRunning }

        init?() {
            process.executableURL = URL(fileURLWithPath: "/usr/bin/nc")
            process.arguments = ["-lk", "127.0.0.1", "0"]
            process.standardInput = input
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            for _ in 0..<100 {
                if let port = Ledger.sockets(pid).ports.first { self.port = port; return }
                usleep(20_000)
            }
            end()
            return nil
        }

        func server(_ now: Date) -> Ledger.Server? {
            guard let identity = ProcessIdentity.capture(pid: pid) else { return nil }
            return .init(process: .init(identity: identity, parent: getpid(), bytes: 1 << 20), project: "Check", copy: nil, ports: [port],
                         connections: 0, bytes: 1 << 20, folderIsGone: false, sessionIsOpen: false)
        }

        func end() { if process.isRunning { process.terminate() } }

        /// Returns an open connection, once the server has taken it.
        static func connect(to port: Int) -> Int32? {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = in_port_t(port).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            let joined = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard joined == 0 else { close(fd); return nil }
            usleep(200_000)
            return fd
        }
    }
}
