import SwiftUI
import AppKit

/// The menu bar popup: how the Mac is doing, what can be cleaned, and the open apps.
/// Whatever a confirmation is about is captured when it opens, so live readings cannot
/// change its target.
@MainActor
struct QuickActionsPopover: View {
    @ObservedObject var health: HealthMonitor
    @ObservedObject var activity: ActivityMonitor
    @ObservedObject var model: QuickActionsModel
    @ObservedObject var storage: StorageWatch
    @ObservedObject var cleaning: CleanCenter
    @ObservedObject var ledger: LedgerMonitor
    let onNavigate: (ViewKind) -> Void
    let onSettings: () -> Void
    let onRefresh: () -> Void
    @State private var sort: AppSort = .memory
    @State private var panel: Panel?
    @Namespace private var sortSelection

    init(health: HealthMonitor, activity: ActivityMonitor, model: QuickActionsModel, storage: StorageWatch, ledger: LedgerMonitor,
         onNavigate: @escaping (ViewKind) -> Void, onSettings: @escaping () -> Void, onRefresh: @escaping () -> Void) {
        self.health = health; self.activity = activity; self.model = model; self.storage = storage
        cleaning = storage.cleaning; self.ledger = ledger
        self.onNavigate = onNavigate; self.onSettings = onSettings; self.onRefresh = onRefresh
    }

    fileprivate enum AppSort: String, CaseIterable { case memory = "Memory", cpu = "CPU" }
    private struct PendingQuit { let app: QuickActionApp; let force: Bool }
    /// What covers the popup while it waits for an answer.
    private enum Panel { case clean, servers, quit(PendingQuit) }
    /// A project holding less than this is not worth a row above the apps.
    private static let projectWorthShowing: Int64 = 512 << 20
    private var accent: Color { DS.Palette.accent }
    private var sample: HealthSample? { health.sample }
    private var paused: Bool { !health.isMonitoring }
    private var hasOldReading: Bool {
        guard let date = activity.latest?.sampledAt ?? sample?.sampledAt else { return false }
        return Date().timeIntervalSince(date) > QuickActionsPolicy.metricsMaximumAge
    }
    private var statusColor: Color { paused || hasOldReading ? .secondary : sample?.status.color ?? .secondary }
    private var orderedApps: [QuickActionApp] {
        // What an app really holds, helpers included, where the ledger has it.
        model.apps.map { app in
            guard let bytes = ledger.ledger?.bytes(ofApp: app.appKey) else { return app }
            var app = app
            app.residentBytes = bytes; app.memoryIncludesHelpers = true
            return app
        }.sorted { a, b in
            if (a.response == .didNotRespond) != (b.response == .didNotRespond) {
                return a.response == .didNotRespond
            }
            let lhs = sort == .memory ? a.residentBytes.map(Double.init) : a.cpuPercent
            let rhs = sort == .memory ? b.residentBytes.map(Double.init) : b.cpuPercent
            if lhs != rhs { return (lhs ?? -1) > (rhs ?? -1) }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    var body: some View { content(scrollApps: true) }
    var snapshotContent: some View { content(scrollApps: false) }

    /// The live panel supplies the vibrancy background; previews draw on a plain canvas.
    private func content(scrollApps: Bool) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            header
            metrics
            if let notice { noticeBanner(notice) }
            CleanCard(center: cleaning) { panel = .clean; cleaning.open(.popup) }
            ServersCard(ledger: ledger) { panel = .servers }
            ForEach(storage.popupFindings) { finding in FindingCard(finding: finding) { act(on: finding) } }
            appHeading
            if scrollApps {
                ScrollView { list(rows) }
                    .scrollIndicators(.never)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // Drawings cannot scroll, so they show as many rows as fit under the cards.
                list(Array(rows.prefix(5 - min(3, storage.popupFindings.count + (ledger.idle.isEmpty ? 0 : 1)))))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            responseNote
            footer
        }
        .padding(DS.Space.md)
        .frame(maxWidth: .infinity)
        .frame(maxHeight: .infinity, alignment: .top)
        .foregroundStyle(.primary)
        .disabled(panel != nil)
        .accessibilityHidden(panel != nil)
        .overlay {
            switch panel {
            case .clean: CleanPanel(center: cleaning, onClose: { panel = nil; cleaning.close(.popup) }).transition(.opacity)
            case .servers: ServersPanel(ledger: ledger, onClose: { panel = nil }).transition(.opacity)
            case .quit(let action): confirmation(action).transition(.opacity)
            case nil: EmptyView()
            }
        }
        .animation(DS.Motion.quick, value: panel == nil)
    }

    private func act(on finding: StorageFinding) {
        switch finding.action {
        case .clean: panel = .clean; cleaning.open(.popup)
        case .open(let view): onNavigate(view)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: DS.Space.xs) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .bold)).foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(LinearGradient(colors: [accent, accent.opacity(0.72)], startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text("FastMac").font(.dsHeadline)
            Spacer()
            StatusPill(text: paused ? "Paused" : hasOldReading ? "Older reading" : sample == nil ? "Reading…" : "Live",
                       color: statusColor, pulsing: !paused && !hasOldReading && sample != nil)
            Button(action: onRefresh) { Image(systemName: "arrow.clockwise") }
                .buttonStyle(DSIconButtonStyle())
                .help("Refresh readings and open apps")
                .accessibilityLabel("Refresh readings and open apps")
                .disabled(model.busyAppID != nil)
        }
    }

