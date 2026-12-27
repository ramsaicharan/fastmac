import Combine
import Foundation

/// What a look found, without the files behind it. Enough for the menu bar card, an alert
/// and a comparison with the day before; small enough to keep between launches.
struct CleanSummary: Codable, Equatable {
    struct Line: Codable, Equatable, Identifiable {
        var id: String
        var title: String
        var bytes: Int64
        var count: Int
        /// Part of what one click offers: chosen to begin with, and free to go.
        var offered: Bool
        var dead: Bool
    }

    var at: Date
    var lines: [Line]

    init(at: Date, lines: [Line]) { self.at = at; self.lines = lines }
    init(at: Date, items: [CleanItem]) {
        self.init(at: at, lines: items.map {
            Line(id: $0.id, title: $0.title, bytes: $0.bytes, count: $0.count, offered: $0.ticked && $0.blocked == nil, dead: $0.isDead)
        })
    }

    var offered: Int64 { lines.reduce(0) { $0 + ($1.offered ? $1.bytes : 0) } }

    /// "Old test cache in Game, Chrome cache and 2 more"
    var names: String { Self.names(of: lines.filter(\.offered)) }
    static func names(of items: [CleanItem]) -> String { names(of: CleanSummary(at: Date(), items: items).lines) }
    private static func names(of lines: [Line]) -> String {
        // Dead lines start with an ordinary word, the others with a tool's name.
        let titles = lines.sorted { $0.bytes > $1.bytes }.enumerated().map { place, line in
            place == 0 || !line.dead ? line.title : line.title.prefix(1).lowercased() + line.title.dropFirst()
        }
        switch titles.count {
        case 0: return ""
        case 1: return titles[0]
        case 2: return "\(titles[0]) and \(titles[1])"
        default: return "\(titles[0]), \(titles[1]) and \(titles.count - 2) more"
        }
    }

    func without(_ ids: Set<String>) -> CleanSummary { CleanSummary(at: at, lines: lines.filter { !ids.contains($0.id) }) }

    /// The line that grew most since an earlier look. A line that was not there before counts
    /// in full.
    func fastestGrowing(since before: CleanSummary) -> (title: String, grew: Int64)? {
        let old = Dictionary(before.lines.map { ($0.id, $0.bytes) }, uniquingKeysWith: max)
        return lines.map { ($0.title, $0.bytes - (old[$0.id] ?? 0)) }.max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0 : nil }
    }
}

/// The one Clean flow, shared by the menu bar popup and the dashboard: look, tick, delete in
/// the background, say what came back.
@MainActor
final class CleanCenter: ObservableObject {
    struct Engine {
        var look: () -> [CleanItem]
        var clean: (_ items: [CleanItem], _ progress: @escaping (Int64) -> Void) -> Cleaner.Report
        var free: () -> Int64
        /// Only the browser profiles, which one listing finds.
        var profiles: () -> [CleanItem]

        static let real = Engine(look: { Cleaner.look() }, clean: { Cleaner.clean($0, progress: $1) }, free: { MemoryProbe.diskFree().free },
                                 profiles: { Cleaner.profilesNow() })
        /// Finds nothing and deletes nothing.
        static let none = Engine(look: { [] }, clean: { _, _ in Cleaner.Report() }, free: { 0 }, profiles: { [] })
    }

    enum Phase { case resting, looking, ready, cleaning }

    /// Where the list is open. The file list behind it can be large, so it is let go as soon
    /// as nobody is looking at it.
    enum Viewer { case popup, window }

    @Published private(set) var phase = Phase.resting
    /// The latest result, from this session or an earlier one.
    @Published private(set) var summary: CleanSummary?
    @Published private(set) var items: [CleanItem] = []
    @Published private(set) var chosen: Set<String> = []
    @Published private(set) var removed: Int64 = 0
    @Published private(set) var goal: Int64 = 0
    @Published var outcome: String?

    let engine: Engine
    /// Called when a look or a clean changed the summary, so it can be saved.
    var onChange: (CleanSummary) -> Void = { _ in }
    private var viewers: Set<Viewer> = []
    private var request = 0

    init(engine: Engine = .real, summary: CleanSummary? = nil) {
        self.engine = engine
        self.summary = summary
    }

    var chosenItems: [CleanItem] { items.filter { chosen.contains($0.id) && $0.blocked == nil } }
    var chosenBytes: Int64 { chosenItems.reduce(0) { $0 + $1.bytes } }
    var isBusy: Bool { phase == .looking || phase == .cleaning }

    // MARK: Looking

    func open(_ viewer: Viewer) {
        viewers.insert(viewer)
        if phase == .resting { look() }
    }

    func close(_ viewer: Viewer) {
        guard viewers.remove(viewer) != nil, viewers.isEmpty, phase == .ready || phase == .looking else { return }
        request += 1                                        // a look still under way is dropped
        items = []; chosen = []; phase = .resting
    }

    func look() {
        guard !isBusy else { return }
        phase = .looking; outcome = nil
        request += 1
        let asked = request, engine = engine
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) { engine.look() }.value
            guard let self, self.request == asked, self.phase == .looking else { return }
            self.items = found
            self.chosen = Set(found.filter { $0.ticked && $0.blocked == nil }.map(\.id))
            self.phase = .ready
            self.settle(CleanSummary(at: Date(), items: found))
        }
    }

    func toggle(_ id: String) {
        guard phase == .ready, let item = items.first(where: { $0.id == id }), item.blocked == nil else { return }
        if chosen.remove(id) == nil { chosen.insert(id) }
    }

    /// The result of a look that ran in the background.
    func settle(_ summary: CleanSummary) {
        self.summary = summary
        onChange(summary)
    }

    // MARK: Deleting

    /// Deletes what is ticked now, or exactly the lines a dialog named.
    func clean(_ confirmed: [CleanItem]? = nil) {
        let picked = confirmed ?? chosenItems
        guard phase == .ready, !picked.isEmpty else { return }
        phase = .cleaning; outcome = nil
        removed = 0; goal = picked.reduce(0) { $0 + $1.bytes }
        let counter = Counter(), engine = engine
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, self.phase == .cleaning else { return }
                self.removed = min(self.goal, counter.total)
            }
        }
        Task { [weak self] in
            // Low priority on purpose: whoever is working keeps the disk.
            let (report, free) = await Task.detached(priority: .utility) {
                (engine.clean(picked) { counter.add($0) }, engine.free())
            }.value
            ticker.cancel()
            guard let self else { return }
            self.removed = self.goal
            self.items.removeAll { report.cleaned.contains($0.id) }
            self.chosen = []
            if self.viewers.isEmpty { self.items = [] }
            self.phase = self.viewers.isEmpty ? .resting : .ready
            self.outcome = report.sentence + (report.count > 0 && free > 0 ? " \(fmt(free)) free now." : "")
            if let summary = self.summary { self.settle(summary.without(report.cleaned)) }
        }
    }

    /// Bytes deleted so far, added from the background many times a second.
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int64 = 0
        func add(_ bytes: Int64) { lock.lock(); value += bytes; lock.unlock() }
        var total: Int64 { lock.lock(); defer { lock.unlock() }; return value }
    }
}
