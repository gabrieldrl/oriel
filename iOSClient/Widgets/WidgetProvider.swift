import Foundation
import WidgetKit
import StreamProtocol

/// A Mac's stats as a widget last fetched them: when, by which way, and the Mac's report with its
/// whole history (the first report of an `oriel-stats/1` link carries the last 30 minutes).
struct MacSnapshot: Codable {
    let at: Date
    let way: String?
    let report: MacStatsReport
}

/// What a widget draws: the Mac, what it last had, and why it has nothing newer.
struct MacEntry: TimelineEntry {
    let date: Date
    let macID: String?
    let mac: String
    let snapshot: MacSnapshot?
    let problem: MacWidgetPolicy.Problem?
    let stats: [MacWidgetStat]
    var minutes: Int = MacWidgetPolicy.graphMinutes

    var stale: Bool { snapshot.map { MacWidgetPolicy.stale(snapshotAt: $0.at, now: date) } ?? false }
}

struct GraphProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MacEntry { MacEntry.sample([.cpu]) }

    func snapshot(for intent: GraphIntent, in context: Context) async -> MacEntry {
        if context.isPreview, WidgetMacs.saved().isEmpty { return MacEntry.sample([intent.reading.stat], minutes: intent.range.minutes) }
        return await MacEntries.entry(mac: intent.mac, stats: [intent.reading.stat], minutes: intent.range.minutes, fetch: !context.isPreview).entry
    }

    func timeline(for intent: GraphIntent, in context: Context) async -> Timeline<MacEntry> {
        let (entry, fetched) = await MacEntries.entry(mac: intent.mac, stats: [intent.reading.stat], minutes: intent.range.minutes, fetch: true)
        return Timeline(entries: [entry], policy: .after(MacWidgetPolicy.nextRefresh(after: Date(), fetched: fetched)))
    }
}

struct StatsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MacEntry { MacEntry.sample([.cpu, .memory, .power, .battery]) }

    func snapshot(for intent: StatsIntent, in context: Context) async -> MacEntry {
        let stats = intent.chosen(context.family)
        if context.isPreview, WidgetMacs.saved().isEmpty { return MacEntry.sample(stats) }
        return await MacEntries.entry(mac: intent.mac, stats: stats, minutes: MacWidgetPolicy.graphMinutes, fetch: !context.isPreview).entry
    }

    func timeline(for intent: StatsIntent, in context: Context) async -> Timeline<MacEntry> {
        let (entry, fetched) = await MacEntries.entry(mac: intent.mac, stats: intent.chosen(context.family),
                                                       minutes: MacWidgetPolicy.graphMinutes, fetch: true)
        return Timeline(entries: [entry], policy: .after(MacWidgetPolicy.nextRefresh(after: Date(), fetched: fetched)))
    }
}

/// A widget's entry: the chosen Mac (the one used last when none is), its snapshot fetched now unless
/// one from the last minute serves (widgets of one Mac reloading together), and kept for the next.
enum MacEntries {
    static func entry(mac chosen: String?, stats: [MacWidgetStat], minutes: Int, fetch: Bool) async -> (entry: MacEntry, fetched: Bool) {
        let now = Date()
        let saved = WidgetMacs.saved()
        guard let mac = saved.first(where: { $0.macID == chosen }) ?? saved.first else {
            return (MacEntry(date: now, macID: nil, mac: "Mac", snapshot: nil, problem: .noMac, stats: stats, minutes: minutes), false)
        }
        let name = SavedMacs.displayNames(saved)[mac.macID] ?? mac.name
        let cached = SnapshotStore.read(mac.macID)
        func make(_ s: MacSnapshot?, _ p: MacWidgetPolicy.Problem?) -> MacEntry {
            MacEntry(date: now, macID: mac.macID, mac: name, snapshot: s, problem: p, stats: stats, minutes: minutes)
        }
        if !fetch || MacWidgetPolicy.reuse(snapshotAt: cached?.at, now: now) { return (make(cached, nil), cached != nil) }
        switch await Fetches.shared.fetch(mac) {
        case .success(let s):
            SnapshotStore.write(s, macID: mac.macID)
            return (make(s, nil), true)
        case .failure(let p):
            return (make(cached, p.problem), false)
        }
    }
}

/// One fetch per Mac at a time in this process: widgets of one Mac reloading together wait for it.
actor Fetches {
    static let shared = Fetches()
    private var running: [String: Task<Result<MacSnapshot, FetchProblem>, Never>] = [:]

    func fetch(_ mac: SavedMac) async -> Result<MacSnapshot, FetchProblem> {
        if let t = running[mac.macID] { return await t.value }
        let t = Task { await MacGlance.fetch(mac) }
        running[mac.macID] = t
        let r = await t.value
        running[mac.macID] = nil
        return r
    }
}

struct FetchProblem: Error {
    let problem: MacWidgetPolicy.Problem
}

