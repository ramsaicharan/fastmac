import Foundation
import UserNotifications

/// When an alert is due and what it says, on made-up readings. Nothing here asks macOS for
/// permission or sends anything.
enum AlertSelfCheck {
    @MainActor static func run() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(label)" + (ok || detail.isEmpty ? "" : ": \(detail)"))
        }
        let gib = Int64(1) << 30, t0 = Date(timeIntervalSince1970: 1_700_000_000)
        func at(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }
        /// Readings every 15 seconds between two moments, swap rising evenly. Returns what became due.
        func feed(_ rules: inout SpaceRules, from: Double, to: Double, free: Double, swap: (Double, Double)?, delivers: Bool = true) -> [SpaceRules.Kind] {
            var due: [SpaceRules.Kind] = []
            for step in 0...Int((to - from) * 4) {
                let part = Double(step) / max(1, (to - from) * 4), now = at(from + Double(step) / 4)
                let used = swap.map { Int64(($0.0 + ($0.1 - $0.0) * part) * Double(gib)) }
                if let one = rules.due(free: Int64(free * Double(gib)), swap: used, now: now) {
                    due.append(one.kind)
                    if delivers { rules.sent(one.kind, at: now) }
                }
            }
            return due
        }

        // Swap
        var rules = SpaceRules()
        check("swap growing 2 GiB in 10 minutes on a tight disk is one alert", feed(&rules, from: 0, to: 10, free: 9, swap: (4, 6.1)) == [.swap])
        check("it does not repeat within the hour", feed(&rules, from: 11, to: 55, free: 9, swap: (6.1, 18)).isEmpty)
        check("it comes back after an hour if memory still pours onto the disk", feed(&rules, from: 56, to: 75, free: 9, swap: (18, 24)) == [.swap])
        rules = SpaceRules()
        check("the same growth over 30 minutes is no alert", feed(&rules, from: 0, to: 30, free: 9, swap: (4, 6.1)).isEmpty)
        rules = SpaceRules()
        check("with room to spare it is no alert", feed(&rules, from: 0, to: 10, free: 10.5, swap: (4, 9)).isEmpty)
        rules = SpaceRules()
        check("large but steady swap is no alert", feed(&rules, from: 0, to: 60, free: 9, swap: (20, 20)).isEmpty)
        rules = SpaceRules()
        check("one that could not be sent stays due", feed(&rules, from: 0, to: 10, free: 9, swap: (4, 7), delivers: false).count > 1)
        rules = SpaceRules()
        _ = feed(&rules, from: 0, to: 1, free: 9, swap: (2, 2))
        check("growth across a long sleep does not count", rules.due(free: 9 * gib, swap: 9 * gib, now: at(400)) == nil)

        // Nearly full
        rules = SpaceRules()
        check("under 5 GiB is one alert, even without a swap reading", feed(&rules, from: 0, to: 30, free: 4.5, swap: nil) == [.full])
        check("hovering around the line does not repeat it", feed(&rules, from: 31, to: 32, free: 6, swap: nil).isEmpty && feed(&rules, from: 400, to: 401, free: 4.5, swap: nil).isEmpty)
        check("after a real recovery it can come again", feed(&rules, from: 402, to: 403, free: 8, swap: nil).isEmpty && feed(&rules, from: 404, to: 405, free: 4.5, swap: nil) == [.full])
        check("but not twice within six hours", feed(&rules, from: 406, to: 407, free: 8, swap: nil).isEmpty && feed(&rules, from: 408, to: 420, free: 4.5, swap: nil).isEmpty)
        check("a recovery inside those six hours does not use it up", feed(&rules, from: 770, to: 771, free: 4.5, swap: nil) == [.full])
        rules = SpaceRules()
        check("a full disk that memory then pours onto is two alerts, not a stream", feed(&rules, from: 0, to: 40, free: 4, swap: (4, 16)) == [.full, .swap])
        rules = SpaceRules(last: [.swap: at(0)])
        check("the wait is exactly 20 minutes", feed(&rules, from: 1, to: 19.75, free: 4, swap: nil).isEmpty && feed(&rules, from: 20, to: 20, free: 4, swap: nil) == [.full])
        rules = SpaceRules()
        check("no disk reading means no alert", rules.due(free: nil, swap: 30 * gib, now: t0) == nil)
        rules = SpaceRules(last: [.swap: at(0), .full: at(0)])
        check("a restart keeps the quiet time", feed(&rules, from: 5, to: 18, free: 4, swap: (4, 9)).isEmpty)
        rules = SpaceRules(last: [.full: at(9_000)])
        check("a clock that was ahead does not mute alerts", feed(&rules, from: 0, to: 1, free: 4, swap: nil) == [.full])

        // What is behind it
        func owner(_ kind: Ledger.Owner.Kind, _ name: String, _ size: Double) -> Ledger.Owner { .init(kind: kind, name: name, bytes: Int64(size * Double(gib))) }
        let now = Ledger(at: at(10), owners: [owner(.app("Claude"), "Claude", 8), owner(.project("/w"), "Game", 6.5), owner(.other, "Other", 20)])
        let grown = now.cause(since: [.app("Claude"): 8 * gib, .project("/w"): 3 * gib, .other: 0])
        check("the cause is what grew most, not what is largest", grown == .init(name: "Game", bytes: Int64(6.5 * Double(gib)), grew: Int64(3.5 * Double(gib))), "\(String(describing: grown))")
        check("something that was not there before counts as growth", now.cause(since: [.app("Claude"): 8 * gib])?.name == "Game")
        let steady = now.cause(since: [.app("Claude"): 8 * gib, .project("/w"): Int64(6.4 * Double(gib))])
        check("if nothing grew much, it is the largest, and no growth is claimed", steady?.name == "Claude" && steady?.grew == nil)
        check("without an earlier reading no growth is claimed", now.cause(since: nil) == .init(name: "Claude", bytes: 8 * gib, grew: nil))
        check("the remainder is never named", Ledger(owners: [owner(.other, "Other", 9)]).cause(since: nil) == nil)
        let monitor = LedgerMonitor(read: nil)
        monitor.seed(Ledger(at: at(0), owners: [owner(.project("/w"), "Game", 1)]))
        monitor.seed(Ledger(at: at(5), owners: [owner(.project("/w"), "Game", 3)]))
        check("the monitor compares with ten minutes ago", monitor.cause(now: at(5))?.grew == 2 * gib)
        monitor.seed(Ledger(at: at(12), owners: [owner(.project("/w"), "Game", 3.1)]))
        check("and forgets readings older than that", monitor.cause(now: at(12))?.grew == nil, "\(String(describing: monitor.cause(now: at(12))))")

        // Words
        let process = Ledger.Process(identity: ProcessIdentity(pid: 1, uid: 501, startedSeconds: UInt64(at(-600).timeIntervalSince1970), startedMicroseconds: 0, path: "/usr/local/bin/node"), parent: 0, bytes: gib)
        let server = Ledger.Server(process: process, project: "Game", copy: nil, ports: [5173], connections: 0, bytes: gib, folderIsGone: false, sessionIsOpen: false)
        let spill = SpaceAlert(.init(kind: .swap, free: 8 * gib, swap: 12 * gib, grew: 2 * gib), cause: grown, idle: [server, server], cleanable: 0)
        check("a swap alert names what grew and the idle servers, and opens the page that stops them",
              spill == .init(title: "Memory is filling your disk: 8.0 GiB left",
                             body: "Game grew by 3.5 GiB in 10 minutes and now holds 6.5 GiB. 2 servers with nothing connected hold 2.0 GiB.", page: .projects), "\(spill)")
        let quiet = SpaceAlert(.init(kind: .swap, free: 8 * gib, swap: 12 * gib, grew: 2 * gib), cause: steady, idle: [], cleanable: 0)
        check("without a clear cause it says what was measured", quiet.body == "Swap grew by 2.0 GiB in 10 minutes. Claude holds the most memory, 8.0 GiB.", quiet.body)
        let full = SpaceAlert(.init(kind: .full, free: 4 * gib, swap: 9 * gib), cause: steady, idle: [server], cleanable: 3 * gib)
        check("nearly full offers the clean first", full == .init(title: "Only 4.0 GiB left on this Mac",
              body: "FastMac can clean about 3.0 GiB. Swap takes 9.0 GiB. Claude holds the most memory, 8.0 GiB.", page: .cleanup), "\(full)")
        let nothing = SpaceAlert(.init(kind: .full, free: 4 * gib), cause: nil, idle: [], cleanable: 0)
        check("with nothing to clean and no swap it opens the disk page", nothing.page == .folders && nothing.body.isEmpty)

        // The switch in System Settings
        let refused = NSError(domain: UNErrorDomain, code: UNError.Code.notificationsNotAllowed.rawValue)
        check("asking again after a no is still a no, so Settings offers the way back", AlertManager.access(.denied, after: refused) == .denied)
        check("turning alerts on in System Settings is enough", AlertManager.access(.authorized, after: nil) == .allowed)
        check("no answer yet is not a no, and a failure gives its reason",
              AlertManager.access(.notDetermined, after: nil) == .asking && AlertManager.access(.notDetermined, after: refused) == .unavailable(refused.localizedDescription))
        return lines
    }
}
