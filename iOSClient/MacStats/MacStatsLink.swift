import Foundation
import Network
import StreamProtocol

/// One `oriel-stats/1` link to a saved Mac (docs/mac-stats-plan.md): its nearby row first, then its
/// saved addresses in the dial's order, one at a time, TLS as every connection to a Mac is (DeviceTLS:
/// this device's certificate, the Mac's key pinned). The first that answers gets one MacStatsRequest,
/// then the Mac's reports come until either side closes. Never a session: the Mac streams nothing
/// for it and sees no device connected.
///
/// Threading: its own queue; `onEvent` runs on the main queue.
final class MacStatsLink {
    enum Target {
        /// A Bonjour row (the network, Direct) at the home door.
        case row(NWEndpoint, peerToPeer: Bool, way: String?)
        /// A saved address at the remote door.
        case address(RemoteDialPolicy.Candidate)
    }

    enum Event {
        /// The link is up, by this way ("Wi‑Fi", "Tailscale").
        case up(way: String?)
        case report(MacStatsReport)
        case ended(Ended)
    }

    enum Ended: Equatable {
        /// No address answered.
        case unreachable
        /// The Mac answered but offers no stats link: an older Oriel (-9838).
        case older
        /// The Mac said why it closed (kind 22).
        case goodbye(String)
        /// The link closed after it was up.
        case closed
    }

    /// Each target gets this long to answer.
    static let attemptTimeout = 6.0
    /// The client's TLS status when the server offers no application protocol the client asked for.
    static let noALPN: Int32 = -9838

    private let targets: [Target]
    private let pin: Data
    private let identity: RemoteIdentity
    /// A widget's look (MacStatsRequest.glance): one report wanted, no watching.
    private let glance: Bool
    private let onEvent: (Event) -> Void
    private let queue = DispatchQueue(label: "sill.stats.link", qos: .userInitiated)
    // On `queue`.
    private var next = 0
    private var current: NWConnection?
    private var timeout: DispatchWorkItem?
    private var finished = false
    private var up = false
    private var sawOlder = false

    init(targets: [Target], pin: Data, identity: RemoteIdentity, glance: Bool = false, onEvent: @escaping (Event) -> Void) {
        self.targets = targets
        self.pin = pin
        self.identity = identity
        self.glance = glance
        self.onEvent = onEvent
    }

    func start() { queue.async { self.tryNext() } }

    /// Ends it; no more events. Any thread.
    func cancel() {
        queue.async {
            self.finished = true
            self.endCurrent()
        }
    }

    // MARK: On `queue`

    private func emit(_ e: Event) {
        let onEvent = self.onEvent
        DispatchQueue.main.async { onEvent(e) }
    }

    private func finish(_ why: Ended) {
        guard !finished else { return }
        finished = true
        endCurrent()
        emit(.ended(why))
    }

    private func tryNext() {
        guard !finished else { return }
        endCurrent()
        guard next < targets.count else { return finish(sawOlder ? .older : .unreachable) }
        let target = targets[next]
        next += 1
        let c: NWConnection
        let way: String?
        switch target {
        case .row(let endpoint, let p2p, let w):
            c = NWConnection(to: endpoint, using: DeviceTLS.home(identity: identity, alpn: RemoteTLS.statsALPN, pin: pin, peerToPeer: p2p,
                                                                 queue: queue, connectTimeout: RemoteTLS.dialTimeout))
            way = w
        case .address(let candidate):
            guard candidate.port > 0, let port = NWEndpoint.Port(rawValue: UInt16(clamping: candidate.port)) else { return tryNext() }
            let tls = DeviceTLS.options(identity: identity, alpn: RemoteTLS.statsALPN, pin: pin, queue: queue)
            c = NWConnection(host: NWEndpoint.Host(candidate.host), port: port, using: RemoteTLS.parameters(tls: tls, dialing: true))
            way = RemoteDialPolicy.routeWord(candidate, usedTunnel: false)
        }
        current = c
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c, c === self.current, !self.finished else { return }
            switch state {
            case .ready:
                self.timeout?.cancel()
                self.up = true
                let tunnel = c.currentPath?.usesInterfaceType(.other) ?? false
                var word = way
                if case .address(let candidate) = target { word = RemoteDialPolicy.routeWord(candidate, usedTunnel: tunnel) }
                self.emit(.up(way: word))
                self.send(c)
                self.readHeader(c)
            case .waiting(let e), .failed(let e):
                if self.up { return self.finish(.closed) }
                if RemoteTLS.status(of: e) == Self.noALPN { self.sawOlder = true }
                self.tryNext()
            case .cancelled:
                if self.up { self.finish(.closed) }
            default:
                break
            }
        }
        let t = DispatchWorkItem { [weak self, weak c] in
            guard let self, let c, c === self.current, !self.up else { return }
            self.tryNext()
        }
        timeout = t
        queue.asyncAfter(deadline: .now() + Self.attemptTimeout, execute: t)
        c.start(queue: queue)
    }

    private func endCurrent() {
        timeout?.cancel()
        timeout = nil
        current?.stateUpdateHandler = nil
        current?.cancel()
        current = nil
    }

    private func send(_ c: NWConnection) {
        let m = StreamMessage(kind: .macStats, timestamp: Date().timeIntervalSince1970, isKeyframe: false,
                              payload: Wire.encode(MacStatsRequest(glance: glance ? true : nil)))
        c.send(content: m.serialized(), completion: .contentProcessed { _ in })
    }

    private func readHeader(_ c: NWConnection) {
        c.receive(minimumIncompleteLength: StreamMessage.headerLength, maximumLength: StreamMessage.headerLength) { [weak self, weak c] data, _, done, _ in
            guard let self, let c, c === self.current, !self.finished else { return }
            guard let data, let h = StreamMessage.parseHeader(data), h.payloadLength <= StreamMessage.maxOtherHostPayload else {
                return self.finish(.closed)
            }
            guard h.payloadLength > 0 else { return done ? self.finish(.closed) : self.readHeader(c) }
            c.receive(minimumIncompleteLength: h.payloadLength, maximumLength: h.payloadLength) { [weak self, weak c] payload, _, _, _ in
                guard let self, let c, c === self.current, !self.finished else { return }
                guard let payload else { return self.finish(.closed) }
                switch h.kind {
                case .macStats:
                    if let r = Wire.decode(MacStatsReport.self, from: payload) { self.emit(.report(r)) }
                case .goodbye:
                    return self.finish(.goodbye(Wire.decode(Goodbye.self, from: payload)?.reason ?? ""))
                default:
                    break
                }
                self.readHeader(c)
            }
        }
    }
}
