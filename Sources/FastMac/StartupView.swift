import SwiftUI

/// What starts by itself, and what removed apps left behind. Turning something off keeps its
/// file, so it can be turned on again.
struct StartupView: View {
    @StateObject private var service: StartupService
    private let automaticallyScans: Bool
    @StateObject private var changes = StartupChangesModel()
    @State private var showingChanges = false
    @State private var domainFilter: StartupDomain?
    @State private var pendingToggle: StartupItem?
    @State private var pendingEnable = false
    @State private var refusalMessage: String?
    @State private var refusalItem: StartupItem?
    @State private var pendingPrivileged: Privileged.Command?
    @State private var privilegedResult: PrivResult?
    @State private var runningPrivileged = false
    @State private var runningStartup = false
    @State private var pendingBulkRoot: [StartupItem]?

    init(service: StartupService? = nil, automaticallyScans: Bool = true) {
        _service = StateObject(wrappedValue: service ?? StartupService())
        self.automaticallyScans = automaticallyScans
    }

    private struct PrivResult: Identifiable { let id = UUID(); let title: String; let body: String }
    private var isActionRunning: Bool { runningPrivileged || runningStartup }

    /// Leftovers have their own card, so they are not listed twice.
    private var visible: [StartupItem] {
        service.items.filter { !$0.isLeftOn && (domainFilter == nil || $0.domain == domainFilter) }
    }

