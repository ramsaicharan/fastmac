import SwiftUI

/// The page shape every screen shares.
struct PageContent<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.md) { content }
            .padding(.horizontal, DS.Space.lg).padding(.vertical, DS.Space.md + DS.Space.xxs)
            .frame(maxWidth: 1040, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .top)
    }
}

/// A white card with a heading, and at most one line that says what it is.
struct Panel<Trailing: View, Content: View>: View {
    let title: String
    var detail = ""
    @ViewBuilder let trailing: Trailing
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sm) {
            HStack(alignment: .center, spacing: DS.Space.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.dsHeadline)
                    if !detail.isEmpty { Text(detail).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                }
                Spacer(minLength: DS.Space.xs)
                trailing
            }
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(padding: DS.Space.md)
    }
}

extension Panel where Trailing == EmptyView {
    init(title: String, detail: String = "", @ViewBuilder content: () -> Content) {
        self.init(title: title, detail: detail, trailing: { EmptyView() }, content: content)
    }
}

/// How this Mac is, what one click can do about it, and what uses its memory.
struct OverviewView: View {
    @ObservedObject var health: HealthMonitor
    @ObservedObject var storage: StorageWatch
    @ObservedObject var ledger: LedgerMonitor
    var onNavigate: (ViewKind) -> Void = { _ in }

    var body: some View { ScrollView { snapshotContent } }

