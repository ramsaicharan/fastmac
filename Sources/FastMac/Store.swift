import SwiftUI
import Combine
import Darwin

private func pathsOverlap(_ lhs: String, _ rhs: String) -> Bool {
    lhs == rhs || lhs.hasPrefix(rhs.hasSuffix("/") ? rhs : rhs + "/")
        || rhs.hasPrefix(lhs.hasSuffix("/") ? lhs : lhs + "/")
}

/// Why the Full Disk Access sheet is showing; the copy and buttons follow from it.
enum FullDiskAccessPrompt: String, Identifiable {
    case beforeScan, afterScan, granted
    var id: String { rawValue }
}

@MainActor
final class AppStore: ObservableObject {
    // scan
    @Published var result: ScanResult?
    @Published var current: FSNode?          // folder being viewed
    @Published var crumbs: [FSNode] = []
    @Published var scanRoot: String = NSHomeDirectory()

    // ui
    @Published var view: ViewKind = .health
    @Published var dashboardActive = false
    @Published var showingCommandPalette = false
    @Published var fullDiskAccessPrompt: FullDiskAccessPrompt?
    @Published var aiShowsLoadedModels = false
    @Published var commandShortcutRegistered = false
    @Published var picks: [String: Int64] = [:]   // path -> size
    /// The one delete sheet, while it waits for an answer.
    @Published var removal: RemovalRequest?
    @Published private(set) var removing: Removing?
    /// Measuring what was picked, before the sheet can say what goes.
    @Published private(set) var preparing = false
    /// What the last removal did, until it is dismissed.
    @Published var removalOutcome: String?
    @Published var banner: String?
    @Published var revision = 0        // bumped when the tree is mutated in place
    @Published var refreshing = false

    // analysis
    @Published var duplicates: [DupeGroup] = []
    @Published private(set) var searchedDuplicates = false
    @Published var apps: [AppFootprint] = []
    @Published var orphans: [OrphanData] = []
    @Published private(set) var appsLoaded = false
    /// Slow work that belongs to one page. Only one goes on at a time.
    enum Work {
        case apps, copies
        var page: ViewKind { self == .apps ? .apps : .dupes }
        var title: String { self == .apps ? "Measuring your apps…" : "Comparing files byte by byte…" }
    }
    @Published var analysing: Work?

    let progress = ScanProgress()
    private var scanner: Scanner?
    private var tick: AnyCancellable?
    private var scanTask: Task<Void, Never>?
    private var analysisTask: Task<Void, Never>?
    private var scanGeneration = 0
    private var analysisEpoch = 0
    private let removalEngine: RemovalEngine

    init(removal engine: RemovalEngine = RemovalEngine()) { removalEngine = engine }

    // MARK: scanning

    func scan(path: String? = nil) {
        guard !progress.running, !refreshing, removing == nil else {
            banner = "Wait until the current scan or removal has finished"
            return
        }
        let requested = path ?? scanRoot
        let target = URL(fileURLWithPath: (requested as NSString).expandingTildeInPath)
            .standardizedFileURL.path
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue else {
            banner = "Choose a readable folder to scan"
            return
        }
        scanGeneration &+= 1
        let generation = scanGeneration
        invalidateAnalysis()
        scanRoot = target
        progress.reset()
        progress.running = true
        let start = Date()
        tick = Timer.publish(every: 0.1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.progress.flush(start: start) }

        let s = Scanner(progress: progress)
        scanner = s
        scanTask = Task.detached(priority: .userInitiated) {
            var r = s.scan(root: target)
            if !r.cancelled { r.disk = DiskOverviewProbe.read() }
            let finished = r
            await MainActor.run { self.finishScan(finished, generation: generation) }
        }
    }

    /// Everything on the startup disk, not just the home folder. Without Full Disk
    /// Access the private folders would silently count as unreadable, so ask first —
    /// once; choosing to scan without it is remembered.
    func scanMac() {
        let skipped = UserDefaults.standard.bool(forKey: FullDiskAccess.skipScanPromptKey)
        if FullDiskAccess.shouldPromptBeforeScan(status: FullDiskAccess.check(), skipped: skipped) {
            fullDiskAccessPrompt = .beforeScan
            return
        }
        scan(path: "/")
    }

    /// The user chose to continue with the folders macOS lets FastMac read.
    func scanMacWithoutFullDiskAccess() {
        UserDefaults.standard.set(true, forKey: FullDiskAccess.skipScanPromptKey)
        fullDiskAccessPrompt = nil
        scan(path: "/")
    }

