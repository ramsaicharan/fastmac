import Foundation
import ServiceManagement

/// `fastmac clean`, `fastmac servers` and `fastmac status`: the app's own rules, for a terminal
/// or a coding agent. Each one only reads and lists. `--yes` deletes and `--stop` stops, and
/// both look at every item again first, exactly as the app does. `fastmac login` is the switch
/// in Settings.
enum Command {
    static let usage = """
    fastmac status                 what fills this Mac: free space, swap, memory by project
    fastmac clean                  list files that can go, deleting nothing
    fastmac clean --yes            delete what the list marks [x], for good (not to the Trash)
    fastmac clean --only npm,tests [--yes]    only these, by the names in the list
    fastmac servers                list servers in your projects, stopping nothing
    fastmac servers --stop 5173,4173          stop the servers on these ports, unless one is in use
    fastmac login on               open FastMac when you log in; "off" ends that
    Add --json to any of them for output a program can read.
    """

    struct Options: Equatable {
        enum Name: String { case clean, servers, status, login, help }
        var name = Name.help
        var acts = false
        var json = false
        var only: [String]?
        var ports: [Int] = []
        var opensAtLogin: Bool?
    }

    struct Mistake: Error, Equatable { let text: String }

    /// Every other word is refused. A mistyped `--only` must never end in deleting everything.
    static func parse(_ words: [String]) throws -> Options {
        var options = Options(), rest = words.dropFirst()
        guard let name = words.first.map({ ["-h", "--help"].contains($0) ? "help" : $0 }).flatMap(Options.Name.init(rawValue:)) else {
            throw Mistake(text: "fastmac does not know \"\(words.first ?? "")\".")
        }
        options.name = name
        while let word = rest.popFirst() {
            switch (name, word) {
            case (.clean, "--yes"): options.acts = true
            case (.servers, _) where word == "--stop" || word.hasPrefix("--stop="):
                // A command cannot have watched a server for an hour, so it never chooses one.
                let value = word == "--stop" ? rest.popFirst() ?? "" : String(word.dropFirst("--stop=".count))
                let ports = value.split(separator: ",").map { Int($0.trimmingCharacters(in: .whitespaces)) }
                guard !ports.isEmpty, !ports.contains(nil) else {
                    throw Mistake(text: "--stop needs the ports to stop, such as --stop 5173,4173. \"fastmac servers\" lists them.")
                }
                options.acts = true
                options.ports += ports.compactMap { $0 }
            case (.clean, _) where word == "--only" || word.hasPrefix("--only="):
                let value = word == "--only" ? rest.popFirst() ?? "" : String(word.dropFirst("--only=".count))
                let names = value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                guard !names.isEmpty, !value.hasPrefix("-") else { throw Mistake(text: "--only needs names, such as --only npm,tests.") }
                if let odd = names.first(where: { !known.contains($0) }) {
                    throw Mistake(text: "There is no \"\(odd)\" to clean. The names are \(known.sorted().joined(separator: ", ")).")
                }
                options.only = (options.only ?? []) + names
            case (.login, _) where options.opensAtLogin == nil && ["on", "off"].contains(word): options.opensAtLogin = word == "on"
            case (_, "--json") where name != .help: options.json = true
            default: throw Mistake(text: "\"fastmac \(name.rawValue)\" does not know \"\(word)\".")
            }
        }
        return options
    }

    /// What the commands touch, so checks can hand in their own.
    struct Tools {
        var look: () -> [CleanItem] = { Cleaner.look() }
        var clean: ([CleanItem]) -> Cleaner.Report = { Cleaner.clean($0) }
        var free: () -> (free: Int64, total: Int64) = { MemoryProbe.diskFree() }
        var swap: () -> Int64 = { MemoryProbe.sample().swapUsed }
        var ledger: () -> Ledger = { Ledger.read() }
        var stop: ([Ledger.Server]) -> String = Command.stop
        var lastLook: () -> CleanSummary? = { StorageWatchState.load().clean }
        var login: (Bool?) throws -> SMAppService.Status = Command.login
        var now: () -> Date = { Date() }
    }

    /// nil when the app was started normally rather than with a command.
    static func run(_ arguments: [String], tools: Tools = Tools(), out: (String) -> Void = { print($0) }) -> Int32? {
        let words = Array(arguments.dropFirst())
        let calledByName = (arguments.first as NSString?)?.lastPathComponent == "fastmac"
        guard let first = words.first else {
            guard calledByName else { return nil }
            out(usage)
            return 0
        }
        guard calledByName || Options.Name(rawValue: first) != nil else { return nil }
        do {
            let options = try parse(words)
            switch options.name {
            case .help: out(usage)
            case .clean: clean(options, tools, out)
            case .servers: servers(options, tools, out)
            case .status: status(options, tools, out)
            case .login: return login(options, tools, out)
            }
            return 0
        } catch {
            out(((error as? Mistake)?.text ?? "\(error)") + "\n\n" + usage)
            return 64
        }
    }

