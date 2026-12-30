import Darwin
import Foundation
import IOKit
import IOKit.ps

/// The Mac's readings for its stats (docs/mac-stats-plan.md), raw: counters and levels, never rates.
/// MacStatsService turns two of them into a sample (MacStatsPolicy). Nothing here needs root, a
/// permission or the main thread. Not thread-safe: the service calls it on its own queue.
final class MacStatsSampler {
    struct Reading {
        /// Seconds since 1970.
        var time: Double
        var ticks: MacStatsPolicy.Ticks?
        var memUsed: Int64?
        /// Bytes since boot, Ethernet-type interfaces together (MacStatsPolicy.countsInterface).
        var netIn: UInt64?
        var netOut: UInt64?
        /// Bytes since boot, every block storage driver together.
        var diskRead: UInt64?
        var diskWrite: UInt64?
        var battery: Battery?
        /// The battery's telemetry of the whole Mac's load, mW; nil without one (a desktop Mac).
        var systemLoad: Int64?
    }

    struct Battery {
        /// 0…1.
        var level: Double
        var charging: Bool
        var onPower: Bool
        /// Minutes, as IOPS gives them (-1 while it works them out).
        var toEmpty: Int?
        var toFull: Int?
    }

    private let host = mach_host_self()
    /// AppleSmartBattery, looked up once; 0 on a Mac without one.
    private let smartBattery: io_service_t = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))

    deinit {
        if smartBattery != 0 { IOObjectRelease(smartBattery) }
        mach_port_deallocate(mach_task_self_, host)
    }

    /// Whether this Mac's battery reports its load (every Apple silicon laptop): power without root.
    var hasTelemetry: Bool { smartBattery != 0 && systemLoad() != nil }

    func read() -> Reading {
        let net = network()
        let disk = diskBytes()
        return Reading(time: Date().timeIntervalSince1970, ticks: cpuTicks(), memUsed: memoryUsed(),
                       netIn: net?.in, netOut: net?.out, diskRead: disk?.read, diskWrite: disk?.write,
                       battery: battery(), systemLoad: systemLoad())
    }

    /// The startup volume's size and what macOS can free for important use, bytes.
    func diskSpace() -> (total: Int64, free: Int64)? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let v = try? URL(fileURLWithPath: "/").resourceValues(forKeys: keys),
              let total = v.volumeTotalCapacity, let free = v.volumeAvailableCapacityForImportantUsage else { return nil }
        return (Int64(total), free)
    }

    // MARK: Readings

    private func cpuTicks() -> MacStatsPolicy.Ticks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        let t = info.cpu_ticks
        return MacStatsPolicy.Ticks(user: UInt64(t.0), system: UInt64(t.1), idle: UInt64(t.2), nice: UInt64(t.3))
    }

    private func memoryUsed() -> Int64? {
        var vm = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &vm) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard r == KERN_SUCCESS else { return nil }
        return MacStatsPolicy.memoryUsed(internal: UInt64(vm.internal_page_count), purgeable: UInt64(vm.purgeable_count),
                                         wired: UInt64(vm.wire_count), compressed: UInt64(vm.compressor_page_count),
                                         pageSize: UInt64(vm_kernel_page_size))
    }

    /// NET_RT_IFLIST2: each interface's 64-bit counters (getifaddrs' are 32-bit and wrap at 4 GB).
    private func network() -> (in: UInt64, out: UInt64)? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else { return nil }
        var total: (in: UInt64, out: UInt64) = (0, 0)
        var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE) + 1)
        buffer.withUnsafeBytes { raw in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let length = Int(header.ifm_msglen)
                guard length > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    let m = raw.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    if if_indextoname(UInt32(m.ifm_index), &name) != nil,
                       MacStatsPolicy.countsInterface(name: String(cString: name), type: m.ifm_data.ifi_type) {
                        total.in &+= m.ifm_data.ifi_ibytes
                        total.out &+= m.ifm_data.ifi_obytes
                    }
                }
                offset += length
            }
        }
        return total
    }

    /// Every IOBlockStorageDriver's Statistics, together.
    private func diskBytes() -> (read: UInt64, write: UInt64)? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var total: (read: UInt64, write: UInt64) = (0, 0)
        var any = false
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            guard let stats = IORegistryEntryCreateCFProperty(entry, "Statistics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any] else { continue }
            if let r = (stats["Bytes (Read)"] as? NSNumber)?.uint64Value { total.read &+= r; any = true }
            if let w = (stats["Bytes (Write)"] as? NSNumber)?.uint64Value { total.write &+= w; any = true }
        }
        return any ? total : nil
    }

    private func battery() -> Battery? {
        let info = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        let sources = IOPSCopyPowerSourcesList(info).takeRetainedValue() as [CFTypeRef]
        for source in sources {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
            return Battery(level: min(Double(current) / Double(max), 1), charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                           onPower: providing != kIOPMBatteryPowerKey,
                           toEmpty: d[kIOPSTimeToEmptyKey] as? Int, toFull: d[kIOPSTimeToFullChargeKey] as? Int)
        }
        return nil
    }

    /// AppleSmartBattery's PowerTelemetryData `SystemLoad`: what the whole Mac draws, mW.
    private func systemLoad() -> Int64? {
        guard smartBattery != 0,
              let t = IORegistryEntryCreateCFProperty(smartBattery, "PowerTelemetryData" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any],
              let load = (t["SystemLoad"] as? NSNumber)?.int64Value else { return nil }
        return load
    }
}