    func cancelScan() {
        guard progress.running else { return }
        scanner?.cancel()
        banner = "Cancelling scan…"
    }

    private func finishScan(_ r: ScanResult, generation: Int) {
        guard generation == scanGeneration else { return }
        scanTask = nil; scanner = nil
        tick?.cancel(); tick = nil
        progress.running = false
        if r.cancelled {
            banner = "Scan cancelled; the previous map was kept"
            return
        }
        result = r
        current = r.root
        crumbs = [r.root]
        picks.removeAll()
        duplicates = []; searchedDuplicates = false; apps = []; orphans = []; appsLoaded = false
        if History.record(r) == nil {
            banner = "Scan finished, but its history summary could not be saved"
        } else if r.errors > 0 {
            banner = "\(fmtCount(r.errors)) item\(r.errors == 1 ? "" : "s") could not be read"
        }
    }

    /// Apps and their data are measured when their tab opens. What was scanned, or whether
    /// anything was, makes no difference to them.
    func loadApps() {
        guard canLoadApps else { return }
        let epoch = analysisEpoch
        analysing = .apps
        analysisTask = Task.detached(priority: .utility) {
            let apps = Analysis.appFootprints()
            guard !Task.isCancelled else { return }
            let orphans = Analysis.orphans()
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.analysisEpoch == epoch else { return }
                self.apps = apps; self.orphans = orphans; self.appsLoaded = true
                self.analysing = nil
                self.analysisTask = nil
            }
        }
    }
    var canLoadApps: Bool { !appsLoaded && analysing == nil && !progress.running && !refreshing && removing == nil }

    /// Duplicate hunting is opt-in: it hashes candidates and that costs real IO.
    func findDuplicates() {
        guard let r = result, analysing == nil, !progress.running else { return }
        analysisEpoch &+= 1
        let epoch = analysisEpoch
        analysing = .copies
        let generation = scanGeneration
        let bySize = r.bySize
        analysisTask = Task.detached(priority: .utility) {
            let g = Analysis.duplicates(bySize: bySize)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard self.scanGeneration == generation, self.analysisEpoch == epoch else { return }
                self.duplicates = g; self.searchedDuplicates = true; self.analysing = nil
                self.analysisTask = nil
            }
        }
    }

    private func invalidateAnalysis() {
        analysisEpoch &+= 1
        analysisTask?.cancel()
        analysisTask = nil
        analysing = nil
    }

    /// Stop interactive sampling and measurements when the dashboard closes.
    /// The independent menu bar monitor never needs these scans or process lists.
    func suspendInteractiveWork() {
        cancelScan()
        if removing == nil { invalidateAnalysis() }
    }

    // MARK: navigation

    func open(_ node: FSNode) {
        guard node.isDir, !node.children.isEmpty else { return }
        stand(in: node)
    }
    private func stand(in node: FSNode) {
        current = node
        crumbs = node.ancestors() + [node]
    }
    func goTo(_ node: FSNode) { open(node) }
    func up() {
        guard let c = current, let p = c.parent else { return }
        open(p)
    }

    // MARK: selection

    func togglePick(_ n: FSNode) {
        togglePick(path: n.path, size: n.size)
    }
    func togglePick(path: String, size: Int64) {
        let rp = Safety.canonical(path)
        if picks[rp] != nil || picks[path] != nil {
            picks.removeValue(forKey: rp); picks.removeValue(forKey: path)
            return
        }
        if picks.keys.contains(where: { rp.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }) {
            return // an ancestor is already selected; keep the total unique
        }
        for existing in Array(picks.keys) where pathsOverlap(existing, rp) {
            picks.removeValue(forKey: existing)
        }
        picks[rp] = size
    }
    func isPicked(_ path: String) -> Bool { picks[path] != nil }
    func clearPicks() { picks.removeAll() }
    var pickedBytes: Int64 { picks.values.reduce(0, +) }

    /// Changes which copies of a file stay.
    func setStays(_ path: String, _ stays: Bool, in group: DupeGroup) {
        guard let index = duplicates.firstIndex(where: { $0.id == group.id }) else { return }
        duplicates[index].set(path, stays: stays)
    }

    // MARK: removing

    /// Opens the delete sheet for these, once they are measured: a size from the last scan
    /// may be hours old. `copies` names, for each extra copy of a file, the one that stays.
    func askToDelete(_ paths: [String], copies: [String: String] = [:], trashOnly: String? = nil) {
        guard removing == nil else { banner = "Wait until the current removal has finished"; return }
        guard !preparing else { return }
        preparing = true
        Task.detached(priority: .userInitiated) {
            let request = RemovalRequest.make(paths, copies: copies, trashOnly: trashOnly)
            await MainActor.run { self.preparing = false; self.removal = request }
        }
    }

    /// Carries out the answer in the background. The map is corrected as soon as the things
    /// are out of their places; emptying them can take longer.
    func remove(_ request: RemovalRequest, forGood: Bool) {
        removal = nil
        guard removing == nil, !request.targets.isEmpty else { return }
        invalidateAnalysis()
        removalOutcome = nil
        removing = Removing(forGood: forGood, count: request.targets.count, goal: request.bytes)
        let engine = removalEngine
        Task { [weak self] in
            var outcome = await Task.detached(priority: .userInitiated) { forGood ? engine.delete(request.targets) : engine.trash(request.targets) }.value
            guard let self else { return }
            self.forget(outcome.removed, sizes: Dictionary(request.targets.map { ($0.path, $0.bytes) }, uniquingKeysWith: max))
            self.removing?.isTaking = false
            // Low priority on purpose: whoever is working keeps the disk.
            for slot in outcome.held { outcome.left += await self.empty(slot) }
            if outcome.left > 0 { outcome.bytes = min(outcome.bytes, self.removing?.done ?? 0) }
            // Read before anything is shown as finished, so the result takes the bar's place at once.
            let free = await Task.detached { engine.free() }.value
            self.removalOutcome = outcome.sentence(forGood: forGood, free: free)
            self.removing = nil
        }
    }

    /// Empties one held item, reporting a few times a second. Returns how much would not go.
    private func empty(_ slot: String) async -> Int {
        let before = removing?.done ?? 0, goal = removing?.goal ?? 0
        let (steps, progress) = AsyncStream<Int64>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let work = Task.detached(priority: .utility) { () -> Int in
            var bytes: Int64 = 0, told = Date()
            let left = Remover.empty(slot) { bytes += $0; if Date().timeIntervalSince(told) > 0.2 { told = Date(); progress.yield(bytes) } }
            rmdir(Remover.holding)                          // only succeeds once it is empty
            progress.yield(bytes); progress.finish()
            return left
        }
        for await bytes in steps { removing?.done = min(goal, before + bytes) }
        return await work.value
    }

    /// The map and every list stop showing what is gone.
    private func forget(_ paths: [String], sizes: [String: Int64]) {
        guard !paths.isEmpty else { return }
        for path in paths { pruneFromTree(path, size: sizes[path]) }
        pruneDerived(paths)
        syncResultMetadata()
        picks.removeAll()
        revision &+= 1
    }
}

