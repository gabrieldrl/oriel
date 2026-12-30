import Foundation
import StreamProtocol

/// What the stats screen shows of what the Mac sent (docs/mac-stats-plan.md): pure, so it is checked
/// on its own (Tests/checks/mac-stats). MacStatsModel keeps the samples, MacStatsScreen draws them.
enum MacStatsDisplay {
    /// The ranges the graphs show, minutes.
    static let ranges = [5, 30]
    /// Samples kept on the device: as many as the Mac keeps.
    static let keep = 900

    /// The samples with a report's added: a report of more than one is a history, the Mac's whole
    /// record (after a dial), and replaces what was here; one sample is added if it is newer than the
    /// last. At most `keep`.
    static func merge(_ samples: [MacStatsSample], with report: [MacStatsSample]) -> [MacStatsSample] {
        var out: [MacStatsSample]
        if report.count > 1 {
            out = report
        } else if let s = report.first, s.t > (samples.last?.t ?? -.infinity) {
            out = samples + [s]
        } else {
            out = samples
        }
        if out.count > keep { out.removeFirst(out.count - keep) }
        return out
    }

    /// Where a graph's right edge is, on the Mac's clock, `since` seconds after the newest sample
    /// (at `last`) arrived: one interval behind it, gliding up to it over the next interval and held
    /// there if the next is late. Samples a steady `every` apart make the edge move steadily, each new
    /// one already drawn past the edge before the edge reaches it: the graphs scroll with no jump, an
    /// interval behind the Mac. Never ahead of the newest sample, never moving back with `since`.
    static func scrollEnd(last: Double, since: Double, every: Double) -> Double {
        last - every + min(max(since, 0), every)
    }

    /// A graph's samples for `minutes` ending at `end`: those inside, the one before (so the line
    /// comes in from the left edge) and every one after (the next drawn past the right edge).
    static func scrolling(_ samples: [MacStatsSample], minutes: Int, end: Double) -> [MacStatsSample] {
        let from = end - Double(minutes) * 60
        guard let first = samples.lastIndex(where: { $0.t < from }) else { return samples }
        return Array(samples[first...])
    }

    /// The samples within the last `minutes` of the newest one: the Mac's clock, never this device's.
    static func window(_ samples: [MacStatsSample], minutes: Int) -> [MacStatsSample] {
        guard let last = samples.last?.t else { return [] }
        let from = last - Double(minutes) * 60
        return samples.filter { $0.t >= from }
    }

    // MARK: Words

    /// "23%"; "–" for none.
    static func percent(_ x: Double?) -> String {
        guard let x, x.isFinite else { return "–" }
        return "\(Int((min(max(x, 0), 1) * 100).rounded()))%"
    }

    /// "19.9 GB", "412 GB", "1.2 TB": decimal units as the Finder counts them, one decimal under 100
    /// (none when it is .0), none from 100.
    static func bytes(_ n: Int64) -> String {
        let units = ["bytes", "KB", "MB", "GB", "TB", "PB"]
        var v = Double(max(n, 0)), i = 0
        // 999.6 GB rounds to 1 TB, not 1000 GB.
        while v >= 999.5, i < units.count - 1 { v /= 1000; i += 1 }
        if i == 0 { return "\(Int(v)) bytes" }
        if v >= 99.95 { return "\(Int(v.rounded())) \(units[i])" }
        let one = (v * 10).rounded() / 10
        return (one == one.rounded() ? "\(Int(one))" : String(format: "%.1f", one)) + " " + units[i]
    }

    /// "1.2 MB/s"; "–" for none.
    static func rate(_ x: Double?) -> String {
        guard let x, x.isFinite else { return "–" }
        if x < 1000 { return "\(Int(max(x, 0).rounded())) B/s" }
        return bytes(Int64(x)) + "/s"
    }

    /// "37 W", "4.2 W" under 10; "–" for none.
    static func watts(_ x: Double?) -> String {
        guard let x, x.isFinite, x >= 0 else { return "–" }
        return x < 10 ? String(format: "%.1f W", x) : "\(Int(x.rounded())) W"
    }