/// One `oriel-stats/1` glance at a saved Mac (MacStatsLink with `glance`): its saved addresses in the
/// dial's order, the first report, then closed. A widget has no Bonjour rows; a Mac on this network
/// answers at its LAN address, one away at its VPN address.
enum MacGlance {
    /// The whole fetch, every address: WidgetKit gives a reload a little time, not much.
    static let deadline: Duration = .seconds(20)

    static func fetch(_ mac: SavedMac) async -> Result<MacSnapshot, FetchProblem> {
        guard let pin = mac.fingerprintData else { return .failure(FetchProblem(problem: .noKey)) }
        guard let identity = DeviceIdentity.existing() else {
            return .failure(FetchProblem(problem: DeviceIdentity.knownMissing() ? .noKey : .locked))
        }
        let candidates = RemoteDialPolicy.order(mac.allAddresses, remotePort: mac.remotePort, lastWorked: mac.lastWorked,
                                                localIPv4: RemoteDialPolicy.localIPv4Networks())
        guard !candidates.isEmpty else { return .failure(FetchProblem(problem: .offline)) }
        return await withCheckedContinuation { (done: CheckedContinuation<Result<MacSnapshot, FetchProblem>, Never>) in
            let once = Once(done)
            var way: String?
            var link: MacStatsLink?
            link = MacStatsLink(targets: candidates.map { .address($0) }, pin: pin, identity: identity, glance: true) { event in
                switch event {
                case .up(let w):
                    way = w
                case .report(let r):
                    link?.cancel()
                    link = nil
                    once.resume(.success(MacSnapshot(at: Date(), way: way, report: r)))
                case .ended(let why):
                    link = nil
                    switch why {
                    case .older: once.resume(.failure(FetchProblem(problem: .older)))
                    case .goodbye: once.resume(.failure(FetchProblem(problem: .closed)))
                    case .unreachable, .closed: once.resume(.failure(FetchProblem(problem: .offline)))
                    }
                }
            }
            link?.start()
            Task {
                try? await Task.sleep(for: deadline)
                DispatchQueue.main.async {
                    link?.cancel()
                    link = nil
                    once.resume(.failure(FetchProblem(problem: .offline)))
                }
            }
        }
    }

    /// A continuation resumed once, whichever comes first. Main queue.
    private final class Once {
        private var continuation: CheckedContinuation<Result<MacSnapshot, FetchProblem>, Never>?
        init(_ c: CheckedContinuation<Result<MacSnapshot, FetchProblem>, Never>) { continuation = c }
        func resume(_ r: Result<MacSnapshot, FetchProblem>) {
            continuation?.resume(returning: r)
            continuation = nil
        }
    }
}

/// The last snapshot of each Mac, in this extension's caches: what a widget shows when a fetch fails.
enum SnapshotStore {
    private static func url(_ macID: String) -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("stats-\(macID).json")
    }

    static func read(_ macID: String) -> MacSnapshot? {
        guard let url = url(macID), let data = try? Data(contentsOf: url) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return try? d.decode(MacSnapshot.self, from: data)
    }

    static func write(_ s: MacSnapshot, macID: String) {
        guard let url = url(macID) else { return }
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        try? e.encode(s).write(to: url, options: .atomic)
    }
}

// MARK: - A made-up Mac, for the widget gallery

extension MacEntry {
    /// The gallery's look before any Mac is paired: a MacBook Pro at work.
    static func sample(_ stats: [MacWidgetStat], minutes: Int = MacWidgetPolicy.graphMinutes) -> MacEntry {
        let now = Date().timeIntervalSince1970
        var samples: [MacStatsSample] = []
        for i in 0..<900 {
            let x = Double(i)
            let burst = (i % 150) < 20 ? 1.0 : 0.0
            let wave = (sin(x * 0.31) + sin(x * 0.84 + 1)) * 0.5
            let cpu = min(max(0.14 + 0.07 * wave + 0.5 * burst, 0.02), 1)
            samples.append(MacStatsSample(t: now - Double(899 - i) * 2, cpu: cpu, mem: Int64(21e9 + 2e9 * sin(x / 90) + 3e9 * burst),
                                          netIn: (i % 220) < 30 ? 24e6 : 60e3 + 30e3 * wave, netOut: 20e3 + 2e6 * burst,
                                          read: 2e5, write: 1e5, batt: min(0.42 + x / 900 * 0.4, 1), charging: true,
                                          watts: 10 + 5 * wave + 36 * cpu))
        }
        let report = MacStatsReport(every: 2, memTotal: 48_000_000_000, diskTotal: 994_662_584_320, diskFree: 412_000_000_000,
                                    battery: true, onPower: true, minutesLeft: 72, power: MacStatsReport.wholeMac, samples: samples)
        return MacEntry(date: Date(), macID: nil, mac: "MacBook Pro", snapshot: MacSnapshot(at: Date(), way: "Wi‑Fi", report: report),
                        problem: nil, stats: stats, minutes: minutes)
    }
}