    var body: some View {
        ScrollView { snapshotContent }
        .sheet(isPresented: $showingChanges) { StartupChangesReview(model: changes) }
        .onChange(of: service.lastScanAt) { _, _ in if automaticallyScans { changes.compare(service.items) } }
        .onAppear { if automaticallyScans && service.items.isEmpty { service.scan() } }
        .alert("\(pendingEnable ? "Turn on" : "Turn off") \(pendingToggle?.owner ?? "this")?",
               isPresented: Binding(get: { pendingToggle != nil }, set: { if !$0 { pendingToggle = nil } })) {
            Button("Cancel", role: .cancel) { pendingToggle = nil }
            Button(pendingEnable ? "Turn On" : "Turn Off", role: pendingEnable ? nil : .destructive) {
                if let item = pendingToggle { apply(item, enable: pendingEnable) }
                pendingToggle = nil
            }
        } message: {
            if let item = pendingToggle {
                Text("\(item.label)\n" + (pendingEnable ? "It starts now, and every time you log in." : "It stops now and won’t start by itself. You can turn it on again here."))
            }
        }
        .alert("Turn off \(pendingBulkRoot?.count ?? 0) leftovers?", isPresented: Binding(
            get: { pendingBulkRoot != nil }, set: { if !$0 { pendingBulkRoot = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingBulkRoot = nil }
            Button("Continue…") {
                if let items = pendingBulkRoot { runBulkRoot(items) }
                pendingBulkRoot = nil
            }
        } message: {
            Text("Their programs are no longer installed. macOS asks for your password once, for all of them; FastMac never sees it. The files are renamed, not deleted, so each one can be put back.")
        }
        .alert(pendingPrivileged.map { "\($0.title)?" } ?? "", isPresented: Binding(
            get: { pendingPrivileged != nil }, set: { if !$0 { pendingPrivileged = nil } }
        )) {
            Button("Cancel", role: .cancel) { pendingPrivileged = nil }
            Button("Continue…") {
                if let c = pendingPrivileged { runPrivileged(c) }
                pendingPrivileged = nil
            }
        } message: {
            if let c = pendingPrivileged {
                Text("\(c.note.what)\n\(c.note.undo)\n\nmacOS asks for your password; FastMac never sees it.")
            }
        }
        .alert(item: $privilegedResult) { r in
            Alert(title: Text(r.title), message: Text(r.body), dismissButton: .default(Text("OK")))
        }
        .alert("Not changed", isPresented: Binding(get: { refusalMessage != nil }, set: { if !$0 { refusalMessage = nil; refusalItem = nil } })) {
            Button("Show in Finder") {
                if let item = refusalItem { service.revealInFinder(item) }
                refusalMessage = nil; refusalItem = nil
            }
            Button("OK", role: .cancel) { refusalMessage = nil; refusalItem = nil }
        } message: {
            Text(refusalMessage ?? "")
        }
        .alert("Startup", isPresented: Binding(get: { service.lastAction != nil && !isActionRunning }, set: { if !$0 { service.lastAction = nil } })) {
            Button("OK") { service.lastAction = nil }
        } message: {
            Text(service.lastAction ?? "")
        }
    }

    // MARK: Layout

    var snapshotContent: some View {
        PageContent {
            if !changes.changes.isEmpty { changed }
            if !service.leftOn.isEmpty { leftovers }
            startsItself
        }
    }

    private var changed: some View {
        Panel(title: "\(changes.changes.count) new or changed since you last looked") {
            Button("Review…") { showingChanges = true }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
        } content: { EmptyView() }
    }

    /// Dead entries removed one at a time, each behind its own password, is a chore. The whole
    /// set goes at once instead.
    private var leftovers: some View {
        let ours = service.leftOn.filter { $0.domain.editableWithoutRoot }
        let systemOnes = service.leftOn.filter { !$0.domain.editableWithoutRoot }
        return Panel(title: "Left behind by removed apps", detail: "Their programs are gone, but macOS still tries them at every start.") {
            if !ours.isEmpty {
                Button(ours.count == 1 ? "Turn it off" : "Turn off all \(ours.count)") { bulkUserDisable(ours) }.buttonStyle(DSButtonStyle(kind: .primary, compact: true))
            }
            if !systemOnes.isEmpty {
                Button("Turn off \(systemOnes.count) with password…") { pendingBulkRoot = systemOnes }.buttonStyle(DSButtonStyle(kind: ours.isEmpty ? .primary : .secondary, compact: true))
            }
        } content: {
            VStack(spacing: 0) {
                ForEach(service.leftOn) { item in
                    line(item, detail: item.isStub ? "An empty entry" : "Its program is missing")
                    Divider()
                }
            }
        }
        .disabled(isActionRunning)
    }

    private var startsItself: some View {
        Panel(title: "Starts by itself", detail: summary) {
            if service.isScanning || isActionRunning { ProgressView().controlSize(.small) }
            Picker("Place", selection: $domainFilter) {
                Text("All").tag(StartupDomain?.none)
                ForEach(StartupDomain.allCases) { Text($0.title).tag(StartupDomain?.some($0)) }
            }
            .labelsHidden().frame(width: 150)
            Button("Read again") { service.scan() }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).disabled(service.isScanning || isActionRunning)
        } content: {
            if visible.isEmpty {
                Text(service.isScanning ? "Reading…" : service.lastError ?? "Nothing here.").font(.dsBody).foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 0) {
                ForEach(visible) { item in
                    line(item, detail: status(item))
                    Divider()
                }
            }
            .disabled(isActionRunning)
        }
    }

    private var summary: String {
        guard !service.items.isEmpty else { return "" }
        return "\(service.items.count - service.leftOn.count) items, \(service.running.count) running now. Apple’s own are not listed."
    }

    private func line(_ item: StartupItem, detail: String) -> some View {
        let impact = Impact.rate(item)
        return HStack(spacing: DS.Space.sm) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.owner).font(.dsBodyEmphasis).lineLimit(1)
                    if impact.level == .high { Text("Heavy").font(.dsCaptionEmphasis).foregroundStyle(DS.Palette.warning).help(impact.reason) }
                }
                Text(item.label).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .help(item.plistPath)
            Spacer()
            Text(detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
            if item.domain.editableWithoutRoot {
                Button(item.effectiveDisabled ? "Turn on" : "Turn off") { pendingEnable = item.effectiveDisabled; pendingToggle = item }
                    .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
            } else if !item.effectiveDisabled, let command = Privileged.disableLaunchItem(path: item.plistPath, label: item.label) {
                Button("Turn off…") { pendingPrivileged = command }
                    .buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).help("Needs your Mac password")
            }
            Button { service.revealInFinder(item) } label: { Image(systemName: "folder") }
                .buttonStyle(DSIconButtonStyle()).help("Show in Finder").accessibilityLabel("Show \(item.label) in Finder")
        }
        .padding(.vertical, 5)
    }

    private func status(_ item: StartupItem) -> String {
        if item.unreadable { return "Not readable" }
        if item.effectiveDisabled { return item.isOrphan ? "Off, its program is gone" : "Off" }
        if item.isLoaded { return item.cpuSeconds.map { $0 >= 1 ? "Running, \(Impact.describeCPU($0)) of CPU time" : "Running" } ?? (item.pid == nil ? "Ready" : "Running") }
        return item.domain == .daemon ? "Runs as the system" : "Not running"
    }

    private func runPrivileged(_ cmd: Privileged.Command) {
        guard !isActionRunning else { return }
        runningPrivileged = true
        Task.detached(priority: .userInitiated) {
            let outcome = Privileged.run(cmd)
            await MainActor.run {
                runningPrivileged = false
                switch outcome {
                case .succeeded:
                    privilegedResult = PrivResult(
                        title: cmd.title,
                        body: "It won’t start any more. \(cmd.note.undo)")
                    service.scan()
                case .cancelled:
                    privilegedResult = PrivResult(title: "Cancelled",
                        body: "Nothing changed.")
                case .failed(let m):
                    privilegedResult = PrivResult(title: "Did not run",
                        body: m.isEmpty ? "The command failed with no output." : m)
                }
            }
        }
    }

    private func bulkUserDisable(_ items: [StartupItem]) {
        guard !isActionRunning else { return }
        runningStartup = true
        Task { @MainActor in
            let current = await Task.detached(priority: .userInitiated) {
                StartupService.revalidatedOrphans(items)
            }.value
            var succeeded = 0
            for item in current {
                if case .ok = await service.setEnabledAsync(item, enabled: false, publishResult: false) { succeeded += 1 }
            }
            let skipped = items.count - current.count
            let failed = current.count - succeeded
            service.lastAction = "Turned off \(succeeded)."
                + (skipped > 0 ? " \(skipped) had changed and stayed as they were." : "")
                + (failed > 0 ? " \(failed) could not be turned off." : "")
            runningStartup = false
            service.scan()
        }
    }

    /// Runs several vetted commands under a single authentication, in one AppleScript.
    private func runBulkRoot(_ items: [StartupItem]) {
        guard !isActionRunning else { return }
        runningPrivileged = true
        Task.detached(priority: .userInitiated) {
            let current = StartupService.revalidatedOrphans(items)
            let cmds = current.compactMap {
                Privileged.disableLaunchItem(path: $0.plistPath, label: $0.label)
            }
            guard !cmds.isEmpty else {
                await MainActor.run {
                    runningPrivileged = false
                    privilegedResult = PrivResult(title: "No entries changed",
                        body: "They changed in the meantime. This list is being read again.")
                    service.scan()
                }
                return
            }
            let skipped = items.count - cmds.count
            let outcome = Privileged.runAll(cmds, title: "Disable \(cmds.count) dead startup entries")
            await MainActor.run {
                runningPrivileged = false
                switch outcome {
                case .succeeded:
                    privilegedResult = PrivResult(
                        title: "Turned off \(cmds.count)",
                        body: "They won’t start any more. Each file was renamed to end in .fastmac-disabled; renaming it back turns it on again."
                            + (skipped > 0 ? " \(skipped) had changed and stayed as they were." : ""))
                    service.scan()
                case .cancelled:
                    privilegedResult = PrivResult(title: "Cancelled",
                        body: "Nothing changed.")
                case .failed(let m):
                    privilegedResult = PrivResult(title: "Did not run",
                        body: m.isEmpty ? "The command failed with no output." : m)
                }
            }
        }
    }

    private func apply(_ item: StartupItem, enable: Bool) {
        guard !isActionRunning else { return }
        runningStartup = true
        Task { @MainActor in
            let outcome = await service.setEnabledAsync(item, enabled: enable, publishResult: false)
            runningStartup = false
            switch outcome {
            case .ok(let message), .failed(let message):
                service.lastAction = message
                service.scan()
            case .refused(let message):
                refusalItem = item
                refusalMessage = message
            }
        }
    }
}