    /// "1 h 12 min", "45 min".
    static func duration(minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// The battery's line: "Charging · 1 h 12 min to full", "On battery · 3 h left", "On power",
    /// "Charging".
    static func batteryLine(_ report: MacStatsReport?, charging: Bool?) -> String {
        let onPower = report?.onPower ?? true
        let charge = charging ?? false
        let left = report?.minutesLeft.map(duration(minutes:))
        if charge { return left.map { "Charging · \($0) to full" } ?? "Charging" }
        if !onPower { return left.map { "On battery · \($0) left" } ?? "On battery" }
        return "On power"
    }

    /// Under the power reading: whose draw it is, or why there is none.
    static func powerLine(_ report: MacStatsReport?, mac: String) -> String? {
        switch report?.powerProblem {
        case MacStatsReport.approval?: return "Allow Oriel in Login Items on \(mac) to see its power draw."
        case MacStatsReport.unavailable?: return "This copy of Oriel on \(mac) can’t read its power draw."
        default: break
        }
        switch report?.power {
        case MacStatsReport.wholeMac?: return "Whole Mac"
        case MacStatsReport.chip?: return "Chip: CPU, GPU and Neural Engine"
        default: return nil
        }
    }


    /// "18.2 of 36 GB" style: used of total.
    static func memoryLine(used: Int64?, total: Int64?) -> String? {
        guard let used, let total, total > 0 else { return nil }
        return "\(bytes(used)) of \(bytes(total))"
    }

    /// The disk bar's parts, in the order System Settings lists them, each with its share of the
    /// disk: the Mac's parts that have any size, then Other for the used space they leave (nil when
    /// the Mac sent none: the bar is then used and free alone). Never more than the used space.
    struct DiskSegment: Equatable {
        /// A MacStatsDiskPart word, or `other`.
        let kind: String
        let bytes: Int64
        let share: Double
    }
    static let otherKind = "other"
    static let diskOrder = [MacStatsDiskPart.apps, MacStatsDiskPart.documents, MacStatsDiskPart.photos, MacStatsDiskPart.media,
                            MacStatsDiskPart.icloud, MacStatsDiskPart.developer, MacStatsDiskPart.macOS, MacStatsDiskPart.systemData]

    static func diskSegments(parts: [MacStatsDiskPart]?, total: Int64?, free: Int64?) -> [DiskSegment] {
        guard let total, let free, total > 0 else { return [] }
        let used = max(total - free, 0)
        guard let parts, !parts.isEmpty else {
            return [DiskSegment(kind: otherKind, bytes: used, share: Double(used) / Double(total))]
        }
        // A later kind is left out here, so its bytes fall into Other below.
        var known: [String: Int64] = [:]
        for p in parts where p.bytes > 0 && diskOrder.contains(p.kind) { known[p.kind, default: 0] += p.bytes }
        var out: [DiskSegment] = []
        var left = used
        for kind in diskOrder {
            guard let b = known[kind], left > 0 else { continue }
            let take = min(b, left)
            out.append(DiskSegment(kind: kind, bytes: take, share: Double(take) / Double(total)))
            left -= take
        }
        // What the parts don't cover: Other.
        if left > 0 { out.append(DiskSegment(kind: otherKind, bytes: left, share: Double(left) / Double(total))) }
        return out
    }

    /// A disk part's name as System Settings words it.
    static func diskName(_ kind: String) -> String {
        switch kind {
        case MacStatsDiskPart.apps: return "Applications"
        case MacStatsDiskPart.documents: return "Documents"
        case MacStatsDiskPart.photos: return "Photos"
        case MacStatsDiskPart.media: return "Music & Movies"
        case MacStatsDiskPart.icloud: return "iCloud Drive"
        case MacStatsDiskPart.developer: return "Developer"
        case MacStatsDiskPart.macOS: return "macOS"
        case MacStatsDiskPart.systemData: return "System Data"
        default: return "Other"
        }
    }

    /// Under the disk's bar while the Mac lacks Full Disk Access: those kinds are in System Data.
    static func diskAccessLine(_ report: MacStatsReport?, mac: String) -> String? {
        report?.diskAccess == false
            ? "Allow Full Disk Access for Oriel on \(mac) to see Documents, Photos and iCloud Drive." : nil
    }

    /// "582.7 GB of 995 GB used".
    static func diskUsedLine(free: Int64?, total: Int64?) -> String? {
        guard let free, let total, total > 0 else { return nil }
        return "\(bytes(max(total - free, 0))) of \(bytes(total)) used"
    }

    /// The share used, 0…1.
    static func share(_ used: Int64?, of total: Int64?) -> Double? {
        guard let used, let total, total > 0 else { return nil }
        return min(max(Double(used) / Double(total), 0), 1)
    }

    /// The newest reading of `value` in `samples`, skipping samples that lack it.
    static func latest<T>(_ samples: [MacStatsSample], _ value: (MacStatsSample) -> T?) -> T? {
        for s in samples.reversed() { if let v = value(s) { return v } }
        return nil
    }
}
