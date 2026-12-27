import AppKit
import Charts
import SwiftUI
import UniformTypeIdentifiers

/// What happened on this Mac while nobody was looking: the whole Mac over time, which apps
/// used the most, and any one moment in detail.
@MainActor
struct ActivityView: View {
    @ObservedObject var activity: ActivityMonitor
    @ObservedObject private var settings = Settings.shared
    @State private var hours = 24.0
    @State private var selected: ActivitySnapshot?
    @State private var metric = ActivitySystemMetric.swap
    @State private var sort = ActivityTrends.Sort.peakMemory
    @State private var appID: String?
    @State private var note = ""
    @State private var noting: ActivitySnapshot?
    @State private var confirmingClear = false
    @State private var includeAppNames = false
    @State private var outcome: String?

    private var focused: ActivitySnapshot? { selected ?? activity.latest }

    var body: some View {
        ScrollView { snapshotContent }
            .onAppear { activity.loadHistory(hours: hours) }
            .onChange(of: hours) { _, _ in selected = nil; activity.loadHistory(hours: hours) }
            .onChange(of: activity.latest?.sampledAt) { before, after in
                guard settings.recordActivityHistory, let after,
                      before == nil || Int(after.timeIntervalSince1970 / 60) != Int(before!.timeIntervalSince1970 / 60) else { return }
                activity.loadHistory(hours: hours)
            }
            .sheet(item: $noting) { moment in noteSheet(moment) }
            .alert("Clear the recorded activity?", isPresented: $confirmingClear) {
                Button("Cancel", role: .cancel) {}
                Button("Clear", role: .destructive) { selected = nil; activity.clearHistory() }
            } message: {
                Text("This deletes the readings and the moments you saved. It can’t be undone. Your files are not touched.")
            }
    }

    var snapshotContent: some View {
        PageContent {
            controls
            if let message = activity.error ?? outcome { Text(message).font(.dsBody).foregroundStyle(.secondary).textSelection(.enabled) }
            if activity.history.isEmpty {
                Panel(title: activity.loading ? "Reading…" : "Nothing recorded yet") {
                    Text("A reading is kept every minute while FastMac runs.").font(.dsBody).foregroundStyle(.secondary)
                }
            } else {
                wholeMac
                apps
            }
            if let sample = focused { moment(sample) }
            if !activity.bookmarks.isEmpty { saved }
        }
    }

    // MARK: Controls

    private var controls: some View {
        HStack(spacing: DS.Space.sm) {
            Picker("Time range", selection: $hours) {
                Text("1 hour").tag(1.0); Text("24 hours").tag(24.0); Text("7 days").tag(168.0); Text("30 days").tag(720.0)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 320)
            if activity.loading { ProgressView().controlSize(.small) }
            Spacer()
            if !activity.isMonitoring { StatusPill(text: "Paused in Settings", color: DS.Palette.fillStrong) }
            else if !settings.recordActivityHistory { StatusPill(text: "Not recording", color: DS.Palette.fillStrong) }
            Menu {
                Button("Export for a spreadsheet…") { export(json: false) }.disabled(activity.history.isEmpty)
                Button("Export as JSON…") { export(json: true) }.disabled(activity.history.isEmpty)
                Toggle("Include app names in exports", isOn: $includeAppNames)
                Divider()
                Button("Clear history…", role: .destructive) { confirmingClear = true }
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 28).help("Export or clear")
        }
    }

    // MARK: The whole Mac

    private var wholeMac: some View {
        Panel(title: "The whole Mac") {
            Picker("Measure", selection: $metric) { ForEach(ActivitySystemMetric.allCases) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 200)
        } content: {
            chart(metric.value, unit: metric.unit, maximum: metric.maximum, stepped: metric == .pressure || metric == .thermal)
            Text(metric.explanation).font(.dsCaption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: DS.Space.lg) {
                number("Most swap used", activity.history.compactMap(\.swapUsed).max().map(fmt))
                number("Least free space", activity.history.compactMap(\.diskFree).min().map(fmt))
                number("Short of memory", shortOfMemory)
                Spacer(minLength: 0)
            }
        }
    }

