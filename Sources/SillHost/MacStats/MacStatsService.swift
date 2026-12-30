import Foundation
import Network
import ServiceManagement
import SillAwakeXPC
import StreamProtocol

/// The Mac's stats for its devices (kind 57; docs/mac-stats-plan.md): a sample every 2 s while Oriel
/// runs, the last 30 minutes kept, and the `oriel-stats/1` links the doors hand over (Door.admitStats).
/// A link sends one MacStatsRequest; it gets the history, then each new sample. Every sample asks each
/// link's `admitted` again (DoorPolicy.atReady from the trust as it is then) and closes one no longer
/// admitted. No link is a session: nothing here touches the catalog, the stream or what follows
/// sessions.
///
/// Power: the battery's telemetry where there is one (every Apple silicon laptop); else SillAwake, the
/// launch daemon (root, for powermetrics), registered once a device watches, asked each sample while
/// one does and every 30 s otherwise (MacStatsPolicy).
///
/// Threading: everything runs on `queue`. Connections are started on the network queue by the doors,
/// so their callbacks hop here; sends go straight to the connection (NWConnection is thread-safe).
final class MacStatsService: @unchecked Sendable {
    private let queue = DispatchQueue(label: "sill.stats", qos: .utility)
    private let sampler = MacStatsSampler()
    private var timer: DispatchSourceTimer?
    private var history: [MacStatsSample] = []
    private var last: MacStatsSampler.Reading?
    private var disk: (total: Int64, free: Int64)?
    private var diskReadAt: Double = 0
    private var battery: MacStatsSampler.Battery?
    private var anyWatts = false

    // The disk's parts (MacDiskUsage): measured on `scanQueue`, kept here.
    private let scanQueue = DispatchQueue(label: "sill.stats.disk", qos: .background)
    private var diskScan: MacDiskUsage.Scan?
    private var diskScanAt: Double?
    private var scanning = false

    private struct Link {
        let connection: NWConnection
        let who: String
        let away: Bool
        let admitted: () -> Bool
        var subscribed = false
        /// A widget's look (MacStatsRequest.glance): not someone watching.
        var glance = false
    }
    private var links: [ObjectIdentifier: Link] = [:]

    // Power.
    private let telemetry: Bool
    private let bundled: Bool
    private var helper: KeepAwakePolicy.Helper = .notRegistered
    private var helperReadAt: Double = -.infinity
    private var daemon: NSXPCConnection?
    private var daemonWaiting = false
    private var daemonAskedAt: Double?
    private var daemonWatts: (watts: Double?, at: Double)?
    /// The daemon answered without a reading (an older one without `power`, powermetrics failing).
    private var daemonFailed = false

    /// The daemon in this app's bundle, as HostKeepAwake.bundled reads it (that one is the main actor's).
    private static var bundledDaemon: Bool {
        FileManager.default.fileExists(atPath: Bundle.main.bundleURL
            .appendingPathComponent("Contents/Library/LaunchDaemons/\(SillAwakeService.plist)").path)
    }

    init() {
        telemetry = sampler.hasTelemetry
        bundled = !telemetry && Self.bundledDaemon
        queue.async { self.start() }
    }

    // MARK: Links

    /// A link a door admitted (on the network queue): it waits for its request.
    func serve(_ c: NWConnection, who: String, away: Bool, admitted: @escaping () -> Bool) {
        queue.async { [self] in
            guard self.links.count < MacStatsPolicy.maxLinks else {
                StreamServer.closeWithGoodbye(Goodbye(reason: Goodbye.busy), on: c, queue: self.queue)
                return
            }
            let id = ObjectIdentifier(c)
            self.links[id] = Link(connection: c, who: who, away: away, admitted: admitted)
            c.stateUpdateHandler = { [weak self] state in
                switch state {
                case .failed, .cancelled: self?.queue.async { self?.drop(id, c) }
                default: break
                }
            }
            // No request within the doors' admission deadline: closed.
            self.queue.asyncAfter(deadline: .now() + Door.admissionDeadline) {
                if let l = self.links[id], !l.subscribed { self.drop(id, c) }
            }
            self.readRequest(id, c)
        }
    }