    /// Production and rendered previews share this content. ImageRenderer cannot
    /// draw the platform scroll container on macOS.
    var snapshotContent: some View {
        PageContent {
            status
            if let sample = health.sample { metrics(sample) }
            Panel(title: "Free something up") {
                CleanCard(center: storage.cleaning) { onNavigate(.cleanup) }
                ServersCard(ledger: ledger) { onNavigate(.projects) }
                ForEach(storage.findings.filter { $0.kind != .clean }.prefix(3)) { finding in
                    FindingCard(finding: finding) { act(on: finding) }
                }
            }
            if let owners = ledger.ledger?.owners, !owners.isEmpty {
                Panel(title: "What uses memory") {
                    Button("Show all") { onNavigate(.projects) }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true))
                } content: {
                    VStack(spacing: DS.Space.sm) {
                        ForEach(owners.prefix(4)) { OwnerLine(owner: $0, largest: owners[0].bytes) }
                    }
                }
            }
        }
        .animation(DS.Motion.standard, value: health.sample?.status)
    }

    private func act(on finding: StorageFinding) {
        switch finding.action {
        case .clean: onNavigate(.cleanup)
        case .open(let view): onNavigate(view)
        }
    }

    // MARK: Status

    private var urgent: HealthRecommendation? {
        HealthRecommendations.make(sample: health.sample).max { $0.urgency.priority < $1.urgency.priority }
    }

    private var status: some View {
        let level = urgent?.urgency ?? health.sample?.status ?? .unknown
        return HStack(alignment: .center, spacing: DS.Space.md) {
            ZStack {
                Circle().fill(level.color.opacity(0.14))
                Image(systemName: level.icon).font(.system(size: 20, weight: .semibold)).foregroundStyle(level.color)
                    .contentTransition(.symbolEffect(.replace))
            }
            .frame(width: 44, height: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.dsTitle)
                Text(detail).font(.dsBody).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DS.Space.xs)
            if let urgent {
                Button(urgent.buttonTitle) { onNavigate(urgent.destination) }.buttonStyle(DSButtonStyle(kind: .primary)).fixedSize()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .dsCard(padding: DS.Space.md)
    }

    private var title: String {
        if let urgent { return urgent.title }
        guard let sample = health.sample else { return health.isMonitoring ? "Reading your Mac…" : "Monitoring is paused" }
        return sample.status == .comfortable ? "Everything looks good" : sample.statusTitle
    }

    private var detail: String {
        if let urgent { return urgent.detail }
        return health.sample?.statusDetail ?? (health.isMonitoring ? "The first reading takes a moment." : "Turn it on again in Settings.")
    }

    // MARK: Numbers

    private func metrics(_ sample: HealthSample) -> some View {
        HStack(alignment: .top, spacing: DS.Space.sm) {
            Metric(title: "Memory", symbol: "memorychip", value: sample.memoryPressure.title,
                   detail: sample.memoryAvailable ? "\(fmt(sample.memory.used)) of \(fmt(sample.memory.total)) in use" : "No reading") {
                LevelMeter(level: memoryLevel(sample), steps: 3, tint: sample.memoryStatus.color)
            } action: { onNavigate(.projects) }
            Metric(title: "Swap", symbol: "arrow.left.arrow.right", value: sample.swapAvailable ? fmt(sample.memory.swapUsed) : "–",
                   detail: !sample.swapAvailable ? "No reading" : sample.swapLoad == .comfortable ? "On disk, a normal amount" : "Memory that spilled to disk") {
                MeterBar(fraction: sample.memory.total > 0 ? min(1, Double(sample.memory.swapUsed) / Double(sample.memory.total)) : 0,
                         tint: sample.swapLoad == .comfortable ? DS.Palette.accent : sample.swapLoad.color)
            } action: { onNavigate(.projects) }
            Metric(title: "Storage", symbol: "internaldrive", value: sample.diskAvailable ? fmt(sample.diskFree) : "–",
                   detail: sample.diskAvailable ? "free of \(fmt(sample.diskTotal))" : "No reading") {
                MeterBar(fraction: sample.diskFreeFraction.map { 1 - $0 },
                         tint: sample.storageStatus == .comfortable ? DS.Palette.accent : sample.storageStatus.color)
            } action: { onNavigate(.folders) }
            Metric(title: "Heat", symbol: "thermometer.medium", value: sample.thermalTitle, detail: "As macOS reports it") {
                LevelMeter(level: thermalLevel(sample), steps: 4, tint: sample.thermalStatus.color)
            } action: { onNavigate(.performance) }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func memoryLevel(_ sample: HealthSample) -> Int {
        switch sample.memoryPressure { case .normal: 1; case .warning: 2; case .critical: 3; case .unknown: 0 }
    }

    private func thermalLevel(_ sample: HealthSample) -> Int {
        switch sample.thermalState { case .nominal: 1; case .fair: 2; case .serious: 3; case .critical: 4; @unknown default: 0 }
    }
}

/// One live number.
private struct Metric<Visual: View>: View {
    let title: String
    let symbol: String
    let value: String
    let detail: String
    @ViewBuilder let visual: Visual
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: DS.Space.xs + 2) {
                HStack(spacing: 6) {
                    Image(systemName: symbol).frame(width: 18, height: 16)
                    Text(title)
                }
                .font(.dsBodyEmphasis).foregroundStyle(.secondary)
                Text(value).font(.dsMetricCompact).lineLimit(1).minimumScaleFactor(0.7).dsNumeric(value)
                visual
                Text(detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .buttonStyle(DSCardButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title): \(value). \(detail)")
    }
}

/// A project or app with its share of the largest one.
struct OwnerLine: View {
    let owner: Ledger.Owner
    let largest: Int64

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: DS.Space.xs) {
                Image(systemName: owner.symbol).foregroundStyle(owner.isProject ? DS.Palette.accent : .secondary).frame(width: 18)
                Text(owner.name).font(.dsBodyEmphasis).lineLimit(1)
                Text(owner.detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: DS.Space.xs)
                Text(fmt(owner.bytes)).font(.dsBodyEmphasis).monospacedDigit()
            }
            MeterBar(fraction: largest > 0 ? Double(owner.bytes) / Double(largest) : 0, tint: owner.isProject ? DS.Palette.accent : .secondary, height: 4)
        }
        .accessibilityElement(children: .combine)
    }
}

extension Ledger.Owner {
    var symbol: String {
        switch kind { case .project: "folder.fill"; case .app: "app.fill"; case .other: "gearshape.fill" }
    }
}