// MARK: - Keeping the map honest after a deletion
//
// The scanned tree holds directories only; files are folded into their parent's counters.
// So removing a path means either dropping a node, or just decrementing its parent — and
// in both cases every ancestor's totals have to be corrected, or the treemap keeps drawing
// space that no longer exists.

extension AppStore {

    /// Keep the top-level metadata synchronized with the mutable tree after a
    /// purge or subtree refresh; the toolbar and saved report read these fields.
    func syncResultMetadata() {
        guard var r = result else { return }
        r.bytes = r.root.size
        r.files = r.root.files
        r.dirs = r.root.dirs
        result = r
    }

    /// Walk from the root to the directory node for `path`, if one exists.
    func node(at path: String) -> FSNode? {
        guard let root = result?.root else { return nil }
        if path == root.path { return root }
        guard path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/") else { return nil }

        let rest = String(path.dropFirst(root.path.hasSuffix("/") ? root.path.count
                                                                  : root.path.count + 1))
        var cur = root
        for part in rest.split(separator: "/") {
            guard let next = cur.children.first(where: { $0.name == String(part) }) else { return nil }
            cur = next
        }
        return cur
    }

    /// Subtract a removed item's weight from every ancestor of `parent`, inclusive.
    private func deduct(from parent: FSNode, size: Int64, logical: Int64, shared: Int64 = 0,
                        files: Int, dirs: Int) {
        var n: FSNode? = parent
        while let cur = n {
            cur.size = max(0, cur.size - size)
            cur.logical = max(0, cur.logical - logical)
            cur.shared = max(0, cur.shared - shared)
            cur.files = max(0, cur.files - files)
            cur.dirs = max(0, cur.dirs - dirs)
            n = cur.parent
        }
    }

