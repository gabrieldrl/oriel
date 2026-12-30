import Foundation
import Network
import StreamProtocol

/// One Mac's stats while its screen shows (docs/mac-stats-plan.md): the link (MacStatsLink), dialled
/// again 5 s after it ends while the screen shows, and what it heard. Main thread.
@MainActor
final class MacStatsModel: ObservableObject {
    enum State: Equatable {
        case connecting
        /// Up, by this way ("Wi‑Fi", "Tailscale").
        case live(String?)
        /// No address answered; dialling again.
        case offline
        /// The Mac's Oriel has no stats.
        case older
        /// The Mac closed it, with its words.
        case closed(String)
        /// Nothing to dial: a Mac this device isn't paired with, or no identity yet.
        case unpaired
    }

    @Published private(set) var state: State = .connecting
    /// The latest report: the Mac's totals and its now.
    @Published private(set) var report: MacStatsReport?
    @Published private(set) var samples: [MacStatsSample] = []
    /// When the newest sample came, on this device's clock: the graphs scroll from it
    /// (MacStatsDisplay.scrollEnd).
    private(set) var arrived = Date()

    let macID: String
    private weak var client: StreamClient?
    private var link: MacStatsLink?
    private var redial: Task<Void, Never>?
    private var running = false
    #if DEBUG
    /// `-SillStatsDemo`: a made-up Mac, no link (`MacStatsModel.demo`).
    fileprivate var demo: DemoCase?
    fileprivate var demoTask: Task<Void, Never>?
    #endif

    static let redialAfter: Duration = .seconds(5)

    init(client: StreamClient?, macID: String) {
        self.client = client
        self.macID = macID
    }

    /// The Mac's name as this device calls it.
    var macName: String {
        #if DEBUG
        if let demo { return demo.name }
        #endif
        return client?.displayName(macID) ?? "Mac"
    }

    func start() {
        guard !running else { return }
        running = true
        #if DEBUG
        if demo != nil { return startDemo() }
        #endif
        dial()
    }

    func stop() {
        running = false
        redial?.cancel()
        redial = nil
        link?.cancel()
        link = nil
        #if DEBUG
        demoTask?.cancel()
        demoTask = nil
        #endif
    }

    private func dial() {
        guard running, let client else { return }
        // Connected to this Mac, and its window list says it has none: no dial can get them.
        if client.connected(to: macID), client.sessionListed, (client.hostStats ?? 0) < MacStatsReport.generation {
            state = .older
            return
        }
        guard let mac = client.savedMac(macID), let pin = mac.fingerprintData, let identity = DeviceIdentity.existing() else {
            state = .unpaired
            return
        }
        var targets: [MacStatsLink.Target] = []
        for row in client.macs where row.savedID == macID && row.route != .remote {
            if let endpoint = row.endpoint {
                targets.append(.row(endpoint, peerToPeer: row.route == .direct, way: row.word))
            }
        }
        targets += client.routes(macID).map { .address($0) }
        // A redial keeps saying what it last knew ("Offline") until it hears otherwise.
        switch state {
        case .offline, .live: break
        default: state = .connecting
        }
        let l = MacStatsLink(targets: targets, pin: pin, identity: identity) { [weak self] event in
            self?.heard(event)
        }
        link?.cancel()
        link = l
        l.start()
    }

    private func heard(_ event: MacStatsLink.Event) {
        guard running else { return }
        switch event {
        case .up(let way):
            state = .live(way)
        case .report(let r):
            report = r
            samples = MacStatsDisplay.merge(samples, with: r.samples)
            arrived = Date()
        case .ended(let why):
            link = nil
            switch why {
            case .older: state = .older; return
            case .goodbye(let reason): state = .closed(Self.words(reason, mac: client?.displayName(macID) ?? "the Mac"))
            case .unreachable: state = .offline
            case .closed: state = .connecting
            }
            redial?.cancel()
            redial = Task { [weak self] in
                try? await Task.sleep(for: Self.redialAfter)
                guard !Task.isCancelled else { return }
                self?.dial()
            }
        }
    }

    private static func words(_ reason: String, mac: String) -> String {
        switch reason {
        case Goodbye.remoteOff: return "Remote Access is off on \(mac)."
        case Goodbye.busy: return "\(mac) is busy. Trying again…"
        default: return "\(mac) closed the connection."
        }
    }
}

#if DEBUG
// MARK: - The demo (DEBUG only)

/// `-SillStatsDemo full|sheet` with `-SillStatsCase <case>`: the stats screen on a made-up Mac, a
/// 30-minute history at once and a new sample every 2 s, so its look can be worked on in a simulator
/// with no Mac and no pairing (ContentView's MacStatsDemo).
enum DemoCase: String {
    /// A MacBook Pro on its adapter, charging: the whole Mac's power.
    case laptop
    /// A Mac mini: no battery, the chip's power through the daemon, no Full Disk Access.
    case desktop
    /// A Mac mini waiting for Login Items: no power.
    case approval
    /// No answer yet, then offline: no samples.
    case offline
    /// An older Oriel on the Mac.
    case older

