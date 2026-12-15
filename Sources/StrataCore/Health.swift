// MIT License - Copyright (c) fintonlabs.com
import Darwin
import Foundation

public struct DiskHealth: Equatable, Sendable {
    public var smart: String?          // "Verified", "Failing", "Not Supported"
    public var wearPercent: Int?       // 0 = new, 100 = rated life used up
    public var sparePercent: Int?
    public var celsius: Int?
    public var mediaErrors: Int?
    public var bytesWritten: Double?
    public var powerOnHours: Int?
    public var encrypted: Bool?
    public var total: Int64 = 0
    public var free: Int64 = 0

    public enum Verdict: Sendable { case good, watch, bad }
    public var verdict: Verdict {
        if let s = smart, s.lowercased().contains("fail") { return .bad }
        if (mediaErrors ?? 0) > 0 || (wearPercent ?? 0) >= 90 || (sparePercent ?? 100) < 20 { return .bad }
        if (wearPercent ?? 0) >= 70 || (celsius ?? 0) >= 70 { return .watch }
        if total > 0, Double(free) / Double(total) < 0.08 { return .watch }
        return .good
    }

    public static func load(_ mount: String = "/") -> DiskHealth? {
        guard let r = try? Shell.run("/usr/sbin/diskutil", ["info", "-plist", mount]), r.status == 0 else { return nil }
        return parse(r.out)
    }

    static func parse(_ data: Data) -> DiskHealth? {
        guard let d = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else { return nil }
        var h = DiskHealth()
        h.smart = d["SMARTStatus"] as? String
        h.encrypted = d["FileVault"] as? Bool
        h.total = (d["APFSContainerSize"] as? NSNumber ?? d["TotalSize"] as? NSNumber)?.int64Value ?? 0
        h.free = (d["APFSContainerFree"] as? NSNumber ?? d["FreeSpace"] as? NSNumber)?.int64Value ?? 0
        let s = d["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] ?? [:]
        // The name is Apple's own warning, so every one of these may be missing.
        func n(_ k: String) -> Int? { (s[k] as? NSNumber)?.intValue }
        h.wearPercent = n("PERCENTAGE_USED")
        h.sparePercent = n("AVAILABLE_SPARE")
        if let k = n("TEMPERATURE"), k > 200 { h.celsius = k - 273 }
        h.mediaErrors = n("MEDIA_ERRORS_0")
        h.powerOnHours = n("POWER_ON_HOURS_0")
        // NVMe counts in thousands of 512-byte blocks.
        if let u = n("DATA_UNITS_WRITTEN_0") { h.bytesWritten = Double(u) * 512_000 }
        return h
    }
}

public struct BatteryHealth: Equatable, Sendable {
    public var percent: Int
    public var capacityPercent: Int?   // of the design capacity
    public var cycles: Int?
    public var charging: Bool
    public var plugged: Bool

    public static func load() -> BatteryHealth? {
        guard let r = try? Shell.run("/usr/sbin/ioreg", ["-arn", "AppleSmartBattery"]), r.status == 0,
              let list = (try? PropertyListSerialization.propertyList(from: r.out, format: nil)) as? [[String: Any]],
              let b = list.first else { return nil }
        func n(_ k: String) -> Int? { (b[k] as? NSNumber)?.intValue }
        guard let cur = n("CurrentCapacity"), let max = n("MaxCapacity"), max > 0 else { return nil }
        let nested = b["BatteryData"] as? [String: Any]
        let design = n("DesignCapacity") ?? (nested?["DesignCapacity"] as? NSNumber)?.intValue
        let full = n("NominalChargeCapacity") ?? (nested?["NominalChargeCapacity"] as? NSNumber)?.intValue ?? n("AppleRawMaxCapacity")
        var cap: Int?
        if let d = design, let f = full, d > 0 { cap = min(100, Int((Double(f) / Double(d) * 100).rounded())) }
        return BatteryHealth(percent: cur * 100 / max, capacityPercent: cap, cycles: n("CycleCount"),
                             charging: b["IsCharging"] as? Bool ?? false, plugged: b["ExternalConnected"] as? Bool ?? false)
    }
}

public struct Vitals: Equatable, Sendable {
    public struct Proc: Equatable, Identifiable, Sendable {
        public let id: Int32; public let name: String; public let cpu: Double; public let memory: Int64
    }
    public var cpu = 0.0               // 0...1 across all cores
    public var memoryUsed: Int64 = 0
    public var memoryTotal: Int64 = 0
    public var swapUsed: Int64 = 0
    public var load = 0.0
    public var uptime: TimeInterval = 0
    public var procs: [Proc] = []
}

public final class VitalsReader: @unchecked Sendable {
    private var last: (busy: Double, total: Double)?
    public init() {}

