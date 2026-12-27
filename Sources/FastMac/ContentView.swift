import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var health: HealthMonitor
    @ObservedObject var aiStorage: AIStorageService
    @ObservedObject var activity: ActivityMonitor
    @ObservedObject var storage: StorageWatch
    @ObservedObject var ledger: LedgerMonitor
    var allowsOnboarding = true
    // Diagnostics inject a service and suppress automatic reads/preferences;
    // normal dashboard construction keeps the existing behavior.
    var startsAutomaticWork = true
    var startupService: StartupService?
    @StateObject private var checks = WorthChecking()
    @State private var showingOnboarding = false
    @State private var showingDetails = false
    /// The tab each place was left on.
    @State private var lastTab: [Place: ViewKind] = [:]

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                if store.view.needsScan, let r = store.result, let disk = r.disk {
                    DiskOverviewBar(result: r, disk: disk, onScanMac: { store.scanMac() },
                                    onRequestAccess: { store.fullDiskAccessPrompt = .afterScan })
                    Divider()
                }
                if store.view.isTree, store.result != nil { crumbBar; Divider() }
                ZStack {
                    if !store.view.needsScan || store.result != nil {
                        detailBody.id(store.revision)
                    } else {
                        welcome
                    }
                    if store.progress.running { scanOverlay }
                }
                // Without an ideal width of its own, a long file name would push the sidebar off a small window.
                .frame(minWidth: 0, idealWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
                if !store.picks.isEmpty { Divider(); selectionBar }
                RemovalBar(removing: store.removing, outcome: store.removalOutcome) { store.removalOutcome = nil }
                if let work = busyWith { NoticeBar(text: work, isBusy: true) }
                else if let banner = store.banner { NoticeBar(text: banner) { store.banner = nil } }
            }
            // A scroll/table destination may otherwise donate its ideal content
            // height to NavigationSplitView and move the sidebar offscreen.
            .frame(minHeight: 0, maxHeight: .infinity)
            .background(DS.Palette.canvas)
            .navigationTitle(store.view.place.title)
            .toolbar { titleBar }
        }
        .frame(minWidth: 900, minHeight: 640)
        .onChange(of: store.view) { _, view in arrive(at: view) }
        .onAppear {
            arrive(at: store.view)
            showingOnboarding = allowsOnboarding && OnboardingView.shouldShow
        }
        .sheet(item: $store.fullDiskAccessPrompt) { reason in
            FullDiskAccessSheet(reason: reason,
                onScan: { store.fullDiskAccessPrompt = nil; store.scan(path: "/") },
                onScanWithout: { store.scanMacWithoutFullDiskAccess() },
                onClose: { store.fullDiskAccessPrompt = nil })
        }
        .sheet(item: $store.removal) { request in
            DeleteSheet(request: request) { answer in
                switch answer {
                case .cancel: store.removal = nil
                case .trash: store.remove(request, forGood: false)
                case .delete: store.remove(request, forGood: true)
                }
            }
        }
        .sheet(isPresented: $store.showingCommandPalette) { CommandPaletteView(activity: activity, ledger: ledger).environmentObject(store) }
        .sheet(isPresented: $showingOnboarding) {
            OnboardingView(onDismiss: { showingOnboarding = false })
        }
    }

    private func arrive(at view: ViewKind) {
        lastTab[view.place] = view
    }

    // MARK: Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.sm - 2) {
                Image(systemName: "waveform.path.ecg")
                    .font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(DS.Palette.accent.gradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("FastMac").font(.system(size: 17, weight: .semibold))
            }
            .padding(.horizontal, DS.Space.md).padding(.top, DS.Space.md + DS.Space.xxs).padding(.bottom, DS.Space.sm)

            List(selection: Binding<Place?>(get: { store.view.place }, set: { if let place = $0, place != store.view.place { store.view = lastTab[place] ?? place.tabs[0] } })) {
                ForEach(Place.allCases) { place in
                    HStack(spacing: DS.Space.xs) {
                        Label(place.title, systemImage: place.icon)
                        Spacer(minLength: 0)
                        if let note = note(for: place) { Text(note).font(.dsCaptionEmphasis).monospacedDigit().foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 3).tag(place)
                }
            }
            .listStyle(.sidebar).tint(DS.Palette.accent)

            VStack(alignment: .leading, spacing: DS.Space.sm) {
                if let sample = health.sample, sample.diskAvailable {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("\(fmt(sample.diskFree)) free").font(.dsCaptionEmphasis).monospacedDigit()
                        MeterBar(fraction: sample.diskFreeFraction.map { 1 - $0 },
                                 tint: sample.storageStatus == .comfortable ? DS.Palette.accent : sample.storageStatus.color, height: 4)
                    }
                }
                Button { store.showingCommandPalette = true } label: { Label("Search", systemImage: "magnifyingglass") }
                    .buttonStyle(.borderless).help("Find a screen or an action (Command-K)")
            }
            .padding(DS.Space.md)
        }
        .navigationSplitViewColumnWidth(min: 190, ideal: 204, max: 240)
    }

    /// One number per place, where there is something to do.
    private func note(for place: Place) -> String? {
        switch place {
        case .clean:
            let offered = storage.cleaning.summary?.offered ?? 0
            return offered >= 100 << 20 ? fmt(offered) : nil
        case .memory:
            let idle = ledger.idle.count
            return idle > 0 ? "\(idle) idle" : nil
        default: return nil
        }
    }

    // MARK: Title bar

    @ToolbarContentBuilder private var titleBar: some ToolbarContent {
        ToolbarItem(placement: .principal) {
            Picker("Show", selection: $store.view) {
                ForEach(store.view.place.tabs) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        if store.view.needsScan {
            ToolbarItem(placement: .primaryAction) {
                Menu("Scan") {
                    if let r = store.result {
                        Button("\(scopeTitle(r)) again") { r.isWholeDisk ? store.scanMac() : store.scan(path: r.root.path) }
                        Divider()
                    }
                    Button("Whole Mac") { store.scanMac() }
                    Button("Home folder") { store.scan(path: NSHomeDirectory()) }
                    Button("Choose a folder…") { chooseFolder() }
                }
                .disabled(isMeasuring)
            }
        }
    }

    private var busyWith: String? {
        if store.preparing { return "Measuring what you picked…" }
        if store.refreshing { return "Measuring again…" }
        // Its own page says so already.
        return store.analysing.flatMap { $0.page == store.view ? nil : $0.title }
    }

    private var isMeasuring: Bool { store.progress.running || store.refreshing || store.removing != nil }

    private func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        p.prompt = "Scan"
        if p.runModal() == .OK, let u = p.url { store.scan(path: u.path) }
    }

    /// "Macintosh HD", "Home folder" or a short path — never a bare "~".
    private func scopeTitle(_ r: ScanResult) -> String {
        if r.isWholeDisk { return r.root.name }
        if r.root.path == NSHomeDirectory() { return "Home folder" }
        return r.root.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private var crumbBar: some View {
        HStack(spacing: 5) {
            Button { store.up() } label: { Image(systemName: "chevron.up") }
                .buttonStyle(.borderless)
                .disabled(store.current?.parent == nil)
            ForEach(Array(store.crumbs.enumerated()), id: \.offset) { i, node in
                if i > 0 { Text("›").foregroundStyle(.tertiary) }
                Button { store.goTo(node) } label: { Text(node.name).lineLimit(1).truncationMode(.middle) }
                    .buttonStyle(.borderless)
                    .foregroundStyle(i == store.crumbs.count - 1 ? Color.primary : Color.accentColor)
                    .fontWeight(i == store.crumbs.count - 1 ? .semibold : .regular)
            }
            Spacer(minLength: DS.Space.xs)
            if let folder = store.current {
                Text(fmt(folder.size)).font(.dsBodyEmphasis).monospacedDigit().fixedSize()
                HStack(spacing: 2) {
                    Button { showingDetails.toggle() } label: { Image(systemName: "info.circle") }.help("About this folder").accessibilityLabel("About this folder")
                        .popover(isPresented: $showingDetails, arrowEdge: .bottom) { FolderDetails(folder: folder) }
                    Button { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) } label: { Image(systemName: "magnifyingglass") }.help("Show in Finder").accessibilityLabel("Show in Finder")
                    Button { store.refresh(folder) } label: { Image(systemName: "arrow.clockwise") }.help("Measure this folder again").accessibilityLabel("Measure this folder again").disabled(isMeasuring)
                    Button { store.askToDelete([folder.path]) } label: { Image(systemName: "trash") }.help("Delete this folder…").accessibilityLabel("Delete this folder").disabled(isMeasuring || folder.parent == nil)
                }
                .buttonStyle(DSIconButtonStyle())
            }
        }
        .padding(.horizontal, DS.Space.lg).padding(.vertical, 5)
        .background(DS.Palette.fill)
    }

    @ViewBuilder private var detailBody: some View {
        switch store.view {
        case .health: OverviewView(health: health, storage: storage, ledger: ledger) { store.view = $0 }
        case .activity: ActivityView(activity: activity)
        case .cleanup:
            CleanScreen(center: storage.cleaning, checks: checks, isRemoving: store.removing != nil, startsAutomatically: startsAutomaticWork) { store.askToDelete($0) }
        case .aiStorage: AIStorageView(store: store, service: aiStorage)
        case .projects: MemoryView(health: health, ledger: ledger, refreshes: startsAutomaticWork)
        case .performance: PerfView()
        case .folders: FoldersView()
        case .treemap: TreemapView()
        case .top: LargestView()
        case .dupes: DuplicatesView()
        case .history:
            HistoryView(onScanAgain: { path in
                store.view = .folders
                store.scan(path: path)
            })
        case .apps: AppsView(automaticallyLoads: startsAutomaticWork)
        case .startup: StartupView(service: startupService, automaticallyScans: startsAutomaticWork)
        case .maintenance: MaintenanceView(automaticallyLoads: startsAutomaticWork)
        case .advanced: SystemView(automaticallyReads: startsAutomaticWork)
        }
    }

    private var welcome: some View {
        VStack(spacing: DS.Space.md) {
            IconPlate(symbol: "internaldrive", size: 56)
            VStack(spacing: DS.Space.xxs + 2) {
                Text("See where your space went").font(.dsTitle)
                Text("A scan only reads sizes. It takes about half a minute for the home folder.")
                    .font(.dsBody).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            HStack(spacing: DS.Space.xs) {
                Button("Scan whole Mac") { store.scanMac() }.buttonStyle(DSButtonStyle(kind: .primary))
                Button("Home folder only") { store.scan(path: NSHomeDirectory()) }.buttonStyle(DSButtonStyle(kind: .secondary))
            }
        }
        .padding(DS.Space.xl)
    }

    private var scanOverlay: some View {
        VStack(spacing: 10) {
            ProgressView()
            Text("\(fmtCount(store.progress.files)) files · \(fmt(store.progress.bytes))")
                .font(.callout).monospacedDigit()
            Text(String(format: "%.1fs", store.progress.elapsed))
                .font(.caption).foregroundStyle(.secondary)
            Button("Cancel") { store.cancelScan() }.controlSize(.small)
        }
        .padding(26)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 18)
    }

    private var selectionBar: some View {
        HStack(spacing: DS.Space.sm) {
            Text("\(store.picks.count) selected, \(fmt(store.pickedBytes))").font(.dsBodyEmphasis).monospacedDigit()
            Spacer()
            Button("Clear") { store.clearPicks() }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
            Button("Delete…") { store.askToDelete(Array(store.picks.keys)) }
                .buttonStyle(DSButtonStyle(kind: .primary, compact: true, tint: DS.Palette.destructive))
        }
        .padding(.horizontal, DS.Space.md).padding(.vertical, DS.Space.xs)
        .background(DS.Palette.surface)
    }
}

