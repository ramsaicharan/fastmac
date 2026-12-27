import SwiftUI

/// The popup's one card shape: a symbol, what it is, why it matters, at most one button.
struct PopupCard<Trailing: View>: View {
    let symbol: String
    var tint = DS.Palette.accent
    var background = DS.Palette.fill
    let title: String
    var detail = ""
    /// nil shows no bar.
    var progress: Double?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: DS.Space.sm - 2) {
            IconPlate(symbol: symbol, tint: tint, size: 30)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.dsBodyEmphasis).lineLimit(2).dsNumeric(title)
                if let progress {
                    MeterBar(fraction: progress, tint: tint, height: 4)
                } else if !detail.isEmpty {
                    Text(detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(3)
                }
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
        .padding(DS.Space.sm - 2)
        .background(background, in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
        // .contain, not .combine: combining would fold the button into one spoken label and
        // leave nothing a VoiceOver user could press.
        .accessibilityElement(children: .contain)
    }
}

/// What the last clean or stop did, until it is dismissed.
struct DoneCard: View {
    let text: String
    let onDismiss: () -> Void

    var body: some View {
        PopupCard(symbol: "checkmark", tint: DS.Palette.good, title: "Done", detail: text) {
            Button(action: onDismiss) { Image(systemName: "xmark") }
                .buttonStyle(DSIconButtonStyle()).help("Dismiss").accessibilityLabel("Dismiss")
        }
    }
}

/// Servers nothing is connected to. Quiet when they hold too little to matter.
struct ServersCard: View {
    @ObservedObject var ledger: LedgerMonitor
    let onReview: () -> Void

    var body: some View {
        let idle = ledger.idle, held = idle.reduce(0) { $0 + $1.bytes }
        if let outcome = ledger.outcome {
            DoneCard(text: outcome) { ledger.outcome = nil }
        } else if ledger.stopping {
            PopupCard(symbol: "server.rack", title: "Stopping…") { ProgressView().controlSize(.small) }
        } else if held >= LedgerMonitor.worthStopping {
            PopupCard(symbol: "server.rack", title: "\(idle.count) idle server\(idle.count == 1 ? " holds" : "s hold") \(fmt(held))", detail: Self.names(idle)) {
                Button("Stop…", action: onReview).buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    .help("See which ones, then stop them")
            }
        }
    }

    /// "Game: bicycles, motorbikes and 1 more"
    static func names(_ servers: [Ledger.Server]) -> String {
        let projects = Set(servers.map(\.project))
        var names = servers.map { projects.count == 1 ? $0.copy ?? "the project itself" : $0.title }
        if names.count > 3 { names = Array(names.prefix(2)) + ["\(names.count - 2) more"] }
        let list = names.count > 1 ? names.dropLast().joined(separator: ", ") + " and " + names.last! : names.first ?? ""
        return projects.count == 1 ? "\(projects.first!): \(list)" : list
    }
}

/// A list that covers the popup until it is answered. Its button is the one confirmation.
struct ListPanel<Rows: View, Buttons: View>: View {
    let title: String
    let subtitle: String
    /// Drawings are made without a scroll view, which the renderer cannot show.
    var scrolls = true
    let onClose: () -> Void
    @ViewBuilder let rows: Rows
    @ViewBuilder let buttons: Buttons

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text(title).font(.dsTitle)
            Text(subtitle).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if scrolls {
                ScrollView { rows }.scrollIndicators(.automatic)
            } else {
                rows.frame(maxHeight: .infinity, alignment: .top)
            }
            buttons
        }
        .padding(DS.Space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(DS.Palette.canvas.opacity(0.98))
        .accessibilityAddTraits(.isModal)
        .onExitCommand(perform: onClose)
    }
}

struct ServerRows: View {
    @ObservedObject var ledger: LedgerMonitor

    var body: some View {
        let idle = ledger.idle
        VStack(alignment: .leading, spacing: 0) {
            if idle.isEmpty {
                Label("No idle servers.", systemImage: "checkmark.circle").font(.dsBody).foregroundStyle(.secondary).padding(.vertical, DS.Space.sm)
            }
            ForEach(idle) { server in
                TickRow(title: server.title, detail: server.detail(now: Date()), size: fmt(server.bytes), ticked: ledger.isPicked(server)) { ledger.toggle(server) }
                    .help(server.process.folder ?? "")
                if server.id != idle.last?.id { Divider() }
            }
        }
    }
}

struct ServerButtons: View {
    @ObservedObject var ledger: LedgerMonitor
    var onCancel: (() -> Void)?
    var onStop: () -> Void = {}

    var body: some View {
        let chosen = ledger.chosen
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            Text(chosen.isEmpty ? "Tick the ones you don’t need. FastMac ticks one itself when it has seen nobody use it for an hour." : "Each one is asked to quit. No files change.")
                .font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: DS.Space.xs) {
                if let onCancel {
                    Button("Cancel", action: onCancel).buttonStyle(DSButtonStyle(kind: .secondary, fullWidth: true)).keyboardShortcut(.cancelAction)
                }
                Button(chosen.isEmpty ? "Stop" : "Stop \(chosen.count) server\(chosen.count == 1 ? "" : "s")") { ledger.stopChosen(); onStop() }
                    .buttonStyle(DSButtonStyle(kind: .primary, fullWidth: onCancel != nil))
                    .disabled(chosen.isEmpty || ledger.stopping)
            }
        }
    }
}

struct ServersPanel: View {
    @ObservedObject var ledger: LedgerMonitor
    var scrolls = true
    let onClose: () -> Void

    var body: some View {
        ListPanel(title: "Stop idle servers", subtitle: "Nothing is connected to these. You can start one again when you need it.", scrolls: scrolls, onClose: onClose) {
            ServerRows(ledger: ledger)
        } buttons: {
            ServerButtons(ledger: ledger, onCancel: onClose, onStop: onClose)
        }
    }
}

/// A project in the popup's list: everything that runs in it, counted together.
struct ProjectRow: View {
    let owner: Ledger.Owner
    let onOpen: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: DS.Space.sm - 2) {
                Image(systemName: "folder.fill").resizable().scaledToFit().frame(width: 24, height: 24)
                    .foregroundStyle(DS.Palette.accent.opacity(0.85)).frame(width: 26, height: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(owner.name).font(.dsBodyEmphasis).lineLimit(1)
                    Text(owner.detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(fmt(owner.bytes)).font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, DS.Space.sm - 3).padding(.vertical, 7)
            .background(hovering ? DS.Palette.fill : .clear, in: RoundedRectangle(cornerRadius: DS.Radius.sm + 1, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Everything that runs in \(owner.name). Click for details.")
    }
}