    // MARK: clean

    static let known: Set<String> = Set(CacheRule.all.map(\.id)).union(["tests", "versions", Cleaner.profilesID, Cleaner.otherProfilesID, "trash"])

    /// "cache:npm" and "tests:/Users/…/Game" are "npm" and "tests" here.
    static func name(_ item: CleanItem) -> String {
        item.id.hasPrefix("cache:") ? String(item.id.dropFirst(6)) : String(item.id.prefix { $0 != ":" })
    }

    private struct CleanReply: Encodable {
        struct Item: Encodable { let name, title, why: String; let bytes: Int64; let files: Int; let chosen: Bool; let blocked: String? }
        let items: [Item]
        let chosenBytes: Int64
        let deleted: Bool
        var deletedBytes: Int64?
        var deletedFiles: Int?
        var refused: [String]?
        let freeBytes: Int64
    }

    private static func clean(_ options: Options, _ tools: Tools, _ out: (String) -> Void) {
        let items = tools.look()
        func isChosen(_ item: CleanItem) -> Bool { item.blocked == nil && (options.only.map { $0.contains(name(item)) } ?? item.ticked) }
        let chosen = items.filter(isChosen), bytes = chosen.reduce(Int64(0)) { $0 + $1.bytes }
        let report = options.acts && !chosen.isEmpty ? tools.clean(chosen) : nil
        if options.json {
            return out(json(CleanReply(
                items: items.map { .init(name: name($0), title: $0.title, why: $0.detail, bytes: $0.bytes, files: $0.count, chosen: isChosen($0), blocked: $0.blocked) },
                chosenBytes: bytes, deleted: (report?.count ?? 0) > 0, deletedBytes: report?.bytes, deletedFiles: report?.count, refused: report?.refused, freeBytes: tools.free().free)))
        }
        for item in items {
            let why = item.blocked ?? item.detail
            out(row(isChosen(item) ? "x" : item.blocked == nil ? " " : "-", item.bytes, name(item).padded(like: items.map(name)), "\(item.title). \(why)" + (why.hasSuffix(".") ? "" : ".")))
        }
        for missing in (options.only ?? []) where !items.contains(where: { name($0) == missing }) { out("Nothing to clean for \(missing).") }
        if let report {
            out("\(report.sentence) \(fmt(tools.free().free)) free now.")
        } else if chosen.isEmpty {
            out(items.isEmpty ? "Nothing to clean." : "Nothing is marked [x]. Choose by name: fastmac clean --only \(name(items[0]))")
        } else {
            let same = (["fastmac clean"] + (options.only.map { ["--only " + $0.joined(separator: ",")] } ?? []) + ["--yes"]).joined(separator: " ")
            out("Nothing was deleted. This deletes what is marked [x], \(fmt(bytes)), for good and not to the Trash: \(same)")
        }
    }

    // MARK: servers

    private struct ServersReply: Encodable {
        struct Server: Encodable { let project, about: String; let pid: Int32; let ports: [Int]; let bytes: Int64; let connections: Int; let idle: Bool }
        let servers: [Server]
        var outcome: String?
    }

    private static func servers(_ options: Options, _ tools: Tools, _ out: (String) -> Void) {
        let now = tools.now(), all = tools.ledger().servers.sorted { $0.bytes > $1.bytes }, idle = all.filter { $0.isIdle(now: now) }
        let chosen = all.filter { !Set($0.ports).isDisjoint(with: options.ports) }
        let missing = options.ports.filter { port in !all.contains { $0.ports.contains(port) } }
        let outcome = options.acts ? (missing.map { "No server in your projects answers on port \($0)." } + (chosen.isEmpty ? [] : [tools.stop(chosen)])).joined(separator: " ") : nil
        if options.json {
            return out(json(ServersReply(servers: all.map {
                .init(project: $0.title, about: $0.detail(now: now), pid: $0.process.identity.pid, ports: $0.ports, bytes: $0.bytes,
                      connections: $0.connections, idle: $0.isIdle(now: now))
            }, outcome: outcome)))
        }
        if let outcome { return out(outcome) }
        for server in all { out(row(nil, server.bytes, server.title.padded(like: all.map(\.title)), server.detail(now: now))) }
        if let first = idle.first?.knownPorts.first { out("Nothing was stopped. To stop one, name its port: fastmac servers --stop \(first)") }
        else { out(all.isEmpty ? "No servers are running in your projects." : "All of them are in use or were started within the past hour.") }
    }

