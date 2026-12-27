import SwiftUI

/// Loads and holds the saved summaries of past scans.
@MainActor
final class HistoryStore: ObservableObject {
    @Published var entries: [HistoryEntry]
    init(entries: [HistoryEntry] = []) { self.entries = entries }

    func reload() { entries = History.loadAll() }
    func delete(_ entry: HistoryEntry) {
        History.delete(entry)
        entries.removeAll { $0.id == entry.id }
    }
}

/// How your folders grew from one scan to the next.
struct HistoryView: View {
    @StateObject private var store: HistoryStore
    @State private var beforeID: String?
    @State private var afterID: String?
    @State private var showsAll = false

    /// Starts a new scan; a saved summary cannot bring the whole map back.
    let onScanAgain: (String) -> Void

    /// `entries` fills the page with made-up scans for a drawing.
    init(entries: [HistoryEntry] = [], onScanAgain: @escaping (String) -> Void = { _ in }) {
        self.onScanAgain = onScanAgain
        _store = StateObject(wrappedValue: HistoryStore(entries: entries))
        let pair = Self.newestPair(entries)
        _beforeID = State(initialValue: pair.before); _afterID = State(initialValue: pair.after)
    }

    var body: some View {
        ScrollView { snapshotContent }
        .onAppear { store.reload(); choose() }
        .onReceive(NotificationCenter.default.publisher(for: History.didChange).receive(on: RunLoop.main)) { _ in store.reload(); choose() }
    }

    var snapshotContent: some View {
        PageContent {
            if store.entries.isEmpty {
                Panel(title: "No scans yet") {
                    Text("Each finished scan is remembered here, so you can see what grew.").font(.dsBody).foregroundStyle(.secondary)
                }
            } else {
                if store.entries.count > 1 { compare }
                if trend.count > 1 {
                    Panel(title: "Free space at each scan") {
                        TrendChart(values: trend).frame(height: 96)
                            .accessibilityLabel("Free space from \(fmt(Int64(trend[0]))) to \(fmt(Int64(trend[trend.count - 1])))")
                    }
                }
                scans
            }
        }
    }

    private var trend: [Double] { store.entries.compactMap { $0.diskFreeAtScan.map(Double.init) } }

    /// Begins with the last two scans of the same folder, the comparison most people want.
    private func choose() {
        let known = Set(store.entries.map(\.id))
        if let beforeID, let afterID, known.contains(beforeID), known.contains(afterID) { return }
        let pair = Self.newestPair(store.entries)
        beforeID = pair.before; afterID = pair.after
    }

    private static func newestPair(_ entries: [HistoryEntry]) -> (before: String?, after: String?) {
        guard let last = entries.last else { return (nil, nil) }
        return (entries.dropLast().last { $0.root == last.root }?.id, last.id)
    }

    // MARK: Compare

    private var compare: some View {
        Panel(title: "What changed") {
            HStack(spacing: DS.Space.xs) {
                picker("Before", $beforeID)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                picker("After", $afterID)
            }
        } content: {
            if let before = store.entries.first(where: { $0.id == beforeID }), let after = store.entries.first(where: { $0.id == afterID }) {
                let rows = History.diff(before, after).filter { $0.delta != 0 }
                if before.root != after.root {
                    hint("Choose two scans of the same folder.")
                } else if rows.isEmpty {
                    hint("No folder changed size between these two.")
                } else {
                    VStack(spacing: 0) {
                        ForEach(rows.prefix(showsAll ? 60 : 12)) { row in
                            HStack {
                                Text(row.name).font(.dsBodyEmphasis).lineLimit(1)
                                if row.status == .appeared { Text("new").font(.dsCaption).foregroundStyle(.secondary) }
                                if row.status == .vanished { Text("gone").font(.dsCaption).foregroundStyle(.secondary) }
                                Spacer()
                                Text("\(fmt(row.before)) → \(fmt(row.after))").font(.dsCaption).monospacedDigit().foregroundStyle(.secondary)
                                Text((row.delta > 0 ? "+" : "−") + fmt(abs(row.delta))).font(.dsBodyEmphasis).monospacedDigit()
                                    .foregroundStyle(row.delta > 0 ? DS.Palette.warning : DS.Palette.good).frame(width: 92, alignment: .trailing)
                            }
                            .padding(.vertical, 5)
                            Divider()
                        }
                    }
                    if rows.count > 12 { Button(showsAll ? "Show fewer" : "Show all \(min(60, rows.count))") { showsAll.toggle() }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true)) }
                    if !before.canInferMissingChildren || !after.canInferMissingChildren {
                        hint("Each scan keeps only its largest folders, so small ones can be missing here.")
                    }
                }
            } else {
                hint("Choose two scans of the same folder.")
            }
        }
    }

    private func hint(_ text: String) -> some View { Text(text).font(.dsCaption).foregroundStyle(.secondary) }

    private func picker(_ label: String, _ selection: Binding<String?>) -> some View {
        let severalPlaces = Set(store.entries.map(\.root)).count > 1
        return Picker(label, selection: selection) {
            Text("Choose…").tag(String?.none)
            ForEach(store.entries.reversed()) { one in
                let when = one.scannedAt.formatted(.dateTime.day().month().hour().minute())
                Text(severalPlaces ? "\(when), \(name(one.root))" : when).tag(String?.some(one.id))
            }
        }
        .labelsHidden().frame(maxWidth: 210)
    }

    fileprivate func name(_ root: String) -> String {
        root == "/" ? "whole Mac" : root == NSHomeDirectory() ? "home folder" : (root as NSString).lastPathComponent
    }

    // MARK: List

    private var scans: some View {
        Panel(title: "Past scans") {
            VStack(spacing: 0) {
                ForEach(store.entries.reversed()) { one in
                    row(one)
                    if one.id != store.entries.first?.id { Divider() }
                }
            }
        }
    }
}

extension HistoryView {
    fileprivate func row(_ one: HistoryEntry) -> some View {
        let place = name(one.root)
        let title = place.prefix(1).uppercased() + place.dropFirst()
        let when = one.scannedAt.formatted(date: .abbreviated, time: .shortened)
        let detail = "\(when), \(fmtCount(one.files)) files\(one.partial ? ", some folders were not readable" : "")"
        return HStack(spacing: DS.Space.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.dsBodyEmphasis).lineLimit(1).help(one.root)
                Text(detail).font(.dsCaption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(fmt(one.bytes)).font(.dsBody).monospacedDigit()
            Button("Scan again") { onScanAgain(one.root) }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
            Button { store.delete(one) } label: { Image(systemName: "xmark") }
                .buttonStyle(DSIconButtonStyle()).help("Forget this scan").accessibilityLabel("Forget this scan")
        }
        .padding(.vertical, 4)
    }
}

private struct TrendChart: View {
    let values: [Double]

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, let top = values.max(), top > 0 else { return }
            var line = Path()
            for (i, value) in values.enumerated() {
                let across = CGFloat(i) / CGFloat(values.count - 1), up = CGFloat(value / top)
                let point = CGPoint(x: size.width * across, y: size.height - up * (size.height - 4) - 2)
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(DS.Palette.accent), style: StrokeStyle(lineWidth: 1.6, lineJoin: .round))
        }
    }
}
