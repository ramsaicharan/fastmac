import SwiftUI

/// The standing Clean card in the menu bar popup: what one click would free, how far a clean
/// has got, or what the last one did.
struct CleanCard: View {
    @ObservedObject var center: CleanCenter
    let onReview: () -> Void

    var body: some View {
        let offered = center.summary?.offered ?? 0
        if center.phase == .cleaning {
            PopupCard(symbol: "sparkles", title: "Deleting… \(fmt(center.removed)) of \(fmt(center.goal))",
                      progress: center.goal > 0 ? Double(center.removed) / Double(center.goal) : 0) { EmptyView() }
        } else if let outcome = center.outcome {
            DoneCard(text: outcome) { center.outcome = nil }
        } else {
            PopupCard(symbol: "sparkles", title: title(offered), detail: detail(offered)) {
                Button(offered > 0 ? "Clean…" : "Look", action: onReview)
                    .buttonStyle(DSButtonStyle(kind: offered > 0 ? .primary : .secondary, compact: true))
                    .help(offered > 0 ? "See the list, then delete it with one click" : "Look for files that can go")
            }
        }
    }

    private func title(_ offered: Int64) -> String {
        guard center.summary != nil else { return "Free up space" }
        return offered > 0 ? "\(fmt(offered)) can be cleaned" : "Nothing to clean"
    }

    private func detail(_ offered: Int64) -> String {
        guard let summary = center.summary else { return "Find files that nothing needs any more." }
        return offered > 0 ? summary.names : "Checked \(summary.at.formatted(.relative(presentation: .named)))."
    }
}

/// One line of the list: a tick, what it is, why it can go, how much comes back.
/// Ticked means "this goes", on every page.
struct TickMark: View {
    let ticked: Bool
    var body: some View {
        Image(systemName: ticked ? "checkmark.circle.fill" : "circle").font(.system(size: 16)).foregroundStyle(ticked ? DS.Palette.accent : .secondary)
    }
}

struct TickRow: View {
    let title: String
    let detail: String
    let size: String
    var blocked: String?
    let ticked: Bool
    /// nil while the line is only a memory of the last look.
    var onToggle: (() -> Void)?

    private var active: Bool { onToggle != nil && blocked == nil }

    var body: some View {
        Button { onToggle?() } label: {
            HStack(alignment: .top, spacing: DS.Space.sm - 2) {
                TickMark(ticked: ticked && blocked == nil)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).font(.dsBodyEmphasis).lineLimit(2)
                        Spacer(minLength: DS.Space.xs)
                        Text(size).font(.dsBodyEmphasis).monospacedDigit()
                    }
                    .foregroundStyle(blocked == nil ? .primary : .secondary)
                    if let blocked {
                        Text(blocked).font(.dsCaptionEmphasis).foregroundStyle(DS.Palette.warning)
                    } else if !detail.isEmpty {
                        Text(detail).font(.dsCaption).foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, DS.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Not `.disabled`: that would dim the reason along with the row.
        .allowsHitTesting(active)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(size). \(blocked ?? detail)")
        .accessibilityValue(ticked && blocked == nil ? "selected" : "not selected")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if active { onToggle?() } }
    }
}

/// The rows, whichever way they are shown. While a fresh look runs, the lines of the last one
/// stand in, so the list is there at once.
struct CleanRows: View {
    @ObservedObject var center: CleanCenter

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if center.phase == .looking || center.phase == .resting {
                ForEach(center.summary?.lines ?? []) { line in
                    TickRow(title: line.title, detail: "", size: fmt(line.bytes), ticked: line.offered)
                    Divider()
                }
                .opacity(0.5)
                HStack(spacing: DS.Space.xs) {
                    ProgressView().controlSize(.small)
                    Text("Checking what can go…").font(.dsCaption).foregroundStyle(.secondary)
                }
                .padding(.vertical, DS.Space.sm)
            } else if center.items.isEmpty {
                Label("Nothing to clean right now.", systemImage: "checkmark.circle")
                    .font(.dsBody).foregroundStyle(.secondary).padding(.vertical, DS.Space.sm)
            } else {
                ForEach(center.items) { item in
                    TickRow(title: item.title, detail: item.detail, size: (item.estimated ? "about " : "") + fmt(item.bytes),
                             blocked: item.blocked, ticked: center.chosen.contains(item.id),
                             onToggle: center.phase == .ready ? { center.toggle(item.id) } : nil)
                        .help(item.place)
                    if item.id != center.items.last?.id { Divider() }
                }
            }
        }
    }
}

/// The Delete button. In the popup the list opened on purpose, so what Delete means stands
/// right above it. On the page the list is always there, so the page asks before it deletes.
struct CleanButtons: View {
    @ObservedObject var center: CleanCenter
    /// Only in the popup.
    var onCancel: (() -> Void)?
    let onDelete: () -> Void

    static let warning = "Deleted right away, not moved to the Trash. This can’t be undone."

    var body: some View {
        if center.phase == .ready, center.items.isEmpty {
            if let onCancel { Button("Close", action: onCancel).buttonStyle(DSButtonStyle(kind: .secondary, fullWidth: true)).keyboardShortcut(.cancelAction) }
        } else {
            offer
        }
    }

    private var offer: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            if onCancel != nil {
                Text(Self.warning).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: DS.Space.xs) {
                if let onCancel {
                    Button("Cancel", action: onCancel).buttonStyle(DSButtonStyle(kind: .secondary, fullWidth: true)).keyboardShortcut(.cancelAction)
                }
                Button(action: onDelete) {
                    Text((center.chosenItems.isEmpty ? "Delete" : "Delete \(fmt(center.chosenBytes))") + (onCancel == nil ? "…" : "")).monospacedDigit()
                }
                .buttonStyle(DSButtonStyle(kind: .primary, fullWidth: onCancel != nil, tint: DS.Palette.destructive))
                .disabled(center.phase != .ready || center.chosenItems.isEmpty)
            }
        }
    }
}

/// The list inside the popup. Its Delete button is the one confirmation.
struct CleanPanel: View {
    @ObservedObject var center: CleanCenter
    var scrolls = true
    let onClose: () -> Void

    var body: some View {
        ListPanel(title: "Clean up", subtitle: "Files nothing needs any more, and caches that fill again by themselves.", scrolls: scrolls, onClose: onClose) {
            CleanRows(center: center)
        } buttons: {
            CleanButtons(center: center, onCancel: onClose) { center.clean(); onClose() }
        }
    }
}
