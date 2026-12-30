import Darwin
import Foundation
import StreamProtocol

/// What fills the startup disk, by kind, as System Settings › General › Storage shows it
/// (docs/mac-stats-plan.md): the folders MacStatsPolicy.diskRoots names, each file's allocated size
/// added up, and the System volume's size from `diskutil apfs list`. Slow (a scan walks every file of
/// those folders, a minute or more with Xcode's simulators), so MacStatsService runs it on its own
/// background queue and keeps the answer for half an hour.
package enum MacDiskUsage {
    /// Oriel has Full Disk Access: it can open the TCC database, which only that allows. Asks nothing:
    /// without it the open fails with EPERM and macOS shows no alert.
    package static func fullDiskAccess() -> Bool {
        let fd = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard fd >= 0 else { return false }
        close(fd)
        return true
    }

    /// One scan: each kind's bytes, and the macOS volume's.
    package struct Scan {
        package var measured: [String: Int64]
        package var macOS: Int64?
        package var fullDisk: Bool
    }

    /// Measures what `fullDisk` allows. Never touches a folder macOS guards without Full Disk Access.
    package static func scan(fullDisk: Bool) -> Scan {
        let home = NSHomeDirectory()
        let roots = MacStatsPolicy.diskRoots(home: home, fullDisk: fullDisk)
        let resolved = roots.map { URL(fileURLWithPath: $0.path).resolvingSymlinksInPath().path }
        var measured: [String: Int64] = [:]
        for root in MacStatsPolicy.distinct(roots, resolved: resolved) {
            measured[root.kind, default: 0] += allocated(root.path)
        }
        return Scan(measured: measured, macOS: systemVolume(), fullDisk: fullDisk)
    }

    /// Every regular file's allocated size under `path`, packages and hidden files included, links
    /// not followed. A folder it cannot read is skipped.
    private static func allocated(_ path: String) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey]
        guard let e = FileManager.default.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: keys,
                                                     options: [], errorHandler: { _, _ in true }) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    /// The System volume's used bytes, in the APFS container that holds one: macOS itself.
    private static func systemVolume() -> Int64? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        p.arguments = ["apfs", "list", "-plist"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let containers = plist["Containers"] as? [[String: Any]] else { return nil }
        for c in containers {
            for v in c["Volumes"] as? [[String: Any]] ?? [] {
                if (v["Roles"] as? [String])?.contains("System") == true, let used = v["CapacityInUse"] as? NSNumber {
                    return used.int64Value
                }
            }
        }
        return nil
    }
}
