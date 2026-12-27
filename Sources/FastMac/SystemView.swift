import SwiftUI

/// Network, battery, graphics, what keeps this Mac awake, and Docker. Read once when the
/// page opens; the activity monitor owns everything that repeats.
@MainActor
final class SystemModel: ObservableObject {
    @Published private(set) var network = NetworkRateSnapshot()
    @Published private(set) var battery = BatteryResourceSnapshot()
    @Published private(set) var gpu = GPUResourceSnapshot()
    @Published private(set) var sleep: SleepAssertionsSnapshot?
    @Published private(set) var docker: DockerOverviewSnapshot?
    @Published private(set) var reading = false
    private var task: Task<Void, Never>?

    init(network: NetworkRateSnapshot = NetworkRateSnapshot(), battery: BatteryResourceSnapshot = BatteryResourceSnapshot(),
         gpu: GPUResourceSnapshot = GPUResourceSnapshot(), sleep: SleepAssertionsSnapshot? = nil, docker: DockerOverviewSnapshot? = nil) {
        self.network = network; self.battery = battery; self.gpu = gpu; self.sleep = sleep; self.docker = docker
    }

    func read() {
        guard task == nil else { return }
        reading = true
        task = Task { [weak self] in
            async let assertions = Task.detached(priority: .utility) { SleepAssertionProbe.refresh() }.value
            async let containers = Task.detached(priority: .utility) { DockerResourceProbe.executablePath() == nil ? nil : DockerResourceProbe.refresh() }.value
            let first = await Task.detached(priority: .utility) { (ResourceProbe.networkCounters(), ResourceProbe.battery(), ResourceProbe.gpu()) }.value
            self?.battery = first.1; self?.gpu = first.2
            self?.sleep = await assertions
            try? await Task.sleep(for: .seconds(1))
            let second = await Task.detached(priority: .utility) { ResourceProbe.networkCounters() }.value
            guard let self, !Task.isCancelled else { return }
            self.network = ResourceProbe.networkRate(current: second, previous: first.0)
            self.docker = await containers
            self.reading = false; self.task = nil
        }
    }

    func cancel() { task?.cancel(); task = nil; reading = false }
}

struct SystemView: View {
    @StateObject private var model: SystemModel
    private let automaticallyReads: Bool

    init(model: SystemModel? = nil, automaticallyReads: Bool = true) {
        _model = StateObject(wrappedValue: model ?? SystemModel())
        self.automaticallyReads = automaticallyReads
    }

    var body: some View {
        ScrollView { snapshotContent }
            .onAppear { if automaticallyReads { model.read() } }
            .onDisappear { model.cancel() }
    }

    var snapshotContent: some View {
        PageContent {
            Panel(title: "Right now") {
                Button { model.read() } label: { Label("Read again", systemImage: "arrow.clockwise") }
                    .buttonStyle(DSButtonStyle(kind: .quiet, compact: true)).disabled(model.reading)
            } content: {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: DS.Space.md)], alignment: .leading, spacing: DS.Space.md) {
                    number("Download", rate(model.network.downloadBytesPerSecond), "Network")
                    number("Upload", rate(model.network.uploadBytesPerSecond), "Network")
                    number("Graphics", model.gpu.utilizationPercent.map { String(format: "%.0f%%", $0) }, "Busy")
                    if model.battery.present == true {
                        number("Battery", model.battery.percent.map { "\($0)%" }, power)
                        number("Battery health", model.battery.healthPercent.map { String(format: "%.0f%%", $0) },
                               model.battery.cycleCount.map { "\($0) charge cycles" } ?? "Of its first capacity")
                        if let heat = model.battery.temperatureCelsius { number("Battery heat", String(format: "%.0f °C", heat), "Measured inside") }
                    }
                }
            }
            awake
            if let docker = model.docker { containers(docker) }
        }
    }

    private var power: String {
        if model.battery.isCharging == true { return "Charging" }
        return switch model.battery.isOnBattery { case true?: "On battery"; case false?: "Plugged in"; case nil: "Charge" }
    }

    // MARK: Sleep

    private var keepers: [SleepKeeper] { model.sleep?.keepers ?? [] }

    private var awake: some View {
        Panel(title: "Keeping this Mac awake") {
            if model.sleep == nil {
                Text("Reading…").font(.dsBody).foregroundStyle(.secondary)
            } else if model.sleep?.available == false {
                Text("macOS did not say.").font(.dsBody).foregroundStyle(.secondary)
            } else if keepers.isEmpty {
                Text("Nothing. It sleeps when you leave it.").font(.dsBody).foregroundStyle(.secondary)
            } else {
                VStack(spacing: DS.Space.xs) {
                    ForEach(keepers) { one in
                        HStack {
                            Text(one.name).font(.dsBodyEmphasis)
                            Text(one.effect).font(.dsBody).foregroundStyle(.secondary)
                            Spacer()
                            Text("for \(one.since)").font(.dsCaption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
        }
    }

    // MARK: Docker

    private func containers(_ docker: DockerOverviewSnapshot) -> some View {
        Panel(title: "Docker") {
            if docker.containers.isEmpty {
                Text(docker.message).font(.dsBody).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(spacing: DS.Space.xs) {
                    ForEach(docker.containers) { one in
                        HStack(spacing: DS.Space.sm) {
                            StatusDot(color: one.state == "running" ? DS.Palette.good : DS.Palette.fillStrong)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(one.name).font(.dsBodyEmphasis).lineLimit(1)
                                Text("\(one.image), \(one.status)").font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if let cpu = one.cpuPercent { Text(String(format: "%.0f%% CPU", cpu)).font(.dsBody).monospacedDigit().foregroundStyle(.secondary) }
                            if let memory = one.memoryUsage { Text(memory).font(.dsBody).monospacedDigit() }
                        }
                    }
                }
            }
        }
    }

    // MARK: Pieces

    private func number(_ title: String, _ value: String?, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.xxs) {
            Text(title).font(.dsBodyEmphasis).foregroundStyle(.secondary)
            Text(value ?? "–").font(.dsMetricCompact).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
            Text(value == nil && !model.reading ? "Not available" : detail).font(.dsCaption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
    }

    private func rate(_ value: Double?) -> String? {
        value.map { fmt(Int64(min(1e15, max(0, $0)))) + "/s" }
    }
}