    /// Drop one path from the in-memory map. Returns the bytes the map no longer claims.
    @discardableResult
    func pruneFromTree(_ path: String, size: Int64? = nil) -> Int64 {
        if let n = node(at: path), let parent = n.parent {
            // A directory we mapped: remove the node and its whole subtree.
            deduct(from: parent, size: n.size, logical: n.logical, shared: n.shared,
                   files: n.files, dirs: n.dirs + 1)
            parent.children.removeAll { $0 === n }

            // If we were standing inside it, step out.
            if let cur = current, cur === n || cur.ancestors().contains(where: { $0 === n }) {
                stand(in: parent)
            }
            return n.size
        }

        // Not a mapped directory — a file, or something below our depth. Correct its parent.
        let parentPath = (path as NSString).deletingLastPathComponent
        guard let parent = node(at: parentPath) else { return 0 }
        // What the map counted for it, not what deleting it freed: a copy that shares its
        // space frees nothing, but was counted in full.
        let known = result?.bigFiles.first { $0.path == path }?.size ?? size ?? 0
        deduct(from: parent, size: known, logical: known, files: 1, dirs: 0)
        return known
    }

    /// After files are gone, drop them from every list made from the scan too.
    func pruneDerived(_ removed: [String]) {
        guard !removed.isEmpty else { return }
        let gone = Set(removed)
        func isGone(_ p: String) -> Bool {
            if gone.contains(p) { return true }
            return removed.contains { p.hasPrefix($0.hasSuffix("/") ? $0 : $0 + "/") }
        }

        if var r = result {
            r.bigFiles.removeAll { isGone($0.path) }
            for key in Array(r.bySize.keys) {
                r.bySize[key]?.removeAll { isGone($0) }
                if (r.bySize[key]?.count ?? 0) < 2 { r.bySize.removeValue(forKey: key) }
            }
            result = r
        }

        duplicates = duplicates.compactMap { $0.without(isGone) }
        orphans.removeAll { isGone($0.path) }
        apps.removeAll { isGone($0.path) }
    }

    /// Re-measure a single subtree in place, for when something changed outside the app.
    func refresh(_ node: FSNode) {
        guard node.isDir, !progress.running, !refreshing else { return }
        refreshing = true
        duplicates = []; searchedDuplicates = false
        let path = node.path
        scanGeneration &+= 1
        let generation = scanGeneration
        invalidateAnalysis()
        Task.detached(priority: .userInitiated) {
            let sub = Scanner(progress: ScanProgress()).scan(root: path)
            await MainActor.run {
                guard generation == self.scanGeneration else { self.refreshing = false; return }
                guard let currentRoot = self.result?.root else { self.refreshing = false; return }
                if node === currentRoot {
                    self.result = sub
                    self.current = sub.root
                    self.crumbs = [sub.root]
                    self.apps = []; self.orphans = []; self.appsLoaded = false
                    self.refreshing = false
                    self.revision &+= 1
                    if !sub.cancelled { History.record(sub) }
                    return
                }
                guard let parent = node.parent else { self.refreshing = false; return }
                self.deduct(from: parent, size: node.size, logical: node.logical, shared: node.shared,
                            files: node.files, dirs: node.dirs + 1)
                sub.root.parent = parent
                if let i = parent.children.firstIndex(where: { $0 === node }) {
                    parent.children[i] = sub.root
                } else {
                    parent.children.append(sub.root)
                }
                var n: FSNode? = parent
                while let cur = n {
                    cur.size += sub.root.size; cur.logical += sub.root.logical; cur.shared += sub.root.shared
                    cur.files += sub.root.files; cur.dirs += sub.root.dirs + 1
                    n = cur.parent
                }
                parent.children.sort { $0.size > $1.size }
                if self.current === node { self.current = sub.root; self.crumbs = sub.root.ancestors() + [sub.root] }
                if var r = self.result {
                    r.bigFiles = r.bigFiles.filter { !$0.path.hasPrefix(path + "/") }
                    r.bySize = r.bySize.mapValues { $0.filter { !$0.hasPrefix(path + "/") } }
                    r.bigFiles.append(contentsOf: sub.bigFiles)
                    for (size, paths) in sub.bySize { r.bySize[size, default: []].append(contentsOf: paths) }
                    r.bigFiles.sort { $0.size > $1.size }
                    r.bytes = r.root.size; r.files = r.root.files; r.dirs = r.root.dirs
                    r.scannedAt = Date()
                    self.result = r
                }
                self.apps = []; self.orphans = []; self.appsLoaded = false
                self.refreshing = false
                self.revision &+= 1
            }
        }
    }
}