    /// Runs the app's own stop and waits for it. It looks at each server again first, then asks
    /// it to quit.
    static func stop(_ servers: [Ledger.Server]) -> String {
        MainActor.assumeIsolated {
            let monitor = LedgerMonitor()
            monitor.stop(servers)
            while monitor.stopping { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
            return monitor.outcome ?? ""
        }
    }

    // MARK: status

    static let worthListing: Int64 = 256 << 20

    private struct StatusReply: Encodable {
        struct Holder: Encodable { let name, about: String; let bytes: Int64 }
        struct Idle: Encodable { let count: Int; let bytes: Int64 }
        struct Cleanable: Encodable { let bytes: Int64; let seenAt: Date }
        let freeBytes, totalBytes, swapBytes: Int64
        let memory: [Holder]
        let idleServers: Idle
        let cleanable: Cleanable?
    }

    private static func status(_ options: Options, _ tools: Tools, _ out: (String) -> Void) {
        let disk = tools.free(), swap = tools.swap(), ledger = tools.ledger(), now = tools.now(), last = tools.lastLook()
        let owners = ledger.owners.filter { $0.kind != .other && $0.bytes >= worthListing }.prefix(5)
        let idle = ledger.servers.filter { $0.isIdle(now: now) }, held = idle.reduce(Int64(0)) { $0 + $1.bytes }
        if options.json {
            return out(json(StatusReply(freeBytes: disk.free, totalBytes: disk.total, swapBytes: swap,
                memory: owners.map { .init(name: $0.name, about: $0.detail, bytes: $0.bytes) }, idleServers: .init(count: idle.count, bytes: held),
                cleanable: last.map { .init(bytes: $0.offered, seenAt: $0.at) })))
        }
        out("Disk    \(fmt(disk.free)) free of \(fmt(disk.total))")
        out("Swap    \(fmt(swap)) of memory moved to this disk")
        for (index, owner) in owners.enumerated() { out((index == 0 ? "Memory  " : "        ") + "\(size(owner.bytes))  \(owner.name): \(owner.detail)") }
        out("Servers " + (idle.isEmpty ? "none idle" : "\(idle.count) idle, holding \(fmt(held)). See: fastmac servers"))
        out("Clean   " + (last.map { "\(fmt($0.offered)) could go \(Ledger.span(now.timeIntervalSince($0.at))) ago. See: fastmac clean" } ?? "not looked yet. See: fastmac clean"))
    }

    // MARK: login

    private struct LoginReply: Encodable { let opensAtLogin, needsApproval: Bool }

    private static func login(_ options: Options, _ tools: Tools, _ out: (String) -> Void) -> Int32 {
        do {
            let status = try tools.login(options.opensAtLogin)
            if options.json { out(json(LoginReply(opensAtLogin: status == .enabled, needsApproval: status == .requiresApproval))); return 0 }
            switch status {
            case .enabled: out("FastMac opens when you log in.")
            case .requiresApproval: out("macOS waits for your approval in System Settings, under General, Login Items.")
            default: out("FastMac does not open when you log in.")
            }
            return 0
        } catch {
            out((error as? Mistake)?.text ?? "macOS refused: \(error.localizedDescription)")
            return 1
        }
    }

    /// Asks macOS, and changes it first when told to.
    static func login(_ enabled: Bool?) throws -> SMAppService.Status {
        try MainActor.assumeIsolated {
            guard Settings.shared.supportsLaunchAtLogin else {
                startAgainInsideTheApp()
                throw Mistake(text: "macOS opens only an app at login, and this program is not inside one.")
            }
            if let enabled { try Settings.shared.setLaunchAtLogin(enabled) }
            return Settings.shared.launchAtLoginStatus
        }
    }

    /// Called through a link, the program does not see the app around it. From its real path it does.
    private static func startAgainInsideTheApp() {
        guard let path = Bundle.main.executablePath, let real = realpath(path, nil) else { return }
        defer { free(real) }
        let inside = String(cString: real)
        if inside != path, inside.contains(".app/Contents/MacOS/") { execv(real, CommandLine.unsafeArgv) }
    }

    // MARK: Output

    private static func row(_ mark: String?, _ bytes: Int64, _ name: String, _ text: String) -> String {
        (mark.map { "[\($0)] " } ?? "") + size(bytes) + "  " + name + "  " + text
    }

    /// Right-aligned, so a column of sizes can be compared.
    private static func size(_ bytes: Int64) -> String {
        let text = fmt(bytes)
        return String(repeating: " ", count: max(0, 10 - text.count)) + text
    }

    private static func json<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

private extension String {
    /// As wide as the widest of these, so what follows lines up.
    func padded(like all: [String]) -> String { padding(toLength: max(count, all.map(\.count).max() ?? 0), withPad: " ", startingAt: 0) }
}
