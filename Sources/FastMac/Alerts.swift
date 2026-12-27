import Combine
import Foundation
import UserNotifications

/// When to say that this Mac is running out of room.
///
/// The rules before these also reported busy apps, growing apps and memory pressure. Over 22 days
/// of saved activity on an 8 GB Mac they would have sent 19 alerts a day. These two send two or
/// three, and one came before each of the 15 times the disk nearly filled.
struct SpaceRules {
    enum Kind: String, CaseIterable { case swap, full }
    struct Due: Equatable {
        let kind: Kind
        let free: Int64
        /// Swap in use, and how much it grew within the window.
        var swap: Int64 = 0
        var grew: Int64 = 0
    }

    /// macOS moves memory that does not fit onto the disk. This much, this fast, with this little free.
    static let growth: Int64 = 2 << 30
    static let window: TimeInterval = 10 * 60
    static let tight: Int64 = 10 << 30
    static let swapEvery: TimeInterval = 3_600

    static let nearlyFull: Int64 = 5 << 30
    /// Free space must get back above this before "nearly full" is news again.
    static let recovered: Int64 = 7 << 30
    static let fullEvery: TimeInterval = 6 * 3_600
    /// The swap alert has just said why, so the other one holds back.
    static let saidEnough: TimeInterval = 20 * 60

    private var swaps: [(at: Date, used: Int64)] = []
    private var isFull = false
    private(set) var last: [Kind: Date]

    init(last: [Kind: Date] = [:]) { self.last = last }

    /// Takes one reading. The same alert stays due until `sent` confirms it, so one that
    /// could not be delivered is not lost.
    mutating func due(free: Int64?, swap: Int64?, now: Date) -> Due? {
        swaps.removeAll { now.timeIntervalSince($0.at) > Self.window || $0.at > now }
        if let swap { swaps.append((now, swap)) }
        guard let free else { return nil }
        if free >= Self.recovered { isFull = false }
        let used = swap ?? 0, grew = used - (swaps.map(\.used).min() ?? used)
        if free < Self.tight, grew >= Self.growth, since(.swap, now) >= Self.swapEvery {
            return Due(kind: .swap, free: free, swap: used, grew: grew)
        }
        if free < Self.nearlyFull, !isFull, since(.full, now) >= Self.fullEvery, since(.swap, now) >= Self.saidEnough {
            return Due(kind: .full, free: free, swap: used, grew: grew)
        }
        return nil
    }

    mutating func sent(_ kind: Kind, at now: Date) {
        last[kind] = now
        if kind == .full { isFull = true }
    }

    /// A time in the future means the clock was changed; it must not mute alerts until then.
    private func since(_ kind: Kind, _ now: Date) -> TimeInterval {
        guard let at = last[kind], at <= now else { return .infinity }
        return now.timeIntervalSince(at)
    }
}

/// What an alert says: how much is left, what is behind it, and the page a click opens.
struct SpaceAlert: Equatable {
    let title: String
    let body: String
    let page: ViewKind

    static let worthCleaning: Int64 = 1 << 30

    init(title: String, body: String, page: ViewKind) { self.title = title; self.body = body; self.page = page }

    init(_ due: SpaceRules.Due, cause: Ledger.Cause?, idle: [Ledger.Server], cleanable: Int64) {
        var said: [String] = []
        let held = idle.reduce(Int64(0)) { $0 + $1.bytes }
        let servers = held < LedgerMonitor.worthStopping ? nil
            : "\(idle.count) server\(idle.count == 1 ? "" : "s") with nothing connected hold\(idle.count == 1 ? "s" : "") \(fmt(held))."
        switch due.kind {
        case .swap:
            title = "Memory is filling your disk: \(fmt(due.free)) left"
            if let cause, let grew = cause.grew {
                said.append("\(cause.name) grew by \(fmt(grew)) in 10 minutes and now holds \(fmt(cause.bytes)).")
            } else {
                said.append("Swap grew by \(fmt(due.grew)) in 10 minutes.")
                if let cause { said.append("\(cause.name) holds the most memory, \(fmt(cause.bytes)).") }
            }
            if let servers { said.append(servers) }
            page = .projects
        case .full:
            title = "Only \(fmt(due.free)) left on this Mac"
            if cleanable >= Self.worthCleaning { said.append("FastMac can clean about \(fmt(cleanable)).") }
            if due.swap >= HealthSample.swapReportFloor { said.append("Swap takes \(fmt(due.swap)).") }
            if let cause { said.append("\(cause.name) holds the most memory, \(fmt(cause.bytes)).") }
            if cleanable < Self.worthCleaning, let servers { said.append(servers) }
            page = cleanable >= Self.worthCleaning ? .cleanup : due.swap >= HealthSample.swapReportFloor ? .projects : .folders
        }
        body = said.joined(separator: " ")
    }
}

