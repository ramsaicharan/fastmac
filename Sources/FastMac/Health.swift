import Foundation
import Combine
import Darwin

/// OS pressure levels, deliberately separate from percentages of occupied RAM.
enum HealthMemoryPressure: String, CaseIterable {
    case normal, warning, critical, unknown

    var title: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "Critical"
        case .unknown: "Unavailable"
        }
    }

    /// The sysctl exposes dispatch flags, not XNU's internal 0...4 level enum.
    static func fromKernelFlag(_ flag: Int32) -> HealthMemoryPressure {
        switch UInt32(bitPattern: flag) {
        case UInt32(DispatchSource.MemoryPressureEvent.normal.rawValue): .normal
        case UInt32(DispatchSource.MemoryPressureEvent.warning.rawValue): .warning
        case UInt32(DispatchSource.MemoryPressureEvent.critical.rawValue): .critical
        default: .unknown
        }
    }
}

enum HealthStatus: String, CaseIterable {
    case comfortable, attention, critical, unknown

    var title: String {
        switch self {
        case .comfortable: "Comfortable"
        case .attention: "Review recommended"
        case .critical: "Needs attention"
        case .unknown: "Some readings unavailable"
        }
    }

    var icon: String {
        switch self {
        case .comfortable: "checkmark.circle.fill"
        case .attention: "exclamationmark.circle.fill"
        case .critical: "exclamationmark.triangle.fill"
        case .unknown: "questionmark.circle"
        }
    }
}

struct HealthSample {
    var memory: MemorySample
    var memoryPressure: HealthMemoryPressure
    var diskFree: Int64
    var diskTotal: Int64
    var thermalState: ProcessInfo.ThermalState
    var sampledAt: Date = Date()
    var memoryAvailable: Bool = true
    var swapAvailable: Bool = true

    var diskAvailable: Bool { diskTotal > 0 && diskFree >= 0 && diskFree <= diskTotal }
    var diskFreeFraction: Double? {
        diskAvailable ? Double(diskFree) / Double(diskTotal) : nil
    }

    /// Headroom policies, not performance measurements. Both thresholds are shown in UI.
    var storageStatus: HealthStatus {
        guard let fraction = diskFreeFraction else { return .unknown }
        if diskFree < 5 * 1_073_741_824 || fraction < 0.05 { return .critical }
        if diskFree < 20 * 1_073_741_824 || fraction < 0.10 { return .attention }
        return .comfortable
    }

    static let swapReportFloor: Int64 = 2 * 1_073_741_824

    /// How far demand has outgrown RAM: swap in use against installed memory. At half of
    /// RAM, apps are regularly waiting on the disk; at all of it, the Mac is thrashing.
    /// This feeds a recommendation only, never `status`: swap that merely exists is not
    /// pressure, and macOS can read "normal" while a small Mac pages constantly.
    var swapLoad: HealthStatus {
        guard swapAvailable, memoryAvailable, memory.total > 0 else { return .unknown }
        guard memory.swapUsed >= Self.swapReportFloor else { return .comfortable }
        let share = Double(memory.swapUsed) / Double(memory.total)
        return share >= 1 ? .critical : share >= 0.5 ? .attention : .comfortable
    }

    var thermalTitle: String {
        switch thermalState {
        case .nominal: "Normal"
        case .fair: "Warm"
        case .serious: "Serious"
        case .critical: "Critical"
        @unknown default: "Unavailable"
        }
    }

    var thermalStatus: HealthStatus {
        switch thermalState {
        case .nominal: .comfortable
        case .fair, .serious: .attention
        case .critical: .critical
        @unknown default: .unknown
        }
    }

    var memoryStatus: HealthStatus {
        switch memoryPressure {
        case .normal: memoryAvailable ? .comfortable : .unknown
        case .warning: .attention
        case .critical: .critical
        case .unknown: .unknown
        }
    }

    var status: HealthStatus {
        let signals = [storageStatus, thermalStatus, memoryStatus]
        if signals.contains(.critical) { return .critical }
        if signals.contains(.attention) { return .attention }
        if signals.contains(.unknown) { return .unknown }
        return .comfortable
    }

    var statusTitle: String { status.title }
    var statusDetail: String {
        var reasons: [String] = []
        if storageStatus == .critical || storageStatus == .attention {
            reasons.append("\(fmt(diskFree)) of storage is free")
        }
        if memoryStatus == .critical || memoryStatus == .attention {
            reasons.append("memory pressure is \(memoryPressure.title.lowercased())")
        }
        if thermalStatus == .critical || thermalStatus == .attention {
            reasons.append("heat is \(thermalTitle.lowercased())")
        }
        if !reasons.isEmpty { return reasons.joined(separator: " · ") + "." }
        if status == .unknown {
            return "What FastMac could read is fine. The rest is marked below."
        }
        return "Free space, memory and heat are all fine."
    }
}

enum HealthProbe {
    /// Fixed-cost reads only. No process enumeration, shell command, or folder traversal.
    static func sample() -> HealthSample {
        let (memory, memoryAvailable, swapAvailable) = readMemory()
        let disk = MemoryProbe.diskFree()
        var flag: Int32 = 0
        var flagSize = MemoryLayout<Int32>.size
        let pressure = sysctlbyname("kern.memorystatus_vm_pressure_level", &flag, &flagSize, nil, 0) == 0
            && flagSize == MemoryLayout<Int32>.size
            ? HealthMemoryPressure.fromKernelFlag(flag) : .unknown
        return HealthSample(memory: memory, memoryPressure: pressure,
                            diskFree: disk.free, diskTotal: disk.total,
                            thermalState: ProcessInfo.processInfo.thermalState,
                            memoryAvailable: memoryAvailable, swapAvailable: swapAvailable)
    }

