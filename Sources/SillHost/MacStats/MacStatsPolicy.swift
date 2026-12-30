import Foundation
import StreamProtocol

/// The Mac's stats' rules (kind 57; docs/mac-stats-plan.md): pure, so they are checked on their own
/// (Tests/checks/mac-stats). MacStatsSampler reads, MacStatsService does what these say.
///
/// 1. A rate needs two readings of a counter, the later no smaller: a counter that went back (an
///    interface that came and went, a disk ejected) is a reset, and gives no rate rather than a huge one.
/// 2. Memory used is Activity Monitor's: app memory (internal less purgeable), wired and compressed.
/// 3. The history is the last `keep` samples, `every` seconds apart: 30 minutes.
/// 4. Power: the whole Mac's from its battery's telemetry where it has one, needing no root; else the
///    chip's through Oriel's daemon (root, for powermetrics), asked each sample while a device watches
///    and every `idleDaemonEvery` seconds otherwise, and registered only once a device watches.
package enum MacStatsPolicy {
    /// Seconds between samples.
    package static let every: Double = 2
    /// Samples kept: 30 minutes.
    package static let keep = 900
    /// While no device watches, the daemon's power is read this often (powermetrics costs a little).
    package static let idleDaemonEvery: Double = 30
    /// Stats links at once, for all devices and both doors.
    package static let maxLinks = 16

    /// Per second, from two readings `seconds` apart; nil without an earlier one, for no time passed,
    /// or for a counter that went back.
    package static func rate(_ before: UInt64?, _ now: UInt64, seconds: Double) -> Double? {
        guard let before, seconds > 0, now >= before else { return nil }
        return Double(now - before) / seconds
    }

    /// The processor's ticks, all cores together (host_statistics HOST_CPU_LOAD_INFO).
    package struct Ticks: Equatable, Sendable {
        package var user: UInt64
        package var system: UInt64
        package var idle: UInt64
        package var nice: UInt64
        package init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
            self.user = user; self.system = system; self.idle = idle; self.nice = nice
        }
    }

    /// The share of ticks busy since `before`, 0…1; nil without an earlier reading, when no tick
    /// passed, or when any count went back.
    package static func cpu(_ before: Ticks?, _ now: Ticks) -> Double? {
        guard let b = before, now.user >= b.user, now.system >= b.system, now.idle >= b.idle, now.nice >= b.nice else { return nil }
        let busy = (now.user - b.user) + (now.system - b.system) + (now.nice - b.nice)
        let total = busy + (now.idle - b.idle)
        guard total > 0 else { return nil }
        return min(max(Double(busy) / Double(total), 0), 1)
    }

    /// Activity Monitor's Memory Used, in bytes, from host_statistics64's page counts.
    package static func memoryUsed(internal pages: UInt64, purgeable: UInt64, wired: UInt64, compressed: UInt64, pageSize: UInt64) -> Int64 {
        let app = pages > purgeable ? pages - purgeable : 0
        return Int64(clamping: (app + wired + compressed) &* pageSize)
    }

    /// The history with `sample` added: the last `keep`.
    package static func appending(_ sample: MacStatsSample, to history: [MacStatsSample], keep: Int = keep) -> [MacStatsSample] {
        var h = history
        h.append(sample)
        if h.count > keep { h.removeFirst(h.count - keep) }
        return h
    }

    /// Whether an interface's traffic counts: Ethernet-type ones (Wi-Fi, Ethernet, AWDL, an iPhone's
    /// USB network), never loopback, and never a tunnel, whose traffic its carrier counts already.
    package static func countsInterface(name: String, type: UInt8) -> Bool {
        type == 6 /* IFT_ETHER */ && !name.hasPrefix("lo")
    }

    /// Minutes left as the device shows them: to full while charging, to empty on battery, none on the
    /// adapter with the battery full, or while macOS works it out (a negative count).
    package static func minutesLeft(onPower: Bool, charging: Bool, toEmpty: Int?, toFull: Int?) -> Int? {
        let m = charging ? toFull : (onPower ? nil : toEmpty)
        guard let m, m >= 0 else { return nil }
        return m
    }

    /// Watts from milliwatts; nil for a reading of nothing.
    package static func watts(milliwatts: Int64?) -> Double? {
        guard let mw = milliwatts, mw > 0 else { return nil }
        return Double(mw) / 1000
    }

    /// Where the power reading comes from.
    package enum Power: Equatable {
        /// The battery's telemetry: the whole Mac.
        case wholeMac
        /// The daemon's powermetrics: the chip.
        case daemon
        /// None, and why: `MacStatsReport.approval` or `unavailable`.
        case none(String)
    }

    /// `telemetry`: the battery reports the Mac's load. `bundled`: this app carries the daemon.
    package static func power(telemetry: Bool, bundled: Bool, helper: KeepAwakePolicy.Helper) -> Power {
        if telemetry { return .wholeMac }
        guard bundled else { return .none(MacStatsReport.unavailable) }
        switch helper {
        case .enabled: return .daemon
        case .requiresApproval, .notRegistered, .notFound: return .none(MacStatsReport.approval)
        case .unavailable: return .none(MacStatsReport.unavailable)
        }
    }

    /// Whether to register the daemon now: only for a reading that needs it, once a device watches.
    package static func register(telemetry: Bool, bundled: Bool, watched: Bool, helper: KeepAwakePolicy.Helper) -> Bool {
        !telemetry && bundled && watched && (helper == .notRegistered || helper == .notFound)
    }

    /// Whether to ask the daemon for power this sample: each one while a device watches, else every
    /// `idleDaemonEvery` seconds, and never while an answer is still awaited.
    package static func askDaemon(watched: Bool, sinceLast: Double?, waiting: Bool) -> Bool {
        guard !waiting else { return false }
        guard let sinceLast else { return true }
        return watched || sinceLast >= idleDaemonEvery - 0.5
    }

    /// The report's `power`: what the samples measure, nil when none has a reading.
    package static func powerWord(_ power: Power, any: Bool) -> String? {
        guard any else { return nil }
        switch power {
        case .wholeMac: return MacStatsReport.wholeMac
        case .daemon: return MacStatsReport.chip
        case .none: return nil
        }
    }

    /// A daemon's reading is put on the sample it was asked for only while fresh: at most two samples old.
    package static func freshDaemonWatts(_ watts: Double?, age: Double) -> Double? {
        age <= 2 * every + 0.5 ? watts : nil
    }
    // MARK: The disk's parts

    /// How often the disk's parts are measured again while a device watches, seconds: a scan walks
    /// every file of the folders, so it runs at background priority, never while no one watches.
    package static let diskScanEvery: Double = 30 * 60

    /// A scan is due: someone watches, none runs, and the last one is older than `diskScanEvery` (or
    /// there was none), or Full Disk Access changed since it (a grant shows the rest at once).
    package static func diskScanDue(watched: Bool, scanning: Bool, lastAt: Double?, now: Double,
                                    fullDisk: Bool, lastFullDisk: Bool?) -> Bool {
        guard watched, !scanning else { return false }
        guard let lastAt else { return true }
        return fullDisk != lastFullDisk || now - lastAt >= diskScanEvery
    }

    /// The folders measured for each kind, `home` the user's: Applications and Developer always;
    /// Documents, Photos, Music & Movies and iCloud Drive only with Full Disk Access, since reading
    /// them without it has macOS ask the person, folder by folder, in the middle of a scan. iCloud
    /// Drive comes before Documents, so Desktop & Documents in iCloud count once, as iCloud Drive
    /// (`distinct`).
    package static func diskRoots(home: String, fullDisk: Bool) -> [(kind: String, path: String)] {
        var roots: [(String, String)] = [(MacStatsDiskPart.apps, "/Applications"), (MacStatsDiskPart.apps, home + "/Applications"),
                                         (MacStatsDiskPart.developer, home + "/Library/Developer")]
        if fullDisk {
            roots += [(MacStatsDiskPart.icloud, home + "/Library/Mobile Documents"),
                      (MacStatsDiskPart.photos, home + "/Pictures"),
                      (MacStatsDiskPart.media, home + "/Music"), (MacStatsDiskPart.media, home + "/Movies"),
                      (MacStatsDiskPart.documents, home + "/Documents"), (MacStatsDiskPart.documents, home + "/Desktop"),
                      (MacStatsDiskPart.documents, home + "/Downloads")]
        }
        return roots.map { (kind: $0.0, path: $0.1) }
    }

    /// The roots with their links followed (`resolved`), leaving out one that is, or is inside, a
    /// root kept before it: each file counted once, as the first kind that holds it.
    package static func distinct(_ roots: [(kind: String, path: String)], resolved: [String]) -> [(kind: String, path: String)] {
        var kept: [(kind: String, path: String)] = []
        for (i, r) in roots.enumerated() {
            let p = resolved[i]
            let inside = kept.contains { k in p == k.path || p.hasPrefix(k.path.hasSuffix("/") ? k.path : k.path + "/") }
            if !inside { kept.append((r.kind, p)) }
        }
        return kept
    }

    /// The parts sent: each measured kind with any size, macOS (the System volume), then System Data
    /// for the rest of what is used, as System Settings counts it. Never more than `used` in all:
    /// clones and files shared by two kinds can measure more, so each part is cut to what is left.
    package static func diskParts(measured: [String: Int64], macOS: Int64?, used: Int64) -> [MacStatsDiskPart] {
        var left = max(used, 0)
        var out: [MacStatsDiskPart] = []
        let order = [MacStatsDiskPart.apps, MacStatsDiskPart.documents, MacStatsDiskPart.photos, MacStatsDiskPart.media,
                     MacStatsDiskPart.icloud, MacStatsDiskPart.developer]
        var sizes = order.map { ($0, measured[$0] ?? 0) }
        sizes.append((MacStatsDiskPart.macOS, macOS ?? 0))
        for (kind, bytes) in sizes where bytes > 0 && left > 0 {
            let take = min(bytes, left)
            out.append(MacStatsDiskPart(kind: kind, bytes: take))
            left -= take
        }
        if left > 0 { out.append(MacStatsDiskPart(kind: MacStatsDiskPart.systemData, bytes: left)) }
        return out
    }
}
