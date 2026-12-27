import SwiftUI

// MARK: - One thing on disk

/// Something that can be ticked, opened and deleted.
struct SpaceItem: Identifiable {
    let path: String
    let name: String
    let size: Int64
    /// The mapped folder; nil for a file.
    var node: FSNode?
    var note = ""
    var id: String { path }

    init(_ node: FSNode) { path = node.path; name = node.name; size = node.size; self.node = node }
    init(_ file: BigFile, note: String) { path = file.path; name = file.name; size = file.size; self.note = note }

    static func age(_ days: Int) -> String {
        switch days {
        case ..<1: "changed today"
        case ..<31: "changed \(days) day\(days == 1 ? "" : "s") ago"
        case ..<365: "changed \(days / 30) month\(days / 30 == 1 ? "" : "s") ago"
        default: "changed \(days / 365) year\(days / 365 == 1 ? "" : "s") ago"
        }
    }
}

struct SpaceRow: View {
    let item: SpaceItem
    let largest: Int64
    /// The size of the folder it is in, to show its share.
    var whole: Int64?
    @EnvironmentObject var store: AppStore
    @State private var hovering = false

    var body: some View {
        let picked = store.isPicked(item.path), opens = !(item.node?.children.isEmpty ?? true)
        HStack(spacing: DS.Space.xs) {
            Toggle("Select \(item.name)", isOn: Binding(get: { picked }, set: { _ in store.togglePick(path: item.path, size: item.size) }))
                .labelsHidden().toggleStyle(.checkbox)
            Image(systemName: item.node == nil ? "doc.fill" : "folder.fill")
                .foregroundStyle(item.node == nil ? Color.secondary : DS.Palette.accent).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.dsBody).lineLimit(1).truncationMode(.middle)
                if !item.note.isEmpty { Text(item.note).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }
            }
            Spacer(minLength: DS.Space.xs)
            HStack(spacing: 2) {
                Button(action: reveal) { Image(systemName: "magnifyingglass") }.help("Show in Finder")
                Button(action: delete) { Image(systemName: "trash") }.help("Delete…")
            }
            .buttonStyle(DSIconButtonStyle()).opacity(hovering ? 1 : 0).accessibilityHidden(true)
            if let whole, whole > 0 {
                Text(String(format: "%.0f%%", Double(item.size) / Double(whole) * 100))
                    .font(.dsCaption).foregroundStyle(.secondary).monospacedDigit().frame(width: 38, alignment: .trailing)
            }
            Text(fmt(item.size)).font(.dsBodyEmphasis).monospacedDigit().frame(width: 82, alignment: .trailing)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary).opacity(opens ? 1 : 0)
        }
        .padding(.horizontal, DS.Space.sm).frame(minHeight: item.note.isEmpty ? 32 : 42)
        .background(alignment: .leading) {
            GeometryReader { box in
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(DS.Palette.accent.opacity(picked ? 0.20 : 0.09))
                    .frame(width: max(2, box.size.width * Double(item.size) / Double(max(largest, 1))))
            }
            .padding(.vertical, 1)
        }
        .background(hovering ? DS.Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture {
            if opens, let node = item.node { store.open(node) } else { store.togglePick(path: item.path, size: item.size) }
        }
        .contextMenu {
            Button("Show in Finder", action: reveal)
            Button(picked ? "Deselect" : "Select") { store.togglePick(path: item.path, size: item.size) }
            if let node = item.node { Button("Measure again") { store.refresh(node) } }
            Divider()
            Button("Delete…", action: delete)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Show in Finder", reveal)
        .accessibilityAction(named: "Delete", delete)
    }

    private func reveal() { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: item.path)]) }
    private func delete() { store.askToDelete([item.path]) }
}

// MARK: - Folders

/// What the open folder holds: its folders and its large files, largest first.
struct FoldersView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        let items = self.items, whole = store.current?.size ?? 0
        let rest = whole - items.reduce(0) { $0 + $1.size }
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(items) { SpaceRow(item: $0, largest: items[0].size, whole: whole) }
                if rest >= 1 << 20 {
                    HStack {
                        Text("Smaller files in this folder").foregroundStyle(.secondary)
                        Spacer()
                        Text(fmt(rest)).monospacedDigit()
                    }
                    .font(.dsBody).padding(.horizontal, DS.Space.sm).padding(.trailing, DS.Space.md).frame(height: 32)
                }
            }
            .padding(DS.Space.sm)
        }
    }

    private var items: [SpaceItem] {
        guard let folder = store.current else { return [] }
        let inside = folder.path == "/" ? "/" : folder.path + "/"
        let files = (store.result?.bigFiles ?? []).filter { $0.path.hasPrefix(inside) && !$0.path.dropFirst(inside.count).contains("/") }
        return (folder.children.map { SpaceItem($0) } + files.map { SpaceItem($0, note: "") }).sorted { $0.size > $1.size }
    }
}

