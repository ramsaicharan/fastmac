import SwiftUI

/// Where the memory went, by project and by app, and the servers nobody is connected to.
struct MemoryView: View {
    @ObservedObject var health: HealthMonitor
    @ObservedObject var ledger: LedgerMonitor
    var refreshes = true
    @State private var open: Set<String>
    @State private var stopping: Ledger.Server?

    init(health: HealthMonitor, ledger: LedgerMonitor, refreshes: Bool = true, open: Set<String> = []) {
        self.health = health; self.ledger = ledger; self.refreshes = refreshes
        _open = State(initialValue: open)
    }

    var body: some View {
        ScrollView { snapshotContent }
            .task {
                // More often than in the background, and only while someone is looking.
                while refreshes, !Task.isCancelled {
                    ledger.refreshIfStale(10)
                    try? await Task.sleep(for: .seconds(12))
                }
            }
            .confirmationDialog("Stop \(stopping?.title ?? "this server")?", isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } }), titleVisibility: .visible) {
                Button("Stop server", role: .destructive) { if let server = stopping { ledger.stop([server]) { _ in .evenInUse } }; stopping = nil }
                Button("Cancel", role: .cancel) { stopping = nil }
            } message: {
                if let server = stopping {
                    Text("\(server.connections > 0 ? "Something is connected to it, perhaps an open page. " : "")It is asked to quit. No files change.")
                }
            }
    }

    var snapshotContent: some View {
        PageContent {
            if let sample = health.sample { summary(sample) }
            if let outcome = ledger.outcome { DoneCard(text: outcome) { ledger.outcome = nil } }
            if !ledger.idle.isEmpty {
                Panel(title: "Idle servers", detail: "Nothing is connected to these. You can start one again when you need it.") {
                    ServerRows(ledger: ledger)
                    ServerButtons(ledger: ledger)
                }
            }
            if let owners = ledger.ledger?.owners, !owners.isEmpty {
                Panel(title: "By project and app") {
                    InfoButton("What each program really holds, including memory macOS has compressed or moved to disk. That is why the total can be more than this Mac has. Programs belonging to other users and to macOS itself are not listed.")
                } content: {
                    VStack(spacing: 0) {
                        ForEach(owners) { owner in
                            row(owner, largest: owners[0].bytes)
                            if owner.id != owners.last?.id { Divider() }
                        }
                    }
                }
            } else {
                Text("Reading what runs on this Mac…").font(.dsBody).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Summary

    private func summary(_ sample: HealthSample) -> some View {
        let memory = sample.memory, total = Double(max(1, memory.total))
        let parts: [(String, Int64, Color)] = [("Apps", memory.apps, DS.Palette.accent), ("macOS", memory.system, .purple),
                                               ("Compressed", memory.compressor, DS.Palette.warning), ("Available", memory.available, DS.Palette.fillStrong)]
        return VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                Text("\(fmt(memory.used))").font(.dsMetric).dsNumeric(memory.used)
                Text("of \(fmt(memory.total)) in use").font(.dsBody).foregroundStyle(.secondary)
                Spacer()
                StatusPill(text: "\(sample.memoryPressure.title) pressure", color: sample.memoryStatus.color)
            }
            GeometryReader { box in
                HStack(spacing: 2) {
                    ForEach(parts, id: \.0) { part in Rectangle().fill(part.2).frame(width: max(0, (box.size.width - 6) * Double(part.1) / total)) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .frame(height: 14)
            HStack(spacing: DS.Space.md) {
                ForEach(parts, id: \.0) { part in
                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 2).fill(part.2).frame(width: 9, height: 9)
                        Text("\(part.0) \(fmt(part.1))").font(.dsCaption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    .help(part.0 == "Available" ? "Free, or holding copies of files that macOS drops when something needs the room" : "")
                }
                Spacer()
                if sample.swapAvailable, memory.swapUsed > 0 {
                    Text("\(fmt(memory.swapUsed)) more on disk (swap)").font(.dsCaptionEmphasis).monospacedDigit()
                        .foregroundStyle(sample.swapLoad == .comfortable ? .secondary : sample.swapLoad.color)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(padding: DS.Space.md)
    }

    // MARK: One project or app

    private func row(_ owner: Ledger.Owner, largest: Int64) -> some View {
        let key = "\(owner.kind)", isOpen = open.contains(key)
        return VStack(alignment: .leading, spacing: DS.Space.sm) {
            Button { if isOpen { open.remove(key) } else { open.insert(key) } } label: {
                HStack(spacing: DS.Space.sm) {
                    OwnerLine(owner: owner, largest: largest)
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityHint(isOpen ? "Hides what runs in it" : "Shows what runs in it")
            if isOpen { inside(owner).padding(.leading, 26) }
        }
        .padding(.vertical, DS.Space.sm - 2)
    }

    private func inside(_ owner: Ledger.Owner) -> some View {
        let servers = ledger.ledger?.servers.filter { server in owner.processes.contains { $0.identity == server.process.identity } } ?? []
        return VStack(alignment: .leading, spacing: DS.Space.xs) {
            ForEach(servers) { server in
                HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(server.copy ?? "Server").font(.dsBodyEmphasis)
                        Text(server.detail(now: Date())).font(.dsCaption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let port = server.knownPorts.first, let page = URL(string: "http://localhost:\(port)") {
                        Button("Open") { NSWorkspace.shared.open(page) }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).help(page.absoluteString)
                    }
                    Button("Stop…") { stopping = server }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).disabled(ledger.stopping)
                    amount(server.bytes)
                }
            }
            ForEach(owner.groups(without: servers), id: \.name) { group in
                HStack {
                    Text(group.name).font(.dsBody).lineLimit(1)
                    if group.count > 1 { Text("× \(group.count)").font(.dsCaption).foregroundStyle(.secondary).monospacedDigit() }
                    Spacer()
                    amount(group.bytes)
                }
            }
        }
    }

    private func amount(_ bytes: Int64) -> some View {
        Text(fmt(bytes)).font(.dsBody).monospacedDigit().foregroundStyle(.secondary).frame(width: 78, alignment: .trailing)
    }
}

extension Ledger.Owner {
    /// Everything but the servers, one line per program, largest first; the small rest in one.
    func groups(without servers: [Ledger.Server], limit: Int = 6) -> [(name: String, count: Int, bytes: Int64)] {
        let listed = Set(servers.map(\.process.identity))
        var groups = Dictionary(grouping: processes.filter { !listed.contains($0.identity) }) { process in
            process.agent.map { "\($0) session" } ?? (process.isTestBrowser ? "Test browser" : process.name)
        }.map { (name: $0.key, count: $0.value.count, bytes: $0.value.reduce(0) { $0 + $1.bytes }) }
        groups.sort { ($0.bytes, $1.name) > ($1.bytes, $0.name) }
        guard groups.count > limit else { return groups }
        let rest = groups[(limit - 1)...]
        return groups[..<(limit - 1)] + [(name: "Other programs", count: rest.reduce(0) { $0 + $1.count }, bytes: rest.reduce(0) { $0 + $1.bytes })]
    }
}