    /// The share of readings in which macOS itself reported memory pressure.
    private var shortOfMemory: String? {
        let known = activity.history.filter { ["normal", "warning", "critical"].contains($0.memoryPressure) }
        guard !known.isEmpty else { return nil }
        let share = Double(known.filter { $0.memoryPressure != "normal" }.count) / Double(known.count) * 100
        return share == 0 ? "Never" : share < 1 ? "Under 1% of the time" : String(format: "%.0f%% of the time", share)
    }

    // MARK: Apps

    private var apps: some View {
        // The footprint is what an app really holds, including what was moved out of memory.
        let trends = ActivityTrends.apps(in: activity.history, sortedBy: sort, memoryMetric: .footprint)
        return Panel(title: "Apps that used the most") {
            Picker("Sort by", selection: $sort) { ForEach(ActivityTrends.Sort.allCases) { Text($0.rawValue).tag($0) } }
                .labelsHidden().frame(width: 160)
        } content: {
            VStack(spacing: 0) {
                HStack {
                    Text("App").frame(maxWidth: .infinity, alignment: .leading)
                    Text("Usually").frame(width: 88, alignment: .trailing)
                    Text("At most").frame(width: 88, alignment: .trailing)
                    Text("Peak CPU").frame(width: 80, alignment: .trailing)
                }
                .font(.dsCaptionEmphasis).foregroundStyle(.secondary).padding(.bottom, 4)
                Divider()
                ForEach(trends.prefix(8)) { row in
                    Button { appID = appID == row.id ? nil : row.id } label: {
                        HStack {
                            Image(systemName: appID == row.id ? "chevron.down" : "chevron.right").font(.dsCaption).foregroundStyle(.secondary).frame(width: 12)
                            Text(row.name).font(.dsBodyEmphasis).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            Text(row.averageBytes.map(fmt) ?? "–").frame(width: 88, alignment: .trailing)
                            Text(row.peakBytes.map(fmt) ?? "–").frame(width: 88, alignment: .trailing)
                            Text(row.peakCPU.map { String(format: "%.0f%%", $0) } ?? "–").frame(width: 80, alignment: .trailing)
                        }
                        .font(.dsBody).monospacedDigit().padding(.vertical, 6).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if appID == row.id { history(of: row) }
                    Divider()
                }
            }
        }
    }

    private func history(of app: ActivityAppTrend) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xs) {
            chart({ sample in sample.apps.first { $0.id == app.id }.flatMap(\.footprint).map { Double($0) / 1_073_741_824 } }, unit: "GiB")
            HStack {
                Text("Memory it held, last seen \(app.lastSeen.formatted(date: .abbreviated, time: .shortened))").font(.dsCaption).foregroundStyle(.secondary)
                Spacer()
                Button("Go to its peak") { selected = app.peakMemorySample }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(app.peakMemorySample == nil)
            }
        }
        .padding(.leading, DS.Space.md).padding(.bottom, DS.Space.xs)
    }

    // MARK: One moment

    private func moment(_ sample: ActivitySnapshot) -> some View {
        Panel(title: selected == nil ? "Latest reading" : sample.sampledAt.formatted(date: .abbreviated, time: .standard),
              detail: selected == nil ? "Click a chart to look at another moment." : "") {
            if selected != nil { Button("Back to latest") { selected = nil }.buttonStyle(DSButtonStyle(kind: .quiet, compact: true)) }
            Button("Save with a note…") { note = ""; noting = sample }.buttonStyle(DSButtonStyle(kind: .secondary, compact: true))
        } content: {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: DS.Space.md)], alignment: .leading, spacing: DS.Space.sm) {
                number("CPU", sample.cpuPercent.map { String(format: "%.0f%%", $0) })
                number("Memory pressure", HealthMemoryPressure(rawValue: sample.memoryPressure)?.title)
                number("Swap", sample.swapUsed.map(fmt))
                number("Free space", sample.diskFree.map(fmt))
                number("Read from disk", sample.diskReadRate.map(rate))
                number("Written to disk", sample.diskWriteRate.map(rate))
                number("Download", sample.networkDownloadRate.map(rate))
                number("Upload", sample.networkUploadRate.map(rate))
            }
            VStack(spacing: 0) {
                ForEach(sample.apps.sorted { ($0.footprint ?? $0.rss ?? 0) > ($1.footprint ?? $1.rss ?? 0) }.prefix(6)) { app in
                    HStack {
                        Text(app.name).font(.dsBodyEmphasis).lineLimit(1)
                        Spacer()
                        Text(ActivityTrends.cpu(for: app.id, in: sample).map { String(format: "%.0f%% CPU", $0) } ?? "–").foregroundStyle(.secondary)
                        Text((app.footprint ?? app.rss).map(fmt) ?? "–").frame(width: 88, alignment: .trailing)
                    }
                    .font(.dsBody).monospacedDigit().padding(.vertical, 5)
                    Divider()
                }
            }
        }
    }

    private var saved: some View {
        Panel(title: "Saved moments") {
            ForEach(activity.bookmarks.reversed()) { one in
                HStack {
                    Button { selected = one.snapshot } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(one.note.isEmpty ? "No note" : one.note).font(.dsBodyEmphasis).lineLimit(2)
                            Text(one.snapshot.sampledAt.formatted(date: .abbreviated, time: .shortened)).font(.dsCaption).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                    Button { activity.deleteMoment(one) } label: { Image(systemName: "xmark") }
                        .buttonStyle(DSIconButtonStyle()).help("Forget this moment").accessibilityLabel("Forget this moment")
                }
            }
        }
    }

    private func noteSheet(_ sample: ActivitySnapshot) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.md) {
            Text("Save this moment").font(.dsTitle)
            Text(sample.sampledAt.formatted(date: .abbreviated, time: .standard)).font(.dsCaption).foregroundStyle(.secondary)
            TextField("What was going on?", text: $note, axis: .vertical).lineLimit(3...5)
            HStack {
                Spacer()
                Button("Cancel") { noting = nil }.buttonStyle(DSButtonStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Save") { activity.saveMoment(note: note, snapshot: sample); noting = nil }
                    .buttonStyle(DSButtonStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
        .padding(DS.Space.lg).frame(width: 420)
    }

    // MARK: Pieces

    private func number(_ title: String, _ value: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value ?? "–").font(.dsHeadline).monospacedDigit()
            Text(title).font(.dsCaption).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func rate(_ value: Double) -> String {
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { return "–" }
        return fmt(Int64(value)) + "/s"
    }

    private func chart(_ value: (ActivitySnapshot) -> Double?, unit: String, maximum: Double? = nil, stepped: Bool = false) -> some View {
        let points = ActivityTrendPoint.make(activity.history, hours: hours, value: value)
        let top = maximum ?? max(1, (points.map(\.value).max() ?? 1) * 1.1)
        return Chart(points) { point in
            LineMark(x: .value("Time", point.sample.sampledAt), y: .value(unit, point.value), series: .value("Part", point.segment))
                .foregroundStyle(DS.Palette.accent).interpolationMethod(stepped ? .stepEnd : .linear)
            // A lone reading between two gaps would otherwise not be drawn at all.
            PointMark(x: .value("Time", point.sample.sampledAt), y: .value(unit, point.value)).symbolSize(5).foregroundStyle(DS.Palette.accent)
            if selected?.id == point.id {
                PointMark(x: .value("Time", point.sample.sampledAt), y: .value(unit, point.value)).foregroundStyle(DS.Palette.warning)
            }
        }
        .chartYScale(domain: 0...top).chartLegend(.hidden).frame(height: 130)
        .overlay { if points.isEmpty { Text("Not recorded in this time").font(.dsCaption).foregroundStyle(.secondary) } }
        .chartOverlay { proxy in
            GeometryReader { geometry in
                Rectangle().fill(.clear).contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                        guard let frame = proxy.plotFrame, let date: Date = proxy.value(atX: drag.location.x - geometry[frame].origin.x) else { return }
                        selected = activity.history.min { abs($0.sampledAt.timeIntervalSince(date)) < abs($1.sampledAt.timeIntervalSince(date)) }
                    })
            }
        }
        .accessibilityLabel("\(unit) over time")
    }

    private func export(json: Bool) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [json ? .json : .commaSeparatedText]
        panel.nameFieldStringValue = json ? "FastMac-activity.json" : "FastMac-activity.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if json { try ActivityRepository.json(activity.history, includeAppNames: includeAppNames).write(to: url, options: .atomic) }
            else { try ActivityRepository.csv(activity.history, includeAppNames: includeAppNames).write(to: url, atomically: true, encoding: .utf8) }
            outcome = "Exported \(activity.history.count) readings."
        } catch { outcome = "The export failed: " + error.localizedDescription }
    }
}
