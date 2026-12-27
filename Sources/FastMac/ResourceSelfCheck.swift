import Foundation
import Darwin
import IOKit.ps

enum ResourceSelfCheck {
    static func run() -> [String] {
        var lines: [String] = []
        func check(_ label: String, _ ok: Bool, _ detail: String = "") {
            lines.append("\(ok ? "PASS" : "FAIL")  \(label)\(detail.isEmpty ? "" : ": \(detail)")")
        }
        let origin = Date(timeIntervalSince1970: 1_700_000_000)
        func counters(_ seconds: TimeInterval, _ received: UInt64, _ sent: UInt64, name: String = "en0") -> NetworkCounterSnapshot {
            NetworkCounterSnapshot(at: origin.addingTimeInterval(seconds), uptime: 500 + seconds,
                                   counters: [NetworkInterfaceCounter(name: name, received: received, sent: sent)])
        }
        let first = counters(0, 1_000, 500), second = counters(2, 3_000, 1_500)
        let rate = ResourceProbe.networkRate(current: second, previous: first)
        check("network rates derive from byte deltas and monotonic elapsed time", rate.downloadBytesPerSecond == 1_000 && rate.uploadBytesPerSecond == 500)
        check("network baseline is unavailable rather than zero", ResourceProbe.networkRate(current: first, previous: nil).downloadBytesPerSecond == nil)
        check("stable zero traffic is measured as zero", ResourceProbe.networkRate(current: counters(2, 1_000, 500), previous: first).downloadBytesPerSecond == 0)
        check("network counter reset discards interval", ResourceProbe.networkRate(current: counters(2, 100, 1_500), previous: first).downloadBytesPerSecond == nil)
        check("network interface change discards interval", ResourceProbe.networkRate(current: counters(2, 3_000, 1_500, name: "en1"), previous: first).downloadBytesPerSecond == nil)
        check("long sleep or monitoring gap discards interval", ResourceProbe.networkRate(current: counters(120, 3_000, 1_500), previous: first).downloadBytesPerSecond == nil)
        var backwards = second; backwards.at = origin.addingTimeInterval(-3)
        check("wall clock moving backwards discards interval", ResourceProbe.networkRate(current: backwards, previous: first).downloadBytesPerSecond == nil)
        var unavailable = second; unavailable.counters = []; unavailable.unavailableReason = "Unavailable"
        check("missing interfaces give no rate", ResourceProbe.networkRate(current: unavailable, previous: first).downloadBytesPerSecond == nil)
        let active = UInt32(IFF_UP | IFF_RUNNING)
        check("physical filter rejects VPN, AWDL, loopback and bridge", ["utun4", "awdl0", "lo0", "bridge0", "en", "enfoo"].allSatisfy { !ResourceProbe.isPhysicalInterface(name: $0, flags: active) })
        check("physical filter accepts active en and rejects down en", ResourceProbe.isPhysicalInterface(name: "en0", flags: active) && !ResourceProbe.isPhysicalInterface(name: "en0", flags: 0))
        let interfaces = [NetworkInterfaceCounter(name: "en0", received: 1, sent: 1), NetworkInterfaceCounter(name: "en1", received: 1, sent: 1)]
        check("default physical interface avoids aggregation", ResourceProbe.selectInterfaces(interfaces, primary: "en1").map(\.name) == ["en1"])
        check("VPN default reports only available physical transport", ResourceProbe.selectInterfaces(interfaces, primary: "utun0").map(\.name) == ["en0", "en1"])
        var multiFirst = first, multiSecond = second
        multiFirst.counters = [NetworkInterfaceCounter(name: "en0", received: 2_000, sent: 100), NetworkInterfaceCounter(name: "en1", received: 100, sent: 100)]
        multiSecond.counters = [NetworkInterfaceCounter(name: "en0", received: 100, sent: 200), NetworkInterfaceCounter(name: "en1", received: 9_000, sent: 200)]
        check("one interface reset cannot hide behind another's traffic", ResourceProbe.networkRate(current: multiSecond, previous: multiFirst).downloadBytesPerSecond == nil)

        let noBattery = ResourceProbe.parseBattery(powerSource: nil, registry: ["CycleCount": 2])
        check("desktop battery absence remains explicit", noBattery.present == false && noBattery.percent == nil && noBattery.cycleCount == nil)
        check("not-present power source is not a laptop battery", ResourceProbe.parseBattery(powerSource: [kIOPSIsPresentKey: false], registry: nil).present == false)
        let source: [String: Any] = [kIOPSCurrentCapacityKey: 40, kIOPSMaxCapacityKey: 80, kIOPSIsChargingKey: true, kIOPSPowerSourceStateKey: kIOPSACPowerValue]
        let battery = ResourceProbe.parseBattery(powerSource: source, registry: ["CycleCount": 321, "DesignCapacity": 5_000, "AppleRawMaxCapacity": 4_000])
        check("battery charge scales documented capacities", battery.percent == 50 && battery.isCharging == true && battery.isOnBattery == false)
        check("battery raw capacity estimate and cycles are typed", battery.healthPercent == 80 && battery.cycleCount == 321)
        let missing = ResourceProbe.parseBattery(powerSource: [:], registry: ["MaxCapacity": 100, "DesignCapacity": 5_000, "Temperature": 3_000])
        check("percent-scaled max capacity is never interpreted as battery health", missing.healthPercent == nil)
        check("unvalidated temperature units stay unavailable", missing.temperatureCelsius == nil)
        check("missing battery fields remain nil", missing.percent == nil && missing.cycleCount == nil && missing.isCharging == nil)
        check("booleans and strings never become numeric readings", ResourceProbe.number(true) == nil && ResourceProbe.number("82") == nil)
        check("GPU missing or malformed counters stay unavailable", ResourceProbe.parseGPUUtilization([:]) == nil && ResourceProbe.parseGPUUtilization(["Device Utilization %": "23"]) == nil && ResourceProbe.parseGPUUtilization(["Device Utilization %": 101]) == nil)
        check("GPU genuine zero and bounded numeric values are supported", ResourceProbe.parseGPUUtilization(["Device Utilization %": 0]) == 0 && ResourceProbe.parseGPUUtilization(["Device Utilization %": 23.5]) == 23.5)

        check("known runtime versions are recognized without broad prefix guesses", ProcessExplanation.runtimeName("python3.12") == "Python"
              && ProcessExplanation.runtimeName("python-unrelated") == nil && ProcessExplanation.runtimeName("node") == "Node.js")

        let start = ProcessInfo.processInfo.systemUptime
        let timeout = BoundedCommand.run(executable: "/bin/sleep", arguments: ["2"], timeout: 0.05, byteLimit: 1_024)
        check("a slow helper is stopped in time", timeout.timedOut && ProcessInfo.processInfo.systemUptime - start < 1)
        let bounded = BoundedCommand.run(executable: "/usr/bin/yes", arguments: ["fixture"], timeout: 0.2, byteLimit: 128)
        check("a helper that never stops talking is cut off", bounded.truncated && bounded.data.count <= 128)

        // Live reads stay limited to counters that identify nobody.
        let probeStart = ProcessInfo.processInfo.systemUptime
        let liveNetwork = ResourceProbe.networkCounters()
        let liveBattery = ResourceProbe.battery()
        let liveGPU = ResourceProbe.gpu()
        check("live resource probes finish within a lightweight sampling budget", ProcessInfo.processInfo.systemUptime - probeStart < 1)
        check("live network counter absence has an explanation", !liveNetwork.counters.isEmpty || liveNetwork.unavailableReason != nil)
        check("live battery charge is optional and bounded", liveBattery.percent.map { (0...100).contains($0) } ?? true)
        check("live GPU utilization is optional and bounded", liveGPU.utilizationPercent.map { $0 >= 0 && $0 <= 100 } ?? true)
        return lines
    }
}