/// Sends the alerts and opens the right page when one is clicked. It never quits or deletes anything.
@MainActor
final class AlertManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = AlertManager()
    static let sentKey = "FastMac.AlertsSent"
    static let storageEvery: TimeInterval = 12 * 3_600

    enum Access: Equatable { case off, asking, allowed, denied, unavailable(String) }
    @Published private(set) var access = Access.off

    var onOpen: (ViewKind) -> Void = { _ in }

    private var rules: SpaceRules
    private var sentAt: [String: Date]
    private var reading: AnyCancellable?
    private var sending: Set<String> = []

    private override init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.sentKey) as? [String: Double] ?? [:]
        sentAt = stored.mapValues(Date.init(timeIntervalSince1970:))
        rules = SpaceRules(last: Dictionary(uniqueKeysWithValues: SpaceRules.Kind.allCases.compactMap { kind in
            stored[kind.rawValue].map { (kind, Date(timeIntervalSince1970: $0)) }
        }))
        super.init()
    }

    func start(health: HealthMonitor, ledger: LedgerMonitor, cleanable: @escaping () -> Int64) {
        guard reading == nil else { return }
        guard Self.isBundled else {
            access = .unavailable("Alerts work in FastMac.app only.")
            return
        }
        UNUserNotificationCenter.current().delegate = self
        askForAccess()
        reading = health.$sample.compactMap { $0 }.receive(on: RunLoop.main).sink { [weak self, weak ledger] sample in
            MainActor.assumeIsolated {
                guard let self, let due = self.rules.due(free: sample.diskAvailable ? sample.diskFree : nil,
                                                         swap: sample.swapAvailable ? sample.memory.swapUsed : nil, now: sample.sampledAt) else { return }
                let alert = SpaceAlert(due, cause: ledger?.cause(now: sample.sampledAt), idle: ledger?.idle ?? [], cleanable: cleanable())
                self.send(alert, key: due.kind.rawValue) { self.rules.sent(due.kind, at: $0) }
            }
        }
    }

    func stop() {
        reading = nil
        access = .off
    }

    /// The notification service needs an app bundle; without one macOS ends the program.
    private static let isBundled = Bundle.main.bundleURL.pathExtension == "app"

    /// Asks macOS once. After that the person's answer lives in System Settings.
    func askForAccess() {
        access = .asking
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { [weak self] _, failure in
            Task { @MainActor in self?.readAccess(after: failure) }
        }
    }

    /// Follows the switch in System Settings, which can change while FastMac runs.
    func readAccess(after failure: Error? = nil) {
        guard access != .off, Self.isBundled else { return }
        UNUserNotificationCenter.current().getNotificationSettings { [weak self] settings in
            let status = settings.authorizationStatus
            Task { @MainActor in
                guard let self, self.access != .off else { return }
                let next = Self.access(status, after: failure)
                if next != self.access { self.access = next }
            }
        }
    }

    /// Asking again after a "no" fails with an error, and that still means "no".
    static func access(_ status: UNAuthorizationStatus, after failure: Error?) -> Access {
        switch status {
        case .authorized, .provisional: return .allowed
        case .denied: return .denied
        default: return failure.map { .unavailable($0.localizedDescription) } ?? .asking
        }
    }

    /// Findings arrive once per rise from StorageWatch. Says whether it was sent, so one that
    /// was refused can come back.
    func notifyStorage(_ finding: StorageFinding, now: Date = Date()) -> Bool {
        let key = "storage.\(finding.id)"
        if let last = sentAt[key], last <= now, now.timeIntervalSince(last) < Self.storageEvery { return false }
        let page: ViewKind = if case .open(let view) = finding.action { view } else { .cleanup }
        return send(SpaceAlert(title: finding.title + (finding.sizeText.map { ": \($0)" } ?? ""), body: finding.detail, page: page), key: key)
    }

    @discardableResult
    private func send(_ alert: SpaceAlert, key: String, then sent: @escaping (Date) -> Void = { _ in }) -> Bool {
        guard access == .allowed else { readAccess(); return false }
        guard sending.insert(key).inserted else { return false }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        content.userInfo = ["page": alert.page.rawValue]
        // One identifier per kind, so a newer alert replaces the one still on screen.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "fastmac.\(key)", content: content, trigger: nil)) { [weak self] failure in
            Task { @MainActor in
                guard let self else { return }
                self.sending.remove(key)
                guard failure == nil else { return }
                let now = Date()
                sent(now)
                self.sentAt[key] = now
                self.sentAt = self.sentAt.filter { now.timeIntervalSince($0.value) < 30 * 86_400 }
                UserDefaults.standard.set(self.sentAt.mapValues(\.timeIntervalSince1970), forKey: Self.sentKey)
            }
        }
        return true
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler show: @escaping (UNNotificationPresentationOptions) -> Void) {
        show([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let page = (response.notification.request.content.userInfo["page"] as? String).flatMap(ViewKind.init(rawValue:))
        Task { @MainActor in
            if response.actionIdentifier == UNNotificationDefaultActionIdentifier { self.onOpen(page ?? .health) }
            done()
        }
    }
}