    private static func readMemory() -> (MemorySample, Bool, Bool) {
        var memory = MemorySample()
        memory.total = Int64(clamping: ProcessInfo.processInfo.physicalMemory)
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size /
                                           MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        // This monitor lives for days. Release the send right obtained by each read.
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        if result == KERN_SUCCESS {
            let page = MemoryProbe.pageSize
            memory.free = Int64(info.free_count) * page
            memory.app = (Int64(info.active_count) + Int64(info.inactive_count)
                          + Int64(info.speculative_count)) * page
            memory.wired = Int64(info.wire_count) * page
            memory.compressor = Int64(info.compressor_page_count) * page
            memory.stored = Int64(info.total_uncompressed_pages_in_compressor) * page
            memory.fileBacked = Int64(info.external_page_count) * page
            memory.purgeable = Int64(info.purgeable_count) * page
            memory.swapInPages = info.swapins
            memory.swapOutPages = info.swapouts
        }
        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapAvailable = sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0
            && swapSize == MemoryLayout<xsw_usage>.size
        if swapAvailable {
            memory.swapUsed = Int64(clamping: swap.xsu_used)
            memory.swapTotal = Int64(clamping: swap.xsu_total)
        }
        return (memory, result == KERN_SUCCESS && memory.total > 0, swapAvailable)
    }
}

extension HealthStatus {
    /// Worst first. An unavailable reading ranks above a comfortable one.
    var priority: Int {
        switch self { case .critical: 3; case .attention: 2; case .unknown: 1; case .comfortable: 0 }
    }
}

struct HealthRecommendation: Identifiable {
    let id: String
    let title: String
    let detail: String
    let buttonTitle: String
    let icon: String
    let destination: ViewKind
    let urgency: HealthStatus
}

enum HealthRecommendations {
    /// Only problems that were measured. Nothing is suggested "just in case".
    static func make(sample: HealthSample?) -> [HealthRecommendation] {
        guard let sample else { return [] }
        var result: [HealthRecommendation] = []
        func add(_ id: String, _ status: HealthStatus, _ title: String, _ detail: String, _ button: String, _ icon: String, _ place: ViewKind) {
            guard status == .attention || status == .critical else { return }
            result.append(HealthRecommendation(id: id, title: title, detail: detail, buttonTitle: button, icon: icon, destination: place, urgency: status))
        }
        add("memory-pressure", sample.memoryStatus, "Memory is running short",
            "macOS reports \(sample.memoryPressure.title.lowercased()) memory pressure. Close what you no longer need.",
            "See what holds memory", "memorychip", .projects)
        let share = sample.memory.total > 0 ? Int((Double(sample.memory.swapUsed) / Double(sample.memory.total) * 100).rounded()) : 0
        add("heavy-swap", sample.swapLoad, "More is open than fits in memory",
            "\(fmt(sample.memory.swapUsed)) of memory is on the disk, \(share)% of this Mac’s \(fmt(sample.memory.total)). That slows everything and uses up free space.",
            "See what holds memory", "arrow.left.arrow.right", .projects)
        add("thermal", sample.thermalStatus, "This Mac is running hot",
            "macOS says heat is \(sample.thermalTitle.lowercased()), and may slow things down.",
            "See what is busy", "thermometer.medium", .performance)
        add("storage-headroom", sample.storageStatus, "Free space is low",
            "\(fmt(sample.diskFree)) is free. Apps and memory both need some of it.",
            "See what can go", "internaldrive", .cleanup)
        return result
    }
}

@MainActor
final class HealthMonitor: ObservableObject {
    nonisolated static let interval: TimeInterval = 15
    nonisolated static let tolerance: TimeInterval = 3

    @Published private(set) var sample: HealthSample?
    @Published private(set) var isMonitoring = false
    @Published private(set) var lastProbeMilliseconds: Double = 0

    private var timer: Timer?
    private var pressureSource: DispatchSourceMemoryPressure?
    private var lastPressureEvent: HealthMemoryPressure?
    private var generation = 0

    init() {}

    /// Render-check fixtures only: seeds visible state without sampling, creating
    /// a pressure listener, or installing a timer. Production uses init().
    init(fixtureSample: HealthSample?, isMonitoring: Bool) {
        self.sample = fixtureSample
        self.isMonitoring = isMonitoring
    }

    func start() {
        guard !isMonitoring else { return }
        isMonitoring = true
        generation &+= 1
        let epoch = generation
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressureSource = source
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.isMonitoring, self.generation == epoch,
                      let events = self.pressureSource?.data else { return }
                if events.contains(.critical) { self.lastPressureEvent = .critical }
                else if events.contains(.warning) { self.lastPressureEvent = .warning }
                else if events.contains(.normal) { self.lastPressureEvent = .normal }
                self.refresh()
            }
        }
        source.resume()
        refresh()
        let timer = Timer(timeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isMonitoring, self.generation == epoch else { return }
                self.refresh()
            }
        }
        timer.tolerance = Self.tolerance
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        generation &+= 1
        timer?.invalidate()
        timer = nil
        pressureSource?.cancel()
        pressureSource = nil
        lastPressureEvent = nil
        isMonitoring = false
    }

    /// A manual refresh is valid while paused, without restarting the background timer.
    func refresh() {
        let start = ProcessInfo.processInfo.systemUptime
        var reading = HealthProbe.sample()
        if reading.memoryPressure == .unknown, let lastPressureEvent {
            reading.memoryPressure = lastPressureEvent
        }
        sample = reading
        lastProbeMilliseconds = max(0, (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }

    deinit {
        timer?.invalidate()
        pressureSource?.cancel()
    }
}
