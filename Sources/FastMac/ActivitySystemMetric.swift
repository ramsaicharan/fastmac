import Foundation

enum ActivitySystemMetric: String, CaseIterable, Identifiable {
    case pressure = "Memory pressure", cpu = "CPU", memory = "Memory in use"
    case swap = "Swap", compressed = "Compressed memory"
    case swapIn = "Swap in", swapOut = "Swap out", diskFree = "Free space"
    case diskRead = "Read from disk", diskWrite = "Written to disk"
    case download = "Download", upload = "Upload"
    case gpu = "Graphics", battery = "Battery", thermal = "Heat"
    var id: String { rawValue }
    var unit: String {
        switch self {
        case .pressure, .thermal: "Level"
        case .cpu, .gpu, .battery: "%"
        case .memory, .swap, .compressed, .diskFree: "GiB"
        default: "MiB/s"
        }
    }
    var maximum: Double? {
        switch self { case .pressure: 2; case .thermal: 3; case .cpu, .gpu, .battery: 100; default: nil }
    }
    var explanation: String {
        switch self {
        case .pressure: "How short of memory macOS says it is: 0 normal, 1 elevated, 2 critical."
        case .thermal: "How hot macOS says it is: 0 normal, 1 warm, 2 serious, 3 critical."
        case .swap: "Memory moved to the disk. It takes up free space, and can stay there after the busy moment has passed."
        case .swapIn, .swapOut: "Memory moving between RAM and the disk right then. This is what makes a Mac feel slow."
        case .compressed: "Memory macOS squeezed to make room."
        case .memory: "What apps and macOS hold. Readings from before version 3 also count files macOS keeps ready."
        case .diskRead, .diskWrite: "Reading and writing by your own programs."
        case .download, .upload: "Network traffic of the whole Mac."
        case .gpu: "How busy the graphics chip was."
        case .cpu: "100% means every core was fully busy."
        case .battery: "Charge left."
        case .diskFree: "Free space on the startup disk."
        }
    }
    func value(_ sample: ActivitySnapshot) -> Double? {
        func gib(_ value: Int64?) -> Double? { value.map { Double($0) / 1_073_741_824 } }
        func rate(_ value: Double?) -> Double? { value.map { $0 / 1_048_576 } }
        switch self {
        case .pressure: return ["normal": 0.0, "warning": 1.0, "critical": 2.0][sample.memoryPressure]
        case .thermal: return ["normal": 0.0, "nominal": 0.0, "warm": 1.0, "fair": 1.0,
                              "serious": 2.0, "hot": 2.0, "critical": 3.0][sample.thermalState.lowercased()]
        case .cpu: return sample.cpuPercent
        case .memory: return gib(sample.memoryUsed)
        case .swap: return gib(sample.swapUsed)
        case .compressed: return gib(sample.compressedBytes)
        case .swapIn: return rate(sample.swapInRate)
        case .swapOut: return rate(sample.swapOutRate)
        case .diskFree: return gib(sample.diskFree)
        case .diskRead: return rate(sample.diskReadRate)
        case .diskWrite: return rate(sample.diskWriteRate)
        case .download: return rate(sample.networkDownloadRate)
        case .upload: return rate(sample.networkUploadRate)
        case .gpu: return sample.gpuPercent
        case .battery: return sample.batteryPercent.map(Double.init)
        }
    }
}
