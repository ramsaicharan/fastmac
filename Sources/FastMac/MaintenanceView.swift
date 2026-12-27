import SwiftUI

/// Snapshots macOS keeps, and small repairs. Each says what it does before it runs.
struct MaintenanceView: View {
    var automaticallyLoads = true
    @State private var space: VolumeSpace?
    @State private var snapshots: [LocalSnapshot]?
    @State private var actions: [MaintAction] = []
    /// Worked out once per load: several verdicts start a program, which has no place in a
    /// view that is redrawn many times a second.
    @State private var verdicts: [String: MaintVerdict] = [:]
    @State private var spotlightOn: Bool?
    @State private var deleting: LocalSnapshot?
    @State private var confirming: Privileged.Command?
    @State private var running: String?
    @State private var result: (title: String, text: String)?

    var body: some View {
        ScrollView {
            PageContent {
                snapshotsPanel
                repairs
                administrator
            }
        }
        .task { if automaticallyLoads { load() } }
        .alert("Delete this snapshot?", isPresented: shown($deleting)) {
            Button("Cancel", role: .cancel) { deleting = nil }
            Button("Delete snapshot", role: .destructive) { if let one = deleting { delete(one) }; deleting = nil }
        } message: {
            Text("The backups on your backup disk are not touched. What only this snapshot still holds can’t be brought back.")
        }
        .alert("Run “\(confirming?.title ?? "")”?", isPresented: shown($confirming)) {
            Button("Cancel", role: .cancel) { confirming = nil }
            Button("Continue…") { if let command = confirming { run(command) }; confirming = nil }
        } message: {
            if let command = confirming {
                Text("\(command.note.what)\n\nTo undo: \(command.note.undo)\n\nmacOS asks for your password in its own window. FastMac never sees it.\n\n\(command.shell)")
            }
        }
        .alert(result?.title ?? "", isPresented: shown($result)) { Button("OK") { result = nil } } message: { Text(result?.text ?? "") }
    }

    private func shown<Value>(_ value: Binding<Value?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    // MARK: Snapshots

    private var snapshotsPanel: some View {
        Panel(title: "Time Machine snapshots", detail: "Copies of recent files that macOS keeps on this disk between backups. It deletes them by itself when space runs low.") {
            if let space, space.purgeableBytes >= 1 << 30 { Text("\(fmt(space.purgeableBytes)) can be freed by macOS").font(.dsCaptionEmphasis).foregroundStyle(.secondary) }
        } content: {
            if let snapshots {
                if snapshots.isEmpty { Text("None right now.").font(.dsBody).foregroundStyle(.secondary) }
                ForEach(snapshots) { one in
                    HStack {
                        Text(one.displayDate).font(.dsBody).monospacedDigit()
                        if one.volume != "/" { Text(one.volume).font(.dsCaption).foregroundStyle(.secondary) }
                        Spacer()
                        Button("Delete…") { deleting = one }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).disabled(running != nil)
                    }
                }
            } else {
                Text("Reading…").font(.dsBody).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Repairs

    private var repairs: some View {
        Panel(title: "Small repairs", detail: "Each fixes one thing that sometimes goes wrong. None deletes your files.") {
            VStack(spacing: 0) {
                if actions.isEmpty { Text("Reading…").font(.dsBody).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
                ForEach(actions) { action in
                    line(action.title, action.explanation, note: verdicts[action.id]?.headline ?? "", id: action.id,
                         enabled: verdicts[action.id]?.worthDoing == true) { run(action) }
                    if action.id != actions.last?.id { Divider() }
                }
            }
        }
    }

    private var administrator: some View {
        Panel(title: "With your Mac password", detail: "These change macOS itself, so macOS asks for your password first.") {
            VStack(spacing: 0) {
                ForEach(commands, id: \.id) { command in
                    line(command.title, command.explanation, note: "", id: command.id, enabled: true) { confirming = command }
                    if command.id != commands.last?.id { Divider() }
                }
            }
        }
    }

    /// Leaves out the Spotlight commands that would change nothing.
    private var commands: [Privileged.Command] {
        guard let spotlightOn else { return Privileged.all }
        let pointless = spotlightOn ? ["spotlight-on"] : ["spotlight-off", "spotlight-rebuild"]
        return Privileged.all.filter { !pointless.contains($0.id) }
    }

    private func line(_ title: String, _ detail: String, note: String, id: String, enabled: Bool, act: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: DS.Space.md) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.dsBodyEmphasis)
                Text(detail).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !note.isEmpty { Text(note).font(.dsCaption).foregroundStyle(.secondary).multilineTextAlignment(.trailing).frame(maxWidth: 190, alignment: .trailing) }
            Button(running == id ? "Running…" : "Run…", action: act)
                .buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).disabled(running != nil || !enabled)
        }
        .padding(.vertical, DS.Space.xs)
    }

    // MARK: Doing it

    private func load() {
        Task.detached(priority: .utility) {
            let space = PurgeableSpace.info(volume: "/"), list = TimeMachineSnapshots.listAll()
            await MainActor.run { self.space = space; snapshots = list }
        }
        loadActions()
    }

    private func loadActions() {
        Task.detached(priority: .utility) {
            let list = MaintenanceService.actions()
            let found = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0.verdict()) })
            let indexing = MaintenanceService.spotlightIsOn(MaintenanceService.spotlightStatus())
            await MainActor.run { actions = list; verdicts = found; spotlightOn = indexing }
        }
    }

    private func delete(_ one: LocalSnapshot) {
        running = one.id
        Task.detached(priority: .userInitiated) {
            let done = TimeMachineSnapshots.delete(one)
            await MainActor.run {
                running = nil
                if done.status == 0 { snapshots?.removeAll { $0.id == one.id } }
                else { result = ("The snapshot was not deleted", done.stderr.isEmpty ? "macOS gave no reason." : done.stderr) }
            }
        }
    }

    private func run(_ action: MaintAction) {
        running = action.id
        Task.detached(priority: .userInitiated) {
            let done = action.perform()
            await MainActor.run {
                running = nil
                result = done.status == 0 ? (action.title, "Done.") : ("“\(action.title)” did not finish", done.stderr.isEmpty ? "macOS gave no reason." : done.stderr)
                loadActions()                       // what was just done changes what is still worth doing
            }
        }
    }

    private func run(_ command: Privileged.Command) {
        running = command.id
        Task.detached(priority: .userInitiated) {
            let outcome = Privileged.run(command)
            await MainActor.run {
                running = nil
                loadActions()
                switch outcome {
                case .succeeded(let output): result = (command.title, output.isEmpty ? "Done." : output)
                case .cancelled: result = ("Nothing was run", "You closed the password window.")
                case .failed(let message): result = ("“\(command.title)” did not run", message.isEmpty ? "macOS gave no reason." : message)
                }
            }
        }
    }
}
