import SwiftUI

/// What the processor is doing, and which app or process is behind it. AppStore says when the
/// window is visible, so nothing is read behind a closed one.
struct PerfView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var service: PerfService
    @State private var explaining: PerfProcSample?
    @State private var helpers: AppHelperSnapshot?
    @State private var search = ""
    @State private var pending: (proc: PerfProcSample, force: Bool)?

    init(service: PerfService? = nil) { _service = StateObject(wrappedValue: service ?? PerfService()) }

    private var busy: Double { min(100, service.system.systemUserPercent + service.system.systemSystemPercent) }

    var body: some View {
        ScrollView { snapshotContent }
        .sheet(item: $explaining) { ProcessExplanationView(process: $0) }
        .sheet(item: $helpers) { AppHelpersView(snapshot: $0) }
        .onReceive(store.$dashboardActive) { service.setVisible($0) }
        .onDisappear { service.setVisible(false) }
        .alert(pending.map { "\($0.force ? "Force quit" : "Quit") \($0.proc.appName)?" } ?? "",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Cancel", role: .cancel) { pending = nil }
            Button(pending?.force == true ? "Force Quit" : "Quit", role: .destructive) {
                if let one = pending { if one.force { service.forceQuit(one.proc) } else { service.quit(one.proc) } }
                pending = nil
            }
        } message: {
            if let one = pending { Text("\(one.proc.comm), process \(one.proc.pid).\n" + PerfActions.confirmation(identity: one.proc.identity, force: one.force)) }
        }
    }

    var snapshotContent: some View {
        PageContent {
            if let message = service.actionMessage { DoneCard(text: message) { service.actionMessage = nil } }
            processor
            if !service.advisories.isEmpty {
                Panel(title: "Worth knowing") {
                    ForEach(service.advisories, id: \.self) { Text($0).font(.dsBody).fixedSize(horizontal: false, vertical: true) }
                }
            }
            apps
            processes
        }
    }

    // MARK: Processor

    private var processor: some View {
        Panel(title: "Processor") {
            if service.system.thermalState != .nominal { StatusPill(text: "Running \(service.system.thermalLabel.lowercased())", color: DS.Palette.warning) }
        } content: {
            HStack(alignment: .top, spacing: DS.Space.lg) {
                number(service.system.cpuAvailable ? String(format: "%.0f%%", busy) : "…", "busy, over \(service.system.coreCount) cores")
                number(String(format: "%.1f", service.system.loadAvg1), service.system.loadAvg1 > Double(service.system.coreCount) ? "waiting in line, more than it has cores" : "tasks wanting a core")
                number(uptime, "since the last restart")
                if service.system.onBattery { number("\(service.system.batteryPercent ?? 0)%", service.system.isCharging ? "charging" : "on battery") }
                Spacer(minLength: 0)
            }
            PerfChart(history: service.cpuHistory).frame(height: 84)
                .background(DS.Palette.fill, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
                .accessibilityLabel("Processor use since this page opened")
        }
    }

    private func number(_ value: String, _ what: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.dsMetricCompact).monospacedDigit()
            Text(what).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: 170, alignment: .leading).accessibilityElement(children: .combine)
    }

    private var uptime: String {
        let total = Int(service.system.uptime), days = total / 86400, hours = (total % 86400) / 3600, minutes = (total % 3600) / 60
        return days > 0 ? "\(days)d \(hours)h" : hours > 0 ? "\(hours)h \(minutes)m" : "\(minutes)m"
    }

    // MARK: Apps

    private var apps: some View {
        Panel(title: "Apps", detail: "100% is one core kept fully busy, so an app can go past it.") {
            VStack(spacing: 0) {
                heading(["CPU": 64, "In memory": 84], order: ["CPU", "In memory"], first: "App")
                ForEach(service.groups.prefix(12)) { group in
                    Button {
                        helpers = AppHelperSnapshot(group: group, members: service.procs.filter { $0.appKey == group.id }, at: service.lastUpdated ?? Date())
                    } label: {
                        HStack {
                            Text(group.name).font(.dsBodyEmphasis).lineLimit(1)
                            if group.count > 1 { Text("\(group.count) processes").font(.dsCaption).foregroundStyle(.secondary) }
                            Spacer()
                            cell(group.cpuAvailable ? String(format: "%.0f%%", group.cpuPercent) : "–", 64)
                            cell(fmt(group.rss), 84)
                        }
                        .padding(.vertical, 5).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help("See what each of its processes does")
                    Divider()
                }
            }
        }
    }

    // MARK: Processes

    private var found: [PerfProcSample] {
        service.procs.filter { search.isEmpty || "\($0.comm) \($0.appName) \($0.pid)".localizedCaseInsensitiveContains(search) }
    }

    private var processes: some View {
        Panel(title: "Processes") {
            TextField("Name, app or number", text: $search).textFieldStyle(.roundedBorder).frame(width: 200)
        } content: {
            VStack(spacing: 0) {
                heading(["CPU": 64, "In memory": 84, "": 84], order: ["CPU", "In memory", ""], first: "Name")
                ForEach(found.prefix(60)) { one in
                    HStack {
                        Button { explaining = one } label: {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(one.comm.isEmpty ? one.appName : one.comm).font(.dsBodyEmphasis).lineLimit(1)
                                Text(detail(one)).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).help("What is this?")
                        Spacer()
                        cell(one.cpuAvailable ? String(format: "%.0f%%", one.cpuPercent) : "–", 64)
                        cell(fmt(one.rss), 84)
                        HStack(spacing: 4) {
                            Button("Quit") { pending = (one, false) }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
                            Menu {
                                Button("Force Quit…") { pending = (one, true) }.disabled(!canQuit(one))
                                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: one.path)]) }.disabled(one.path.isEmpty)
                            } label: { Image(systemName: "ellipsis") }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22).help("More")
                        }
                        .disabled(!canQuit(one) && one.path.isEmpty).frame(width: 84, alignment: .trailing)
                    }
                    .padding(.vertical, 4)
                    Divider()
                }
            }
            if found.count > 60 { Text("The busiest 60 of \(found.count). Type above to find another.").font(.dsCaption).foregroundStyle(.secondary) }
        }
    }

    private func canQuit(_ one: PerfProcSample) -> Bool { one.owned && one.identity != nil && one.pid > 1 && one.pid != getpid() }

    private func detail(_ one: PerfProcSample) -> String {
        var parts = [one.appName == one.comm ? "" : one.appName, String(one.pid)]
        if one.lifetimeCPUSeconds >= 3600 { parts.append("\(Int((one.lifetimeCPUSeconds / 3600).rounded())) h of CPU time so far") }
        if one.runState == .stopped || one.runState == .zombie { parts.append(one.runState.label.lowercased()) }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func heading(_ widths: [String: CGFloat], order: [String], first: String) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(first)
                Spacer()
                ForEach(order, id: \.self) { Text($0).frame(width: widths[$0], alignment: .trailing) }
            }
            .font(.dsCaptionEmphasis).foregroundStyle(.secondary)
            Divider()
        }
    }

    private func cell(_ text: String, _ width: CGFloat) -> some View {
        Text(text).font(.dsBody).monospacedDigit().frame(width: width, alignment: .trailing)
    }
}

/// How busy the whole Mac was since the page opened.
private struct PerfChart: View {
    let history: [Double]

    var body: some View {
        Canvas { context, size in
            guard history.count > 1 else { return }
            let step = size.width / Double(history.count - 1)
            var line = Path()
            for (i, value) in history.enumerated() {
                let point = CGPoint(x: Double(i) * step, y: size.height * (1 - min(1, max(0, value / 100))))
                if i == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height)); area.addLine(to: CGPoint(x: 0, y: size.height)); area.closeSubpath()
            context.fill(area, with: .color(DS.Palette.accent.opacity(0.18)))
            context.stroke(line, with: .color(DS.Palette.accent), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
        }
    }
}