    private func readRequest(_ id: ObjectIdentifier, _ c: NWConnection) {
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self] data, _, done, _ in
            guard let self else { return }
            self.queue.async { [self] in
                guard let data, let h = StreamMessage.parseHeader(data),
                      h.payloadLength <= StreamMessage.maxPairingPayload else { self.drop(id, c); return }
                guard h.payloadLength > 0 else {
                    if done { self.drop(id, c) } else { self.readRequest(id, c) }
                    return
                }
                c.receive(minimumIncompleteLength: h.payloadLength, maximumLength: h.payloadLength) { [weak self] payload, _, _, _ in
                    guard let self else { return }
                    self.queue.async {
                        guard let payload else { self.drop(id, c); return }
                        // Anything but the request is skipped (a later device may say more).
                        if h.kind == .macStats, let request = Wire.decode(MacStatsRequest.self, from: payload) {
                            self.subscribe(id, c, glance: request.glance == true)
                        }
                        self.readRequest(id, c)
                    }
                }
            }
        }
    }

    private func subscribe(_ id: ObjectIdentifier, _ c: NWConnection, glance: Bool) {
        guard var link = links[id], !link.subscribed else { return }
        link.subscribed = true
        link.glance = glance
        links[id] = link
        send(report(samples: history), to: c)
        // A widget's look: the history and nothing else; the device closes it.
        if glance { return print("Stats: \(link.who) glanced\(link.away ? " from away" : "").") }
        print("Stats: \(link.who) watching\(link.away ? " from away" : "").")
        // A Mac that needs the daemon for its power registers it now (macOS asks in Login Items).
        readHelper(force: true)
        if MacStatsPolicy.register(telemetry: telemetry, bundled: bundled, watched: true, helper: helper) { registerHelper() }
    }

    private func drop(_ id: ObjectIdentifier, _ c: NWConnection) {
        c.stateUpdateHandler = nil
        c.cancel()
        guard let link = links.removeValue(forKey: id) else { return }
        if link.subscribed, !link.glance { print("Stats: \(link.who) stopped watching.") }
    }

    private func send(_ report: MacStatsReport, to c: NWConnection) {
        let message = StreamMessage(kind: .macStats, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                                    payload: Wire.encode(report)).serialized()
        c.send(content: message, completion: .contentProcessed { _ in })
    }

    /// A device watches: a subscribed link that is not a widget's glance.
    private var watched: Bool { links.values.contains { $0.subscribed && !$0.glance } }

    // MARK: Sampling

    private func start() {
        last = sampler.read()
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + MacStatsPolicy.every, repeating: MacStatsPolicy.every, leeway: .milliseconds(250))
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func tick() {
        let now = sampler.read()
        let seconds = now.time - (last?.time ?? now.time)
        if now.time - diskReadAt >= 60 || disk == nil {
            disk = sampler.diskSpace()
            diskReadAt = now.time
        }
        scanDiskIfDue(now.time)
        battery = now.battery
        var sample = MacStatsSample(t: now.time,
                                    cpu: now.ticks.flatMap { MacStatsPolicy.cpu(last?.ticks, $0) },
                                    mem: now.memUsed,
                                    netIn: now.netIn.flatMap { MacStatsPolicy.rate(last?.netIn, $0, seconds: seconds) },
                                    netOut: now.netOut.flatMap { MacStatsPolicy.rate(last?.netOut, $0, seconds: seconds) },
                                    read: now.diskRead.flatMap { MacStatsPolicy.rate(last?.diskRead, $0, seconds: seconds) },
                                    write: now.diskWrite.flatMap { MacStatsPolicy.rate(last?.diskWrite, $0, seconds: seconds) },
                                    batt: now.battery?.level, charging: now.battery?.charging)
        last = now
        switch power {
        case .wholeMac:
            sample.watts = MacStatsPolicy.watts(milliwatts: now.systemLoad)
        case .daemon:
            if let d = daemonWatts { sample.watts = MacStatsPolicy.freshDaemonWatts(d.watts, age: now.time - d.at) }
            askDaemonIfDue(now.time)
        case .none:
            readHelper(force: false)
        }
        if sample.watts != nil { anyWatts = true }
        history = MacStatsPolicy.appending(sample, to: history)

        for (id, link) in links {
            guard link.admitted() else {
                print("Stats: \(link.who) is no longer let in; closing their stats.")
                drop(id, link.connection)
                continue
            }
            if link.subscribed { send(report(samples: [sample]), to: link.connection) }
        }
    }

    private func report(samples: [MacStatsSample]) -> MacStatsReport {
        let p = power
        var problem: String?
        if case .none(let why) = p, !telemetry { problem = why }
        if case .daemon = p, daemonFailed { problem = MacStatsReport.unavailable }
        return MacStatsReport(every: MacStatsPolicy.every, memTotal: Int64(clamping: ProcessInfo.processInfo.physicalMemory),
                              diskTotal: disk?.total, diskFree: disk?.free, battery: battery != nil,
                              onPower: battery?.onPower ?? true,
                              minutesLeft: battery.flatMap { MacStatsPolicy.minutesLeft(onPower: $0.onPower, charging: $0.charging,
                                                                                        toEmpty: $0.toEmpty, toFull: $0.toFull) },
                              power: MacStatsPolicy.powerWord(p, any: anyWatts), powerProblem: problem,
                              diskParts: diskScan.flatMap { s in disk.map {
                                  MacStatsPolicy.diskParts(measured: s.measured, macOS: s.macOS, used: $0.total - $0.free) } },
                              diskAccess: diskScan?.fullDisk, samples: samples)
    }

    // MARK: The disk's parts

    /// Starts a scan when MacStatsPolicy.diskScanDue says so: on the background queue, its answer
    /// kept here and sent with the next sample.
    private func scanDiskIfDue(_ now: Double) {
        let watched = self.watched
        // Reading Full Disk Access is one failed open; only while someone watches.
        guard watched, !scanning else { return }
        let fullDisk = MacDiskUsage.fullDiskAccess()
        guard MacStatsPolicy.diskScanDue(watched: watched, scanning: scanning, lastAt: diskScanAt, now: now,
                                         fullDisk: fullDisk, lastFullDisk: diskScan?.fullDisk) else { return }
        scanning = true
        let started = Date()
        scanQueue.async { [weak self] in
            let scan = MacDiskUsage.scan(fullDisk: fullDisk)
            let seconds = Date().timeIntervalSince(started)
            self?.queue.async {
                guard let self else { return }
                self.scanning = false
                self.diskScan = scan
                self.diskScanAt = Date().timeIntervalSince1970
                print(String(format: "Stats: measured the disk in %.0f s%@.", seconds,
                             fullDisk ? "" : " (no Full Disk Access: Applications and Developer only)"))
            }
        }
    }

    // MARK: Power through the daemon

    private var power: MacStatsPolicy.Power {
        MacStatsPolicy.power(telemetry: telemetry, bundled: bundled, helper: helper)
    }

    /// The daemon's registration, read at most every 10 s unless `force`d. Only where power needs it.
    private func readHelper(force: Bool) {
        guard !telemetry, bundled else { return }
        let now = Date().timeIntervalSince1970
        guard force || now - helperReadAt >= 10 else { return }
        helperReadAt = now
        switch SMAppService.daemon(plistName: SillAwakeService.plist).status {
        case .enabled: helper = .enabled
        case .requiresApproval: helper = .requiresApproval
        case .notFound: helper = helper == .unavailable ? .unavailable : .notFound
        case .notRegistered: helper = helper == .unavailable ? .unavailable : .notRegistered
        @unknown default: helper = .unavailable
        }
    }

    private func registerHelper() {
        do {
            try SMAppService.daemon(plistName: SillAwakeService.plist).register()
            print("Stats: Oriel's helper registered for this Mac's power; macOS asks for it in Login Items.")
        } catch {
            print("Stats: Oriel's helper could not be registered: \(error.localizedDescription)")
        }
        readHelper(force: true)
        if helper == .notRegistered || helper == .notFound { helper = .unavailable }
    }

    private func askDaemonIfDue(_ now: Double) {
        let since = daemonAskedAt.map { now - $0 }
        guard MacStatsPolicy.askDaemon(watched: watched, sinceLast: since, waiting: daemonWaiting) else { return }
        daemonAskedAt = now
        daemonWaiting = true
        if daemon == nil {
            let c = NSXPCConnection(machServiceName: SillAwakeService.name, options: .privileged)
            c.remoteObjectInterface = NSXPCInterface(with: SillAwakeXPC.self)
            c.setCodeSigningRequirement(SillAwakeService.helperRequirement)
            let lost: @Sendable () -> Void = { [weak self] in self?.queue.async { self?.daemon = nil; self?.daemonWaiting = false } }
            c.interruptionHandler = lost
            c.invalidationHandler = lost
            c.resume()
            daemon = c
        }
        let proxy = daemon?.remoteObjectProxyWithErrorHandler { [weak self] error in
            self?.queue.async {
                guard let self else { return }
                if !self.daemonFailed { print("Stats: Oriel's helper did not answer for power: \(error.localizedDescription)") }
                self.daemonFailed = true
                self.daemonWaiting = false
            }
        } as? SillAwakeXPC
        proxy?.power { [weak self] mw, error in
            self?.queue.async {
                guard let self else { return }
                self.daemonWaiting = false
                if let error, !self.daemonFailed { print("Stats: \(error)") }
                self.daemonFailed = mw < 0
                self.daemonWatts = (mw < 0 ? nil : mw / 1000, Date().timeIntervalSince1970)
            }
        }
    }
}
