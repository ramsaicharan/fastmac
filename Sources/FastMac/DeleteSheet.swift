import SwiftUI

/// The one question before anything a person picked is removed: what goes, how much, and
/// whether it can come back.
struct DeleteSheet: View {
    enum Answer { case cancel, trash, delete }
    let request: RemovalRequest
    /// Drawings are made without a scroll view, which the renderer cannot show.
    var scrolls = true
    let onAnswer: (Answer) -> Void

    private var count: Int { request.targets.count }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.dsTitle).lineLimit(2).truncationMode(.middle)
                Spacer(minLength: DS.Space.md)
                if count > 0 { Text(fmt(request.bytes)).font(.dsMetricCompact).monospacedDigit() }
            }
            if count > 0 {
                if scrolls {
                    ScrollView { list }.frame(height: min(224, CGFloat(count) * 37))
                } else {
                    list
                }
            }
            if !request.refused.isEmpty { refused }
            if count > 0 { consequences }
            buttons
        }
        .padding(DS.Space.lg)
        .frame(width: 480)
        .background(DS.Palette.canvas)
        .onExitCommand { onAnswer(.cancel) }
    }

    private var title: String {
        guard count > 0 else { return "Nothing here can be deleted" }
        let what = count == 1 ? "“\((request.targets[0].path as NSString).lastPathComponent)”" : "these \(count) items"
        return request.trashOnly == nil ? "Delete \(what)?" : "Move \(count == 1 ? "this" : what) to the Trash?"
    }

    private var list: some View {
        VStack(spacing: 0) {
            ForEach(Array(request.targets.enumerated()), id: \.offset) { index, target in
                HStack(spacing: DS.Space.xs) {
                    Image(systemName: target.isFolder ? "folder.fill" : "doc.fill")
                        .foregroundStyle(DS.Palette.accent.opacity(0.8)).frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text((target.path as NSString).lastPathComponent).font(.dsBodyEmphasis).lineLimit(1).truncationMode(.middle)
                        Text(note(on: target)).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer(minLength: DS.Space.xs)
                    Text(fmt(target.bytes)).font(.dsBody).monospacedDigit()
                }
                .frame(height: 36).help(target.path + (target.copyOf.map { "\nThe copy that stays: \($0)" } ?? ""))
                if index < count - 1 { Divider() }
            }
        }
        .padding(.horizontal, DS.Space.sm)
        .background(DS.Palette.surface, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }

    /// Where it is, and for an extra copy which one stays. Or why it can't be deleted right away.
    private func note(on target: Remover.Target) -> String {
        if count > 1, let why = request.reasons[target.path] { return "Only to the Trash: \(why)" }
        let folder = Self.folder(of: target.path)
        guard let kept = target.copyOf else { return folder }
        let other = Self.folder(of: kept)
        return other == folder ? "In \(folder). “\((kept as NSString).lastPathComponent)” stays." : "In \(folder). The one in \(other) stays."
    }

    private var refused: some View {
        VStack(alignment: .leading, spacing: 3) {
            if count > 0 { Text("Staying where they are:").font(.dsCaptionEmphasis) }
            ForEach(Array(request.refused.prefix(4).enumerated()), id: \.offset) { _, one in
                Text("“\(one.name)”: \(one.why).").font(.dsCaption).foregroundStyle(.secondary)
            }
            if request.refused.count > 4 { Text("and \(request.refused.count - 4) more").font(.dsCaption).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var consequences: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let why = request.trashOnly {
                Text(why)
            } else {
                Text("**Delete** removes it right away. It can’t be undone.")
            }
            Text("**Move to Trash** lets you put things back. Space is freed when you empty the Trash.")
        }
        .font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }

    private var buttons: some View {
        HStack(spacing: DS.Space.xs) {
            Spacer()
            Button(count == 0 ? "Close" : "Cancel") { onAnswer(.cancel) }
                .buttonStyle(DSButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
            if count > 0 {
                Button("Move to Trash") { onAnswer(.trash) }
                    .buttonStyle(DSButtonStyle(kind: request.trashOnly == nil ? .secondary : .primary))
                if request.trashOnly == nil {
                    // Not the Return key: something that can't be undone takes a deliberate click.
                    Button("Delete") { onAnswer(.delete) }
                        .buttonStyle(DSButtonStyle(kind: .primary, tint: DS.Palette.destructive))
                }
            }
        }
    }

    static func folder(of path: String) -> String {
        (path as NSString).deletingLastPathComponent.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// The line at the bottom of the window for work under way, or something worth knowing.
struct NoticeBar: View {
    let text: String
    var isBusy = false
    var onDismiss: () -> Void = {}

    var body: some View {
        HStack(spacing: DS.Space.sm) {
            if isBusy { ProgressView().controlSize(.small) }
            Text(text).font(.dsBody).lineLimit(1).help(text)
            Spacer()
            if !isBusy {
                Button(action: onDismiss) { Image(systemName: "xmark") }.buttonStyle(DSIconButtonStyle()).help("Dismiss").accessibilityLabel("Dismiss")
            }
        }
        .modifier(BarShape())
    }
}

/// The line at the bottom of the window while things are removed, and what came of it.
struct RemovalBar: View {
    let removing: Removing?
    let outcome: String?
    let onDismiss: () -> Void

    var body: some View {
        if let removing {
            HStack(spacing: DS.Space.sm) {
                Text(removing.title).font(.dsBodyEmphasis).monospacedDigit()
                if removing.forGood, !removing.isTaking {
                    MeterBar(fraction: removing.goal > 0 ? Double(removing.done) / Double(removing.goal) : 1, tint: DS.Palette.accent, height: 4).frame(maxWidth: 220)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                if !removing.isTaking { Text("You can keep working.").font(.dsCaption).foregroundStyle(.secondary) }
            }
            .modifier(BarShape())
        } else if let outcome {
            HStack(spacing: DS.Space.sm) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(DS.Palette.good)
                Text(outcome).font(.dsBodyEmphasis).lineLimit(2)
                Spacer()
                Button(action: onDismiss) { Image(systemName: "xmark") }
                    .buttonStyle(DSIconButtonStyle()).help("Dismiss").accessibilityLabel("Dismiss")
            }
            .modifier(BarShape())
        }
    }
}

private struct BarShape: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, DS.Space.md).padding(.vertical, DS.Space.xs)
            .background(DS.Palette.surface).overlay(alignment: .top) { Divider() }
    }
}