    // MARK: Metrics

    private var metrics: some View {
        HStack(spacing: DS.Space.xs) {
            metric("Memory", value: memoryValue, detail: pressureText, symbol: "memorychip",
                   color: paused ? .secondary : sample?.memoryStatus.color ?? .secondary,
                   fraction: memoryFraction, route: .projects)
            metric("CPU", value: activity.latest?.cpuPercent.map { String(format: "%.0f%%", $0) } ?? "—",
                   detail: "All apps", symbol: "cpu", color: accent,
                   fraction: activity.latest?.cpuPercent.map { $0 / 100 }, route: .performance)
            metric("Storage", value: diskFree.map(fmt) ?? "—", detail: "Free", symbol: "internaldrive",
                   color: storageColor, fraction: diskUsedFraction, route: .health)
        }
    }

    private func metric(_ label: String, value: String, detail: String, symbol: String,
                        color: Color, fraction: Double?, route: ViewKind) -> some View {
        Button { onNavigate(route) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Image(systemName: symbol).foregroundStyle(color)
                    Text(label)
                }
                .font(.dsEyebrow).foregroundStyle(.secondary)
                Text(value).font(.dsMetricCompact)
                    .lineLimit(1).minimumScaleFactor(0.7).dsNumeric(value)
                MeterBar(fraction: fraction, tint: color, height: 4)
                Text(detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(DS.Space.sm - 1)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(DSTileButtonStyle())
        .accessibilityLabel("\(label): \(value), \(detail). Open details")
    }

    private var memoryValue: String {
        if let used = activity.latest?.memoryUsed { return fmt(used) }
        if let sample, sample.memoryAvailable { return fmt(sample.memory.used) }
        return "—"
    }
    private var memoryFraction: Double? {
        guard let used = activity.latest?.memoryUsed, let total = activity.latest?.memoryTotal, total > 0 else { return nil }
        return Double(used) / Double(total)
    }
    private var storageColor: Color {
        guard let status = sample?.storageStatus, status == .attention || status == .critical else { return accent }
        return status.color
    }
    private var diskFree: Int64? {
        if let free = activity.latest?.diskFree { return free }
        guard let sample, sample.diskAvailable else { return nil }
        return sample.diskFree
    }
    private var diskUsedFraction: Double? {
        if let free = activity.latest?.diskFree, let total = activity.latest?.diskTotal, total > 0 {
            return 1 - Double(free) / Double(total)
        }
        return sample?.diskFreeFraction.map { 1 - $0 }
    }
    private var pressureText: String {
        guard let sample else { return "Pressure unknown" }
        return "\(sample.memoryPressure.title) pressure"
    }

    // MARK: Notice

    /// Shown only when something deserves attention, so the calm state stays quiet.
    private var notice: (symbol: String, text: String, color: Color)? {
        if paused { return ("pause.circle.fill", "Monitoring is paused.", .secondary) }
        if hasOldReading { return ("clock.fill", "These readings are a few minutes old.", .secondary) }
        if let sample, sample.memoryPressure == .warning || sample.memoryPressure == .critical {
            return ("exclamationmark.circle.fill", "Memory is under pressure. Quit an app you aren’t using.", sample.memoryStatus.color)
        }
        return nil
    }

    private func noticeBanner(_ notice: (symbol: String, text: String, color: Color)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.xs) {
            Image(systemName: notice.symbol).foregroundStyle(notice.color)
            Text(notice.text).foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if paused {
                Button("Resume") { Settings.shared.healthMonitoringEnabled = true }
                    .buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
            }
        }
        .font(.dsCaption)
        .padding(.horizontal, DS.Space.sm - 2).padding(.vertical, DS.Space.xs)
        .background(notice.color.opacity(0.12), in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }

    // MARK: Apps

    private var appHeading: some View {
        HStack(spacing: 6) {
            Text("Running now").font(.system(size: 13, weight: .semibold))
            InfoButton("Memory is everything a program holds, including what macOS compressed or moved to disk. CPU counts 100% per fully used core, so busy apps can exceed 100%.")
            Button { model.checkResponsiveness() } label: { Image(systemName: model.isChecking ? "ellipsis" : "stethoscope") }
                .buttonStyle(DSIconButtonStyle(size: 22))
                .disabled(model.isChecking || model.busyAppID != nil)
                .help("Ask each open app for a reply, to find one that is stuck")
                .accessibilityLabel(model.isChecking ? "Checking responses" : "Check which apps respond")
            Spacer()
            sortPicker
        }
    }

    private var sortPicker: some View {
        HStack(spacing: 0) {
            ForEach(AppSort.allCases, id: \.self) { item in
                Button { withAnimation(DS.Motion.quick) { sort = item } } label: {
                    Text(item.rawValue).font(.dsCaptionEmphasis)
                        .foregroundStyle(sort == item ? .primary : .secondary)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background {
                            if sort == item {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(DS.Palette.surface)
                                    .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                                    .matchedGeometryEffect(id: "sort", in: sortSelection)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sort by \(item.rawValue)")
                .accessibilityAddTraits(sort == item ? .isSelected : [])
            }
        }
        .padding(2)
        .background(DS.Palette.fill, in: RoundedRectangle(cornerRadius: DS.Radius.sm, style: .continuous))
    }

    private enum Row: Identifiable {
        case app(QuickActionApp), project(Ledger.Owner)
        var id: String {
            switch self { case .app(let app): app.id; case .project(let owner): "\(owner.kind)" }
        }
    }

    /// Projects and apps in one ranking. What runs in a project is rarely an app, and is often
    /// the largest thing on the Mac.
    private var rows: [Row] {
        guard sort == .memory else { return orderedApps.map(Row.app) }
        var projects = (ledger.ledger?.owners ?? []).filter { $0.isProject && $0.bytes >= Self.projectWorthShowing }[...]
        var out: [Row] = []
        for app in orderedApps {
            while let next = projects.first, app.response != .didNotRespond, next.bytes > app.residentBytes ?? -1 {
                out.append(.project(next)); projects.removeFirst()
            }
            out.append(.app(app))
        }
        return out + projects.map(Row.project)
    }

    private func list(_ rows: [Row]) -> some View {
        VStack(spacing: 2) {
            if rows.isEmpty {
                VStack(spacing: DS.Space.xs) {
                    Image(systemName: "app.dashed").font(.system(size: 26, weight: .light)).foregroundStyle(.tertiary)
                    Text("No other open apps").font(.dsBodyEmphasis)
                }
                .frame(maxWidth: .infinity).padding(.vertical, DS.Space.xl)
            } else {
                ForEach(rows) { row in
                    switch row {
                    case .project(let owner): ProjectRow(owner: owner) { onNavigate(.projects) }
                    case .app(let app):
                        QuickAppRow(app: app, sortByMemory: sort == .memory,
                                    busy: model.busyAppID == app.id, disabled: model.busyAppID != nil,
                                    help: appHelp(app),
                                    onQuit: { panel = .quit(PendingQuit(app: app, force: false)) },
                                    onForceQuit: { panel = .quit(PendingQuit(app: app, force: true)) })
                    }
                }
            }
        }
        .animation(DS.Motion.standard, value: rows.map(\.id))
    }

    private func appHelp(_ app: QuickActionApp) -> String {
        let at = app.metricsAt.map { $0.formatted(date: .omitted, time: .standard) } ?? "unavailable"
        return "\(app.memoryIncludesHelpers ? "App and helpers" : "Main app only"). CPU 100% = one core. Reading: \(at)."
            + (app.responseCheckedAt.map { " Response checked \($0.formatted(date: .omitted, time: .standard))." } ?? "")
    }

    /// What the last response check or quit had to say.
    @ViewBuilder private var responseNote: some View {
        if model.actionMessage != nil || model.statusMessage != nil {
            VStack(alignment: .leading, spacing: 6) {
                if !model.accessibilityTrusted && model.statusMessage != nil {
                    Button("Open Accessibility Settings…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.plain).font(.dsCaptionEmphasis).foregroundStyle(accent)
                }
                if let message = model.actionMessage ?? model.statusMessage {
                    Text(message).font(.dsCaption).foregroundStyle(.secondary).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: DS.Space.xs) {
            Button { onNavigate(.health) } label: { Label("Open Dashboard", systemImage: "square.grid.2x2") }
                .buttonStyle(DSButtonStyle(kind: .secondary, fullWidth: true))
            Button(action: onSettings) { Image(systemName: "gearshape") }
                .buttonStyle(DSIconButtonStyle(size: 32))
                .help("Settings").accessibilityLabel("Settings")
        }
    }

    // MARK: Confirmation

    private func confirmation(_ action: PendingQuit) -> some View {
        ZStack {
            DS.Palette.canvas.opacity(0.97)
            VStack(alignment: .leading, spacing: DS.Space.md) {
                IconPlate(symbol: action.force ? "exclamationmark.triangle.fill" : "rectangle.portrait.and.arrow.right",
                          tint: action.force ? DS.Palette.warning : accent, size: 44)
                Text("\(action.force ? "Force quit" : "Quit") \(action.app.name)?")
                    .font(.dsTitle).fixedSize(horizontal: false, vertical: true)
                Text(PerfActions.confirmation(identity: action.app.identity, force: action.force))
                    .font(.dsBody).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if action.force {
                    Text("Try a normal Quit first if the app still responds.").font(.dsCaption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel") { panel = nil }.keyboardShortcut(.defaultAction)
                    Spacer()
                    Button(action.force ? "Force Quit" : "Quit", role: action.force ? .destructive : nil) {
                        panel = nil
                        Task { @MainActor in
                            _ = await model.terminate(action.app, force: action.force)
                            model.refresh(snapshot: activity.latest)
                        }
                    }
                }
                .controlSize(.large).padding(.top, DS.Space.xs)
            }
            .padding(DS.Space.xl - 4)
        }
        .accessibilityAddTraits(.isModal).onExitCommand { panel = nil }
    }
}

/// One open app. The sorted reading leads; Quit and Force Quit appear on hover,
/// stay visible for an app that missed a response check, and are always
/// available to assistive technologies as named actions.
private struct QuickAppRow: View {
    let app: QuickActionApp
    let sortByMemory: Bool
    let busy: Bool
    let disabled: Bool
    let help: String
    let onQuit: () -> Void
    let onForceQuit: () -> Void
    @State private var hovering = false

    private var memoryText: String {
        app.residentBytes.map { fmt($0) + (app.memoryIncludesHelpers ? "" : " app only") } ?? "Memory —"
    }
    private var cpuText: String { app.cpuPercent.map { String(format: "%.0f%% CPU", $0) } ?? "CPU —" }
    private var showsActions: Bool { !busy && !disabled && (hovering || app.response == .didNotRespond) }

    var body: some View {
        HStack(spacing: DS.Space.sm - 2) {
            Group {
                if let icon = app.icon { Image(nsImage: icon).resizable() }
                else { Image(systemName: "app.fill").resizable().foregroundStyle(DS.Palette.accent.opacity(0.7)) }
            }
            .frame(width: 26, height: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).font(.dsBodyEmphasis).lineLimit(1)
                if app.response != .unchecked {
                    Text(app.response.label).font(.dsCaption)
                        .foregroundStyle(app.response == .didNotRespond ? DS.Palette.warning : .secondary)
                } else {
                    Text(sortByMemory ? cpuText : memoryText)
                        .font(.dsCaption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ZStack(alignment: .trailing) {
                Text(sortByMemory ? memoryText : cpuText)
                    .font(.system(size: 12, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(.secondary)
                    .opacity(showsActions || busy ? 0 : 1)
                if busy {
                    ProgressView().controlSize(.small)
                }
                HStack(spacing: 4) {
                    Button("Quit", action: onQuit)
                        .buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
                    Button(action: onForceQuit) { Image(systemName: "xmark.octagon") }
                        .buttonStyle(DSIconButtonStyle(size: 26))
                        .foregroundStyle(app.response == .didNotRespond ? DS.Palette.warning : .secondary)
                        .help("Force Quit \(app.name)… Unsaved work may be lost.")
                }
                .opacity(showsActions ? 1 : 0)
                .allowsHitTesting(showsActions)
            }
        }
        .padding(.horizontal, DS.Space.sm - 3).padding(.vertical, 7)
        .background(hovering ? DS.Palette.fill : .clear,
                    in: RoundedRectangle(cornerRadius: DS.Radius.sm + 1, style: .continuous))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(DS.Motion.quick, value: hovering)
        .help(help)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(app.name), \(memoryText), \(cpuText)"
            + (app.response == .unchecked ? "" : ", \(app.response.label)"))
        .accessibilityAction(named: "Quit \(app.name)") { if !disabled { onQuit() } }
        .accessibilityAction(named: "Force Quit \(app.name)") { if !disabled { onForceQuit() } }
    }
}

/// One thing that needs attention: what it is, the evidence, and where to deal with it.
struct FindingCard: View {
    let finding: StorageFinding
    let onAct: () -> Void

    private var symbol: String {
        switch finding.kind {
        case .filling: "chart.line.downtrend.xyaxis"
        case .clean: "sparkles"
        case .dormantApps: "app.dashed"
        case .staleScan: "clock.arrow.circlepath"
        case .leftovers: "shippingbox"
        }
    }

    var body: some View {
        PopupCard(symbol: symbol, tint: finding.urgency.color,
                  background: finding.urgency == .comfortable ? DS.Palette.fill : finding.urgency.color.opacity(0.09),
                  title: finding.title + (finding.sizeText.map { ", \($0)" } ?? ""), detail: finding.detail) {
            Button(finding.actionTitle, action: onAct).buttonStyle(DSButtonStyle(kind: .secondary, compact: true)).fixedSize()
        }
    }
}
