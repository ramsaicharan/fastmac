import SwiftUI
import Carbon

struct PaletteEntry: Identifiable {
    enum Action { case navigate(ViewKind), quit(QuickActionApp), stop(Ledger.Server), scan(wholeMac: Bool), settings, models }
    let id: String
    let title: String
    let detail: String
    let icon: String
    let action: Action

    /// Words a person might type for a page that its title does not contain.
    static func hint(_ view: ViewKind) -> String {
        switch view {
        case .health: "Is this Mac slow? What needs attention"
        case .activity: "Memory, CPU and network over time"
        case .cleanup: "Free up space: caches, junk and leftovers"
        case .aiStorage: "Ollama, LM Studio and Hugging Face models"
        case .projects: "What uses memory (RAM), by project. Stop idle servers"
        case .performance: "What is slow or busy: CPU and memory of every process"
        case .folders: "What fills each folder"
        case .treemap: "The disk as a map of tiles"
        case .top: "Big and old files"
        case .dupes: "The same file stored more than once"
        case .history: "What grew since the last scan"
        case .apps: "Uninstall apps and see what they left"
        case .startup: "What opens at login or runs in the background"
        case .maintenance: "Repairs, snapshots, DNS and Spotlight"
        case .advanced: "Network, battery, graphics, sleep and Docker"
        }
    }

    static var pages: [PaletteEntry] {
        ViewKind.allCases.map { .init(id: "0-" + $0.rawValue, title: $0.fullTitle, detail: hint($0), icon: $0.icon, action: .navigate($0)) }
    }
}

enum PaletteSearch {
    static func filter(_ entries: [PaletteEntry], query: String) -> [PaletteEntry] {
        let terms = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return entries.filter { entry in terms.allSatisfy { (entry.title + " " + entry.detail).localizedCaseInsensitiveContains($0) } }
            .sorted { a, b in
                let ap = !query.isEmpty && a.title.lowercased().hasPrefix(query.lowercased())
                let bp = !query.isEmpty && b.title.lowercased().hasPrefix(query.lowercased())
                return ap != bp ? ap : a.id < b.id
            }
    }
}

