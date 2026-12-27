import AppKit
import SwiftUI

/// What AI tools keep on this disk: models, app caches and saved chats. Nothing is read until
/// you ask, and the service belongs to the app, so coming back keeps the last result.
struct AIStorageView: View {
    @ObservedObject var store: AppStore
    @ObservedObject var service: AIStorageService
    @StateObject private var models = LocalModelsService()

    private var isBusy: Bool { service.isScanning || service.isPreparingRemoval }

    var body: some View { ScrollView { snapshotContent } }

    var snapshotContent: some View {
        PageContent {
            HStack {
                Picker("Show", selection: $store.aiShowsLoadedModels) {
                    Text("On disk").tag(false)
                    Text("Loaded now").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 220)
                Spacer()
                if !store.aiShowsLoadedModels {
                    if isBusy {
                        ProgressView().controlSize(.small)
                        Button("Stop") { service.cancel() }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    } else if service.report != nil {
                        Button("Look again") { service.scan() }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    }
                }
            }
            if store.aiShowsLoadedModels {
                LocalModelsView(service: models)
            } else {
                if let message = service.message { Text(message).font(.dsBody).foregroundStyle(.secondary) }
                if let report = service.report { results(report) } else { empty }
            }
        }
    }

    private var empty: some View {
        Panel(title: service.isScanning ? "Looking…" : "Models, caches and chats") {
            Text("Measures what Ollama, LM Studio, Hugging Face, Claude, ChatGPT, Codex and Cursor keep here. Your chats are never opened, only measured.")
                .font(.dsBody).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !service.isScanning { Button("Look") { service.scan() }.buttonStyle(DSButtonStyle(kind: .primary)) }
        }
    }

    // MARK: Results

    @ViewBuilder private func results(_ report: AIStorageReport) -> some View {
        let found = report.sources.filter { $0.status != .missing }
        let models = found.filter { $0.source.kind == .models || $0.source.layout == .mlx }
        let caches = found.filter { $0.source.layout == .desktopCache }.sorted { $0.allocated > $1.allocated }
        let chats = found.filter { $0.source.kind == .conversationHistory }.sorted { $0.allocated > $1.allocated }

        if models.isEmpty {
            Panel(title: "Models") { Text("No downloaded models found.").font(.dsBody).foregroundStyle(.secondary) }
        } else {
            Panel(title: "Models", detail: "A deleted model has to be downloaded again.") { total(models) } content: {
                ForEach(models) { source in
                    if source.items.isEmpty {
                        row(source.source.name, note(source), source.allocated, path: source.path) { EmptyView() }
                    } else {
                        ForEach(source.items) { item in
                            row(item.name, item.eligible ? source.source.name : item.explanation, item.allocated, path: item.path) {
                                delete(item, in: source)
                            }
                        }
                    }
                    issues(source)
                }
            }
        }
        if !caches.isEmpty {
            Panel(title: "App caches", detail: "Quit the app first. It builds these again, so its next start may be slower.") { total(caches) } content: {
                ForEach(caches) { source in
                    row(source.source.name, source.items.first.map { $0.eligible ? "" : $0.explanation } ?? "", source.allocated, path: source.path) {
                        if let item = source.items.first { delete(item, in: source) }
                    }
                    issues(source)
                }
            }
        }
        if !chats.isEmpty {
            Panel(title: "Chats", detail: "Yours to keep, so FastMac never deletes them. Delete old ones in the app; archiving keeps the files.") { total(chats) } content: {
                ForEach(chats) { source in
                    row(source.source.name, "\(fmtCount(source.files)) files", source.allocated, path: source.path) { openApp(for: source) }
                    issues(source)
                }
            }
        }
    }

    private func total(_ sources: [AIStorageFootprint]) -> some View {
        Text(fmt(sources.reduce(0) { $0 + $1.allocated })).font(.dsHeadline).monospacedDigit()
    }

    private func row<Action: View>(_ name: String, _ detail: String, _ size: Int64, path: String, @ViewBuilder action: () -> Action) -> some View {
        HStack(spacing: DS.Space.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.dsBodyEmphasis).lineLimit(1).truncationMode(.middle)
                if !detail.isEmpty { Text(detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(2) }
            }
            .help(path)
            Spacer()
            Text(fmt(size)).font(.dsBody).monospacedDigit()
            action()
            Button { reveal(path) } label: { Image(systemName: "folder") }
                .buttonStyle(DSIconButtonStyle()).help("Show in Finder").accessibilityLabel("Show \(name) in Finder")
        }
    }

    /// The item is measured again first, so what the delete sheet shows is what is there now.
    private func delete(_ item: AIStorageItem, in source: AIStorageFootprint) -> some View {
        Button("Delete…") {
            service.prepareForRemoval(item) { fresh in
                if let fresh { store.askToDelete([fresh.path]) }
            }
        }
        .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
        .disabled(source.status != .complete || !item.eligible || isBusy)
    }

    @ViewBuilder private func openApp(for source: AIStorageFootprint) -> some View {
        let isClaude = source.source.id == "claude-history"
        let ids = isClaude ? ["com.anthropic.claudefordesktop"] : ["com.openai.codex", "com.openai.chat"]
        if let url = ids.compactMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }).first {
            Button("Open \(isClaude ? "Claude" : "Codex")") { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
        }
    }

    private func note(_ source: AIStorageFootprint) -> String {
        if source.status == .complete, source.allocated == 0 { return "Nothing downloaded." }
        return source.source.layout == .ollama ? "Remove models in Ollama, so files they share stay intact." : ""
    }

    @ViewBuilder private func issues(_ source: AIStorageFootprint) -> some View {
        let text = switch source.status {
        case .unreadable: "\(source.source.name) could not be read. Give FastMac Full Disk Access in System Settings, then look again."
        case .partial: "\(source.source.name) was not fully read, so it may hold more than this."
        case .linked: "\(source.source.name) is a link to another place, so it was skipped."
        default: ""
        }
        if !text.isEmpty { Text(text).font(.dsCaption).foregroundStyle(DS.Palette.warning).fixedSize(horizontal: false, vertical: true).help(source.issues.joined(separator: "\n")) }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
}