// MARK: - Largest files

/// Every large file under the open folder, and with one switch only the forgotten ones.
struct LargestView: View {
    @EnvironmentObject var store: AppStore
    @State private var onlyOld = false
    private static let shown = 400

    var body: some View {
        let files = self.files
        VStack(spacing: 0) {
            HStack {
                Text(files.isEmpty ? "Files over 50 MB" : "\(fmtCount(files.count)) file\(files.count == 1 ? "" : "s") over 50 MB, \(fmt(files.reduce(0) { $0 + $1.size }))\(files.count > Self.shown ? ". Showing the largest \(Self.shown)" : "")")
                    .font(.dsCaption).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Toggle("Unchanged for a year", isOn: $onlyOld).toggleStyle(.switch).controlSize(.small).font(.dsCaption)
            }
            .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm)
            if files.isEmpty {
                Text(onlyOld ? "Every large file here changed within the last year." : "No file here is over 50 MB.")
                    .font(.dsBody).foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 1) {
                        ForEach(files.prefix(Self.shown)) { file in
                            SpaceRow(item: SpaceItem(file, note: "\(DeleteSheet.folder(of: file.path)), \(SpaceItem.age(file.ageDays))"), largest: files[0].size)
                        }
                    }
                    .padding(DS.Space.sm)
                }
            }
        }
    }

    private var files: [BigFile] {
        guard let folder = store.current?.path else { return [] }
        let inside = folder == "/" ? "/" : folder + "/"
        return (store.result?.bigFiles ?? []).filter { $0.path.hasPrefix(inside) && (!onlyOld || $0.ageDays > 365) }
    }
}

// MARK: - Duplicates

struct DuplicatesView: View {
    @EnvironmentObject var store: AppStore
    /// Drawings are made without a scroll view, which the renderer cannot show.
    var scrolls = true
    private static let shown = 250

    var body: some View {
        if store.duplicates.isEmpty {
            VStack(spacing: DS.Space.sm) {
                if let work = store.analysing, work == .copies {
                    ProgressView()
                    Text(work.title).font(.dsBody).foregroundStyle(.secondary)
                } else {
                    Text(store.searchedDuplicates ? "No extra copies here" : "Find files that are stored twice").font(.dsHeadline)
                    Text("Only files with exactly the same contents count. Copies inside your projects always stay.").font(.dsBody).foregroundStyle(.secondary)
                    Button(store.searchedDuplicates ? "Look again" : "Find duplicates") { store.findDuplicates() }.buttonStyle(DSButtonStyle(kind: .primary)).disabled(store.analysing != nil)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(spacing: 0) {
                summary
                if scrolls { ScrollView { list } } else { list }
            }
        }
    }

    /// Everything that is counted, and everything the button deletes, is on the page.
    private var groups: ArraySlice<DupeGroup> { store.duplicates.prefix(Self.shown) }

    private var summary: some View {
        let bytes = groups.reduce(0) { $0 + $1.wasted }
        return HStack {
            Text("\(fmt(bytes)) in extra copies").font(.dsBodyEmphasis).monospacedDigit()
            if store.duplicates.count > Self.shown { Text("Showing the largest \(Self.shown) of \(fmtCount(store.duplicates.count))").font(.dsCaption).foregroundStyle(.secondary) }
            Spacer()
            Button("Delete every extra copy…") { delete(Array(groups)) }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).disabled(bytes == 0)
        }
        .padding(.horizontal, DS.Space.lg).padding(.top, DS.Space.sm)
    }

    private var list: some View {
        LazyVStack(spacing: DS.Space.xs) { ForEach(groups) { group($0) } }.padding(DS.Space.md)
    }

    private func group(_ group: DupeGroup) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            HStack {
                Text("\(group.paths.count) copies of \(fmt(group.size))").font(.dsBodyEmphasis).monospacedDigit()
                Spacer()
                Button("Delete extras…") { delete([group]) }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(group.extras.isEmpty)
            }
            ForEach(group.paths, id: \.self) { path in
                let stays = group.stays.contains(path)
                HStack(spacing: DS.Space.xs) {
                    Button { store.setStays(path, !stays, in: group) } label: { TickMark(ticked: !stays) }
                        .buttonStyle(.plain).disabled(!group.canGo(path)).help(group.canGo(path) ? "Ticked copies are extra" : "One copy always stays")
                        .accessibilityLabel("Delete the copy at \(path)").accessibilityValue(stays ? "not selected" : "selected")
                    Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.dsCaption).lineLimit(1).truncationMode(.middle).help(path)
                    Spacer(minLength: DS.Space.xs)
                    Text(stays ? "Stays" : "Extra").font(.dsCaptionEmphasis).foregroundStyle(stays ? DS.Palette.good : .secondary)
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) } label: { Image(systemName: "magnifyingglass") }
                        .buttonStyle(DSIconButtonStyle()).help("Show in Finder").accessibilityLabel("Show in Finder")
                }
            }
        }
        .dsCard(padding: DS.Space.sm)
    }

    private func delete(_ groups: [DupeGroup]) {
        var copies: [String: String] = [:]
        for group in groups {
            // Compared with a copy that is really still there; without one, nothing goes.
            guard let kept = group.paths.first(where: { group.stays.contains($0) && isStillThere($0, size: group.size) }) else { continue }
            for path in group.extras { copies[path] = kept }
        }
        store.askToDelete(copies.keys.sorted(), copies: copies)
    }

    private func isStillThere(_ path: String, size: Int64) -> Bool {
        var st = stat()
        return lstat(path, &st) == 0 && st.st_mode & S_IFMT == S_IFREG && Int64(st.st_size) == size
    }
}

