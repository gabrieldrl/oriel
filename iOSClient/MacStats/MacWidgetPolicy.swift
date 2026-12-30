import Foundation
import StreamProtocol

/// A reading a widget can show (docs/mac-widgets-plan.md). The Stats widget takes any; the Graph
/// widget those with a history (`graphs`).
enum MacWidgetStat: String, CaseIterable, Codable, Sendable {
    case cpu, memory, power, battery, network, disk

    /// The Graph widget's choices: the disk has no history worth a graph.
    static let graphs: [MacWidgetStat] = [.cpu, .memory, .power, .network, .battery]

    var title: String {
        switch self {
        case .cpu: return "CPU"
        case .memory: return "Memory"
        case .power: return "Power"
        case .battery: return "Battery"
        case .network: return "Network"
        case .disk: return "Disk"
        }
    }

    var symbol: String {
        switch self {
        case .cpu: return "cpu"
        case .memory: return "memorychip"
        case .power: return "bolt.fill"
        case .battery: return "battery.75percent"
        case .network: return "network"
        case .disk: return "internaldrive"
        }
    }
}

/// The widgets' rules, pure (Tests/checks/mac-stats): when to fetch again, when widgets of one Mac
/// share a fetch, which readings a widget shows, each reading's words, a graph's lines and its top,
/// and what a widget says when it has nothing new.
enum MacWidgetPolicy {
    /// After a fetch, the next in this long: WidgetKit allows a widget a few dozen reloads a day.
    static let refreshEvery: TimeInterval = 15 * 60
    /// After a failed one (the Mac out of reach, this device locked): sooner.
    static let retryEvery: TimeInterval = 5 * 60
    /// Widgets of one Mac reloading together share a fetch: a snapshot this young is used as it is.
    static let shareFor: TimeInterval = 60
    /// A snapshot older than this is shown dimmed, with its age.
    static let staleAfter: TimeInterval = 20 * 60
    /// The graphs' window, as the stats screen's longer one.
    static let graphMinutes = 30
    /// The Stats widget's readings: one small, up to four medium.
    static let smallCount = 1
    static let mediumCount = 4

    static func nextRefresh(after now: Date, fetched: Bool) -> Date {
        now.addingTimeInterval(fetched ? refreshEvery : retryEvery)
    }

    /// Whether a snapshot taken at `at` serves a reload now without a fetch: younger than `shareFor`,
    /// and never one from this device's future (a clock set back).
    static func reuse(snapshotAt at: Date?, now: Date) -> Bool {
        guard let at else { return false }
        let age = now.timeIntervalSince(at)
        return age >= 0 && age < shareFor
    }

    static func stale(snapshotAt at: Date, now: Date) -> Bool { now.timeIntervalSince(at) >= staleAfter }

    /// The readings a Stats widget shows, in the order chosen: none twice, at most `limit`, and CPU
    /// when none is chosen.
    static func pick(_ chosen: [MacWidgetStat?], limit: Int) -> [MacWidgetStat] {
        var out: [MacWidgetStat] = []
        for case let s? in chosen where !out.contains(s) && out.count < limit { out.append(s) }
        return out.isEmpty ? [.cpu] : out
    }

    // MARK: A reading's words

    struct Reading: Equatable {
        /// "23%", "18 W", "↓ 1.2 MB/s".
        let value: String
        /// The line under it: "21 of 48 GB", "↑ 12 KB/s", "Charging"; nil for none.
        let detail: String?
        /// How full, 0…1, for a gauge; nil where there is no whole (power, the network).
        let fraction: Double?
    }