    var name: String { self == .laptop ? "Gabriel’s MacBook Pro" : "Mac mini" }
    var battery: Bool { self == .laptop }
}

extension MacStatsModel {
    static func demo(_ c: DemoCase) -> MacStatsModel {
        let m = MacStatsModel(client: nil, macID: "demo")
        m.demo = c
        return m
    }

    fileprivate func startDemo() {
        guard let c = demo else { return }
        switch c {
        case .offline: state = .offline; return
        case .older: state = .older; return
        default: break
        }
        state = .live("Wi‑Fi")
        let now = Date().timeIntervalSince1970
        let every = 2.0
        var history: [MacStatsSample] = []
        for i in 0..<900 { history.append(Self.demoSample(c, t: now - Double(899 - i) * every, i: i)) }
        report = demoReport(c, samples: history)
        samples = history
        arrived = Date()
        demoTask = Task { [weak self] in
            var i = 900
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(every))
                guard let self, !Task.isCancelled else { return }
                let s = Self.demoSample(c, t: Date().timeIntervalSince1970, i: i)
                i += 1
                self.report = self.demoReport(c, samples: [s])
                self.samples = MacStatsDisplay.merge(self.samples, with: [s])
                self.arrived = Date()
            }
        }
    }

    private func demoReport(_ c: DemoCase, samples: [MacStatsSample]) -> MacStatsReport {
        MacStatsReport(every: 2, memTotal: c.battery ? 48_000_000_000 : 24_000_000_000,
                       diskTotal: 994_662_584_320, diskFree: 412_000_000_000, battery: c.battery, onPower: true,
                       minutesLeft: c.battery ? 72 : nil,
                       power: c == .approval ? nil : (c.battery ? MacStatsReport.wholeMac : MacStatsReport.chip),
                       powerProblem: c == .approval ? MacStatsReport.approval : nil,
                       diskParts: c != .laptop ? [.init(kind: MacStatsDiskPart.apps, bytes: 38_200_000_000),
                                                  .init(kind: MacStatsDiskPart.developer, bytes: 21_000_000_000),
                                                  .init(kind: MacStatsDiskPart.macOS, bytes: 14_900_000_000),
                                                  .init(kind: MacStatsDiskPart.systemData, bytes: 508_600_000_000)] :
                                  [.init(kind: MacStatsDiskPart.apps, bytes: 61_800_000_000),
                                   .init(kind: MacStatsDiskPart.documents, bytes: 142_300_000_000),
                                   .init(kind: MacStatsDiskPart.photos, bytes: 88_100_000_000),
                                   .init(kind: MacStatsDiskPart.media, bytes: 19_600_000_000),
                                   .init(kind: MacStatsDiskPart.developer, bytes: 74_400_000_000),
                                   .init(kind: MacStatsDiskPart.macOS, bytes: 14_900_000_000),
                                   .init(kind: MacStatsDiskPart.systemData, bytes: 151_000_000_000)],
                       diskAccess: c == .laptop, samples: samples)
    }

    /// Waves and bursts that look like a Mac at work: a build every few minutes, a download now and then.
    private static func demoSample(_ c: DemoCase, t: Double, i: Int) -> MacStatsSample {
        let x = Double(i)
        let burst = (i % 150) < 20 ? 1.0 : 0.0
        let noise = { (k: Double) in (sin(x * k) + sin(x * k * 2.7 + 1)) * 0.5 }
        let cpu = min(max(0.12 + 0.08 * noise(0.31) + 0.55 * burst, 0.02), 1)
        let mem = Int64((c.battery ? 21e9 : 14e9) + 2e9 * sin(x / 90) + 3e9 * burst)
        let download = (i % 220) < 30 ? 28e6 + 6e6 * noise(0.9) : max(40e3 + 30e3 * noise(1.3), 0)
        let upload = max(15e3 + 12e3 * noise(0.7) + 2e6 * burst, 0)
        let read = max(2e5 + 3e5 * noise(0.5) + 180e6 * burst * (i % 3 == 0 ? 1 : 0.3), 0)
        let write = max(1e5 + 1e5 * noise(0.8) + 60e6 * burst, 0)
        let batt = min(0.42 + x / 900 * 0.4, 1)
        let watts: Double? = c == .approval ? nil : (c.battery ? 9 + 6 * noise(0.2) + 38 * cpu : 4 + 3 * noise(0.2) + 22 * cpu)
        return MacStatsSample(t: t, cpu: cpu, mem: mem, netIn: download, netOut: upload, read: read, write: write,
                              batt: c.battery ? batt : nil, charging: c.battery ? true : nil, watts: watts)
    }
}
#endif