struct CommandPaletteView: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var activity: ActivityMonitor
    @ObservedObject var ledger: LedgerMonitor
    @StateObject private var apps = QuickActionsModel()
    @State private var query = ""
    @State private var selection: String?
    @State private var pending: PaletteEntry?
    @State private var busy = false
    @State private var message: String?
    @FocusState private var searchFocused: Bool

    private var entries: [PaletteEntry] {
        var list = PaletteEntry.pages
        list.append(.init(id: "0-scan-home", title: "Scan home folder", detail: "Measure what fills it", icon: "house", action: .scan(wholeMac: false)))
        list.append(.init(id: "0-scan-mac", title: "Scan whole Mac", detail: "Measure everything on the disk", icon: "internaldrive", action: .scan(wholeMac: true)))
        list.append(.init(id: "0-settings", title: "Settings", detail: "Menu bar, monitoring, alerts and permissions", icon: "gearshape", action: .settings))
        list.append(.init(id: "0-models", title: "Loaded AI models", detail: "See and unload what Ollama or LM Studio holds in memory", icon: "sparkles", action: .models))
        list += (ledger.ledger?.servers ?? []).map {
            .init(id: "1-\($0.id.pid)", title: "Stop \($0.title)", detail: "\(fmt($0.bytes)), \($0.detail(now: Date()))", icon: "stop.circle", action: .stop($0))
        }
        list += apps.apps.map { .init(id: "2-" + $0.id, title: "Quit " + $0.name, detail: "Asks it to quit normally", icon: "app", action: .quit($0)) }
        return list
    }
    private var results: [PaletteEntry] { PaletteSearch.filter(entries, query: query) }
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search pages, apps and servers", text: $query).textFieldStyle(.plain)
                    .font(.dsTitle).focused($searchFocused).onSubmit { executeSelected() }
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(busy)
            }
            Divider()
            if results.isEmpty { ContentUnavailableView.search(text: query).frame(height: 340) }
            else {
                List(selection: $selection) {
                    ForEach(results) { entry in
                        Button { choose(entry) } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title).font(.dsBodyEmphasis)
                                    Text(entry.detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
                                }
                            } icon: { Image(systemName: entry.icon).foregroundStyle(DS.Palette.accent).frame(width: 22) }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 3).contentShape(Rectangle())
                        }.buttonStyle(.plain).tag(entry.id).disabled(busy)
                    }
                }.listStyle(.plain).frame(height: 340)
            }
            HStack {
                Text(message ?? "").font(.dsCaption).lineLimit(2)
                Spacer()
                Text(store.commandShortcutRegistered ? "⌥⌘K opens this from any app" : "⌘K").font(.dsCaption).foregroundStyle(.secondary)
            }
        }.padding(DS.Space.lg).frame(width: 600)
        .interactiveDismissDisabled(busy)
        .onAppear { apps.refresh(snapshot: activity.latest); ledger.refreshIfStale(); searchFocused = true; selection = results.first?.id }
        .onChange(of: query) { _, _ in selection = results.first?.id }
        .onMoveCommand { direction in
            let values = results
            guard !values.isEmpty else { return }
            let index = values.firstIndex(where: { $0.id == selection }) ?? 0
            if direction == .down { selection = values[min(index + 1, values.count - 1)].id }
            if direction == .up { selection = values[max(0, index - 1)].id }
        }
        .alert(pending.map { $0.title + "?" } ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Cancel", role: .cancel) { pending = nil }
            Button(confirmTitle, role: .destructive) { if let item = pending { perform(item) }; pending = nil }
        } message: { Text(confirmation) }
    }
    private var confirmTitle: String {
        switch pending?.action { case .stop: "Stop"; case .quit: "Quit"; default: "Confirm" }
    }
    private var confirmation: String {
        guard let pending else { return "" }
        switch pending.action {
        case .quit(let app): return PerfActions.confirmation(identity: app.identity, force: false)
        case .stop(let server): return server.detail(now: Date()) + " It asks the server to quit."
        default: return ""
        }
    }
    private func executeSelected() { if let item = results.first(where: { $0.id == selection }) ?? results.first { choose(item) } }
    private func choose(_ entry: PaletteEntry) {
        guard !busy else { return }
        switch entry.action {
        case .navigate(let view): store.view = view; dismiss()
        case .models: store.aiShowsLoadedModels = true; store.view = .aiStorage; dismiss()
        case .scan(let wholeMac): store.view = .folders; if wholeMac { store.scanMac() } else { store.scan(path: NSHomeDirectory()) }; dismiss()
        case .settings: dismiss(); DispatchQueue.main.async { MenuActions.shared.openSettings() }
        case .quit, .stop: pending = entry
        }
    }
    private func perform(_ entry: PaletteEntry) {
        busy = true
        Task { @MainActor in
            switch entry.action {
            case .quit(let app): message = await apps.terminate(app, force: false).message
            case .stop(let server): ledger.stop([server]) { _ in .evenInUse }; message = "Stopping \(server.title)…"
            default: break
            }
            busy = false
        }
    }
}

/// Carbon's registered hotkey does not require Accessibility or global key logging.
@MainActor
final class CommandShortcut {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void
    init(action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let pointer = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            MainActor.assumeIsolated { Unmanaged<CommandShortcut>.fromOpaque(context).takeUnretainedValue().action() }
            return noErr
        }, 1, &type, pointer, &handler)
        if status == noErr {
            let id = EventHotKeyID(signature: 0x444D4150, id: 1)
            RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(cmdKey | optionKey), id, GetApplicationEventTarget(), 0, &hotKey)
        }
    }
    var registered: Bool { hotKey != nil }
    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