// MARK: - About a folder

/// The facts a row has no room for.
struct FolderDetails: View {
    let folder: FSNode

    var body: some View {
        let gate = Safety.canDelete(folder.path)
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Text(folder.name).font(.dsHeadline).lineLimit(2)
            Text(folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.dsCaption).foregroundStyle(.secondary).textSelection(.enabled)
            VStack(spacing: 0) {
                row("On disk", fmt(folder.size))
                if folder.logical > folder.size { row("In Finder", fmt(folder.logical), note: "Some of it is empty space or compressed.") }
                if folder.shared > 0 { row("Shared with copies", fmt(folder.shared), note: "Deleting only this folder does not free it.") }
                row("Files", fmtCount(folder.files))
                if folder.mtime > 0 { row("Changed", Date(timeIntervalSince1970: folder.mtime).formatted(date: .abbreviated, time: .omitted)) }
                if folder.parent != nil { row("Share of its folder", String(format: "%.0f%%", folder.shareOfParent * 100)) }
            }
            if !gate.ok { Label("Can’t be deleted here: \(gate.why).", systemImage: "lock").font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(DS.Space.md).frame(width: 300, alignment: .leading)
    }

    private func row(_ name: String, _ value: String, note: String = "") -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack { Text(name).foregroundStyle(.secondary); Spacer(minLength: DS.Space.xs); Text(value).monospacedDigit() }.font(.dsBody)
            if !note.isEmpty { Text(note).font(.dsCaption).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4)
        .overlay(alignment: .bottom) { Divider() }
    }
}