    public func read() -> Vitals {
        var v = Vitals()
        var info = host_cpu_load_info()
        var n = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &n) }
        }
        if ok == KERN_SUCCESS {
            let t = info.cpu_ticks
            let busy = Double(t.0) + Double(t.1) + Double(t.3), total = busy + Double(t.2)
            if let l = last, total > l.total { v.cpu = max(0, min(1, (busy - l.busy) / (total - l.total))) }
            last = (busy, total)
        }
        var vm = vm_statistics64()
        var m = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let vok = withUnsafeMutablePointer(to: &vm) { p in
            p.withMemoryRebound(to: integer_t.self, capacity: Int(m)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &m) }
        }
        v.memoryTotal = Int64(ProcessInfo.processInfo.physicalMemory)
        if vok == KERN_SUCCESS {
            // What Activity Monitor calls "used": app memory, wired and compressed.
            let pages = Int64(vm.internal_page_count) - Int64(vm.purgeable_count) + Int64(vm.wire_count) + Int64(vm.compressor_page_count)
            v.memoryUsed = max(0, min(v.memoryTotal, pages * Int64(getpagesize())))
        }
        var sw = xsw_usage(); var len = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &sw, &len, nil, 0) == 0 { v.swapUsed = Int64(sw.xsu_used) }
        var avg = [0.0, 0, 0]; getloadavg(&avg, 3); v.load = avg[0]
        var boot = timeval(); len = MemoryLayout<timeval>.size
        if sysctlbyname("kern.boottime", &boot, &len, nil, 0) == 0 { v.uptime = Date().timeIntervalSince1970 - Double(boot.tv_sec) }
        if let r = try? Shell.run("/bin/ps", ["-Aceo", "pid=,pcpu=,rss=,comm=", "-r"]) {
            v.procs = String(decoding: r.out, as: UTF8.self).split(separator: "\n").compactMap { line in
                let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
                guard f.count == 4, let pid = Int32(f[0]), let cpu = Double(f[1]), let rss = Int64(f[2]) else { return nil }
                return Vitals.Proc(id: pid, name: f[3].trimmingCharacters(in: .whitespaces), cpu: cpu, memory: rss * 1024)
            }
        }
        return v
    }
}

/// Places that tend to fill up with things a Mac can rebuild.
public struct Reclaimable: Identifiable, Sendable {
    public let title: String
    public let path: String
    public let note: String
    public var bytes: Int64
    public var id: String { path }

    public static func scan(home: String = NSHomeDirectory(), cancelled: () -> Bool = { false }) -> [Reclaimable] {
        let places: [(String, String, String)] = [
            ("Trash", ".Trash", "Gone for good once emptied"),
            ("App caches", "Library/Caches", "Apps rebuild these"),
            ("Xcode build data", "Library/Developer/Xcode/DerivedData", "Rebuilt on the next build"),
            ("Xcode device support", "Library/Developer/Xcode/iOS DeviceSupport", "Fetched again from the device"),
            ("Xcode archives", "Library/Developer/Xcode/Archives", "Keep the ones you shipped"),
            ("Simulators", "Library/Developer/CoreSimulator", "Remove unused ones from Xcode"),
            ("npm cache", ".npm", "Downloaded again when needed"),
            ("Tool caches", ".cache", "Includes model downloads"),
            ("Gradle cache", ".gradle", "Downloaded again when needed"),
            ("Logs", "Library/Logs", "Old diagnostics"),
        ]
        return places.compactMap { t, p, note in
            if cancelled() { return nil }
            let path = home + "/" + p
            guard let n = FolderScanner.scan(path), n.bytes > 50_000_000 else { return nil }
            return Reclaimable(title: t, path: path, note: note, bytes: n.bytes)
        }.sorted { $0.bytes > $1.bytes }
    }
}
