import SwiftUI

/// Finds what is large but only a person can judge. Kept for as long as the window is open,
/// so moving between screens never measures twice.
@MainActor
final class WorthChecking: ObservableObject {
    @Published private(set) var groups: [CategoryGroup] = []
    @Published private(set) var looking = false
    @Published private(set) var at: Date?
    private let analyzers: [Categories.Analyzer]

    init(analyzers: [Categories.Analyzer] = Categories.analyzers) { self.analyzers = analyzers }

    func lookOnce() { if at == nil { look() } }

    func look() {
        guard !looking else { return }
        looking = true
        let analyzers = analyzers
        Task { [weak self] in
            var found: [CategoryGroup] = []
            for analyzer in analyzers {
                let group = await Task.detached(priority: .utility) { analyzer.run() }.value
                guard let self else { return }
                found.append(group)
                if self.at == nil { self.show(found) }      // fill in as it goes, the first time
            }
            guard let self else { return }
            self.show(found); self.looking = false; self.at = Date()
        }
    }

    private func show(_ found: [CategoryGroup]) {
        groups = found.filter { !$0.findings.isEmpty || $0.needsFullDiskAccess }.sorted { $0.totalSize > $1.totalSize }
    }

    /// Drops what is no longer there.
    func forgetGone() {
        for index in groups.indices { groups[index].findings.removeAll { $0.paths.allSatisfy { var st = stat(); return lstat($0, &st) != 0 } } }
        groups.removeAll { $0.findings.isEmpty && !$0.needsFullDiskAccess }
    }
}

/// One click for what nothing needs, and a list of large things to decide about.
struct CleanScreen: View {
    @ObservedObject var center: CleanCenter
    @ObservedObject var checks: WorthChecking
    /// Whether a removal is under way; findings are checked again when it ends.
    var isRemoving = false
    var startsAutomatically = true
    let onDelete: ([String]) -> Void
    /// What the open dialog names. Exactly this is deleted, even if the list changes meanwhile.
    @State private var asking: [CleanItem]?

    var body: some View {
        ScrollView { snapshotContent }
            .alert("Delete \(fmt((asking ?? []).reduce(0) { $0 + $1.bytes }))?",
                   isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { items in
                Button("Delete", role: .destructive) { center.clean(items) }
                Button("Cancel", role: .cancel) {}
            } message: { items in Text("\(CleanSummary.names(of: items)). \(CleanButtons.warning)") }
            .onAppear { if startsAutomatically { center.open(.window); checks.lookOnce() } }
            .onDisappear { center.close(.window) }
            .onChange(of: isRemoving) { _, removing in if !removing { checks.forgetGone() } }
    }

    var snapshotContent: some View {
        PageContent {
            Panel(title: "Safe to delete", detail: "Files nothing needs any more, and caches that fill again by themselves.") {
                Button { center.look() } label: { Label("Look again", systemImage: "arrow.clockwise") }
                    .buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(center.isBusy)
            } content: {
                if center.phase == .cleaning || center.outcome != nil { CleanCard(center: center) {} }
                if center.phase != .cleaning {
                    CleanRows(center: center)
                    CleanButtons(center: center) { asking = center.chosenItems }
                }
            }
            Panel(title: "Worth checking", detail: "Large things only you can judge. Nothing here is chosen for you.") {
                if checks.looking { ProgressView().controlSize(.small) }
                Button { checks.look() } label: { Label("Look again", systemImage: "arrow.clockwise") }
                    .buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(checks.looking)
            } content: {
                if checks.groups.isEmpty {
                    Text(checks.looking || checks.at == nil ? "Measuring. The first look takes up to a minute." : "Nothing large to decide about.")
                        .font(.dsBody).foregroundStyle(.secondary)
                }
                VStack(spacing: 0) {
                    ForEach(checks.groups) { group in
                        CheckGroup(group: group, onDelete: onDelete)
                        if group.id != checks.groups.last?.id { Divider() }
                    }
                }
            }
        }
    }
}

private struct CheckGroup: View {
    let group: CategoryGroup
    let onDelete: ([String]) -> Void
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: DS.Space.sm - 2) {
                    IconPlate(symbol: group.icon, size: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.name).font(.dsBodyEmphasis)
                        Text(group.needsFullDiskAccess && group.findings.isEmpty ? "Needs Full Disk Access to be measured." : group.explanation)
                            .font(.dsCaption).foregroundStyle(.secondary).lineLimit(isOpen ? nil : 1)
                    }
                    Spacer(minLength: DS.Space.xs)
                    if group.totalSize > 0 { Text(fmt(group.totalSize)).font(.dsBodyEmphasis).monospacedDigit() }
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen {
                ForEach(group.findings) { finding in
                    HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(finding.title).font(.dsBody).lineLimit(1).truncationMode(.middle)
                            Text(finding.detail + (finding.logicalSize.map { " Shows as \(fmt($0)) in Finder." } ?? ""))
                                .font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: DS.Space.xs)
                        Text(fmt(finding.size)).font(.dsBody).monospacedDigit()
                        Button { reveal(finding) } label: { Image(systemName: "folder") }
                            .buttonStyle(DSIconButtonStyle()).help("Show in Finder").accessibilityLabel("Show \(finding.title) in Finder")
                        Button("Delete…") { onDelete(finding.paths) }
                            .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    }
                    .padding(.leading, 38).padding(.vertical, 3)
                }
            }
        }
        .padding(.vertical, DS.Space.xs)
    }

    private func reveal(_ finding: CategoryFinding) {
        NSWorkspace.shared.activateFileViewerSelecting(finding.paths.map { URL(fileURLWithPath: $0) })
    }
}