    static func reading(_ stat: MacWidgetStat, report: MacStatsReport?, samples: [MacStatsSample]) -> Reading {
        let s = samples
        switch stat {
        case .cpu:
            let cpu = MacStatsDisplay.latest(s) { $0.cpu }
            return Reading(value: MacStatsDisplay.percent(cpu), detail: "All cores", fraction: cpu.map { min(max($0, 0), 1) })
        case .memory:
            let used = MacStatsDisplay.latest(s) { $0.mem }
            let share = MacStatsDisplay.share(used, of: report?.memTotal)
            return Reading(value: MacStatsDisplay.percent(share), detail: MacStatsDisplay.memoryLine(used: used, total: report?.memTotal),
                           fraction: share)
        case .power:
            let w = MacStatsDisplay.latest(s) { $0.watts }
            let detail: String?
            switch (report?.powerProblem, report?.power) {
            case (MacStatsReport.approval?, _): detail = "Allow in Login Items"
            case (MacStatsReport.unavailable?, _): detail = "Not available"
            case (_, MacStatsReport.wholeMac?): detail = "Whole Mac"
            case (_, MacStatsReport.chip?): detail = "Chip"
            default: detail = nil
            }
            return Reading(value: MacStatsDisplay.watts(w), detail: detail, fraction: nil)
        case .battery:
            guard report?.battery != false else { return Reading(value: "–", detail: "No battery", fraction: nil) }
            let level = MacStatsDisplay.latest(s) { $0.batt }
            let charging = MacStatsDisplay.latest(s) { $0.charging }
            return Reading(value: MacStatsDisplay.percent(level), detail: MacStatsDisplay.batteryLine(report, charging: charging),
                           fraction: level.map { min(max($0, 0), 1) })
        case .network:
            let down = MacStatsDisplay.latest(s) { $0.netIn }, up = MacStatsDisplay.latest(s) { $0.netOut }
            return Reading(value: "↓ " + MacStatsDisplay.rate(down), detail: "↑ " + MacStatsDisplay.rate(up), fraction: nil)
        case .disk:
            guard let total = report?.diskTotal, let free = report?.diskFree, total > 0 else {
                return Reading(value: "–", detail: nil, fraction: nil)
            }
            let used = MacStatsDisplay.share(max(total - free, 0), of: total)
            return Reading(value: MacStatsDisplay.percent(used), detail: "\(MacStatsDisplay.bytes(free)) free", fraction: used)
        }
    }

    // MARK: A graph

    /// A graph's lines, each a list of (time, value): one, or download then upload for the network.
    /// Memory and the battery as shares (0…1), the rest as the Mac reads them.
    static func lines(_ stat: MacWidgetStat, samples: [MacStatsSample], memTotal: Int64?) -> [[(t: Double, v: Double)]] {
        func line(_ value: (MacStatsSample) -> Double?) -> [(t: Double, v: Double)] {
            samples.compactMap { s in value(s).map { (s.t, $0) } }
        }
        switch stat {
        case .cpu: return [line { $0.cpu }]
        case .memory: return [line { MacStatsDisplay.share($0.mem, of: memTotal) }]
        case .power: return [line { $0.watts }]
        case .battery: return [line { $0.batt }]
        case .network: return [line { $0.netIn }, line { $0.netOut }]
        case .disk: return []
        }
    }

    /// A graph's top: the whole for a share; for power, steps of 10 W above the highest (as the
    /// stats screen's); for the network, 1, 2 or 5 of a power of ten above it, 100 KB/s at least.
    static func top(_ stat: MacWidgetStat, high: Double) -> Double {
        switch stat {
        case .cpu, .memory, .battery, .disk: return 1
        case .power: return max((high * 1.15 / 10).rounded(.up) * 10, 10)
        case .network: return niceTop(high * 1.1, floor: 100_000)
        }
    }

    /// The smallest 1, 2 or 5 times a power of ten at or above `x`, and never below `floor`.
    static func niceTop(_ x: Double, floor: Double) -> Double {
        guard x.isFinite, x > floor else { return floor }
        let p = pow(10, (log10(x)).rounded(.down))
        for m in [1.0, 2, 5, 10] where m * p >= x * (1 - 1e-12) { return m * p }
        return 10 * p
    }

    // MARK: Nothing new

    enum Problem: Equatable {
        /// No Mac paired on this device.
        case noMac
        /// This device's key is unreadable while it is locked.
        case locked
        /// No address answered.
        case offline
        /// The Mac's Oriel has no stats.
        case older
        /// This device has no key: pair again.
        case noKey
        /// The Mac said why it closed.
        case closed
    }

    /// The widget's line for a problem: under the readings it last had, or alone.
    static func words(_ p: Problem, mac: String) -> String {
        switch p {
        case .noMac: return "Open Oriel to pair with a Mac."
        case .locked: return "Unlock to update."
        case .offline: return "Can’t reach \(mac)."
        case .older: return "Update Oriel on \(mac)."
        case .noKey: return "Pair with \(mac) again."
        case .closed: return "\(mac) closed the connection."
        }
    }
}