// MARK: - Apps

struct AppsView: View {
    @EnvironmentObject var store: AppStore
    var automaticallyLoads = true
    @State private var stillOpen: AppFootprint?

    var body: some View {
        VStack(spacing: 0) {
            if store.apps.isEmpty {
                VStack(spacing: DS.Space.sm) {
                    if store.analysing == .apps { ProgressView() }
                    Text(store.appsLoaded ? "No apps found" : store.progress.running || store.analysing == .copies ? "Your apps are measured once this is done." : AppStore.Work.apps.title).font(.dsBody).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(store.apps) {
                    TableColumn("App") { Text($0.name).lineLimit(1) }
                    TableColumn("App size") { app in Text(fmt(app.bundleSize)).monospacedDigit().foregroundStyle(.secondary) }.width(80)
                    TableColumn("Its data") { app in
                        Text(app.leftoverSize > 0 ? fmt(app.leftoverSize) : "–").monospacedDigit().foregroundStyle(.secondary)
                            .help(app.leftovers.map { $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: "\n"))
                    }.width(80)
                    TableColumn("Total") { app in Text(fmt(app.total)).monospacedDigit() }.width(80)
                    TableColumn("Last opened") { app in
                        Text(app.daysSinceUse.map { $0 == 0 ? "today" : "\($0) day\($0 == 1 ? "" : "s") ago" } ?? "unknown").foregroundStyle(.secondary).monospacedDigit()
                    }.width(96)
                    TableColumn("") { app in Button("Remove…") { remove(app) }.controlSize(.small) }.width(82)
                }
            }
            if !store.orphans.isEmpty { leftovers }
        }
        .onAppear { if automaticallyLoads { store.loadApps() } }
        .onChange(of: store.canLoadApps) { _, can in if automaticallyLoads && can { store.loadApps() } }
        .alert("Quit \(stillOpen?.name ?? "the app") first", isPresented: Binding(get: { stillOpen != nil }, set: { if !$0 { stillOpen = nil } })) {
            Button("OK") { stillOpen = nil }
        } message: { Text("It is open, and removing it now could damage what it is working on.") }
    }

    private func remove(_ app: AppFootprint) {
        let isOpen = NSWorkspace.shared.runningApplications.contains { $0.bundleURL?.standardizedFileURL.path == app.path }
        if isOpen { stillOpen = app; return }
        store.askToDelete([app.path] + app.leftovers, trashOnly: "The data was matched by name, so an app goes to the Trash, where you can still put it back.")
    }

    private var leftovers: some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Divider()
            HStack(spacing: DS.Space.xs) {
                Text("Data without an app").font(.dsHeadline)
                InfoButton("No app on this Mac matches these folders by name. A command-line tool or another app may still use them, so look before you delete.")
            }
            .padding(.top, DS.Space.xs)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(store.orphans) { data in
                        HStack(spacing: DS.Space.xs) {
                            Text(data.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle).help(data.path)
                            Spacer(minLength: DS.Space.xs)
                            Text(fmt(data.size)).monospacedDigit()
                            Button("Delete…") { store.askToDelete([data.path], trashOnly: "It was matched by name only, so it goes to the Trash, where you can still put it back.") }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
                        }
                        .font(.dsBody).padding(.vertical, 2)
                    }
                }
            }
            .frame(maxHeight: 170)
        }
        .padding(.horizontal, DS.Space.lg).padding(.bottom, DS.Space.sm)
    }
}
