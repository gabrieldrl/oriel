import Foundation

/// The Mac's stats (kind 57; docs/mac-stats-plan.md): CPU, memory, disk, network, battery and power,
/// now and over the last 30 minutes, for the device's stats screen. Only on an `oriel-stats/1` link
/// (RemoteTLS.statsALPN), never inside a session, so watching them streams nothing and the Mac sees no
/// session.
///
/// - The device sends one `MacStatsRequest` (`{"v":1}`) as the link opens.
/// - The host answers with a `MacStatsReport` holding its whole history, then one every `every`
///   seconds holding the new sample. Each report carries the Mac's totals and its now in full, so a
///   device needs only the latest for those.
///
/// HostSettings.swift's rules apply: JSON, every field optional, fields added later optional, strings
/// for anything a later generation might extend.
public struct MacStatsRequest: Codable, Hashable, Sendable {
    public var v: Int
    /// A widget's look (docs/mac-widgets-plan.md): the device reads the first report and closes. It
    /// counts as no one watching: it starts no disk scan and asks nothing of Oriel's daemon. Absent
    /// from the app's request, which stays `{"v":1}`.
    public var glance: Bool?

    public init(v: Int = MacStatsReport.generation, glance: Bool? = nil) {
        self.v = v
        self.glance = glance
    }
}

public struct MacStatsReport: Codable, Hashable, Sendable {
    /// Seconds between samples.
    public var every: Double?
    /// Bytes of memory in all.
    public var memTotal: Int64?
    /// The startup volume's size and its free space (what macOS can make free for important use).
    public var diskTotal: Int64?
    public var diskFree: Int64?
    /// The Mac has a battery.
    public var battery: Bool?
    /// The Mac runs on its power adapter.
    public var onPower: Bool?
    /// Minutes until the battery is empty (on battery) or full (charging); nil while macOS works it out.
    public var minutesLeft: Int?
    /// What `MacStatsSample.watts` measures: `MacStatsReport.wholeMac` or `chip`; nil when no sample has any.
    public var power: String?
    /// Why there is no power reading although there could be: `approval` (Login Items) or `unavailable`.
    public var powerProblem: String?
    /// The startup disk's used space by kind, as System Settings › General › Storage shows it; nil
    /// until the Mac has measured it. What the parts leave of the used space is the device's "Other".
    public var diskParts: [MacStatsDiskPart]?
    /// False while Oriel lacks Full Disk Access, so Documents, Photos, Music & Movies and iCloud Drive
    /// are not measured (they are in System Data): the device says how to allow it. Nil until a scan.
    public var diskAccess: Bool?
    /// Oldest first.
    public var samples: [MacStatsSample]

    public init(every: Double? = nil, memTotal: Int64? = nil, diskTotal: Int64? = nil, diskFree: Int64? = nil,
                battery: Bool? = nil, onPower: Bool? = nil, minutesLeft: Int? = nil, power: String? = nil,
                powerProblem: String? = nil, diskParts: [MacStatsDiskPart]? = nil, diskAccess: Bool? = nil, samples: [MacStatsSample] = []) {
        self.every = every; self.memTotal = memTotal; self.diskTotal = diskTotal; self.diskFree = diskFree
        self.battery = battery; self.onPower = onPower; self.minutesLeft = minutesLeft; self.power = power
        self.powerProblem = powerProblem; self.diskParts = diskParts; self.diskAccess = diskAccess
        self.samples = samples
    }

    /// This generation (`WindowList.stats`, `MacStatsRequest.v`).
    public static let generation = 1
    /// `power`: the whole Mac's draw, from its battery's telemetry.
    public static let wholeMac = "mac"
    /// `power`: the chip's (CPU, GPU, Neural Engine), from powermetrics through Oriel's daemon.
    public static let chip = "chip"
    /// `powerProblem`: macOS waits for the user to allow Oriel's helper in Login Items.
    public static let approval = "approval"
    /// `powerProblem`: this copy of Oriel can't read it (no helper in its bundle, or the helper failed).
    public static let unavailable = "unavailable"
}

/// One kind of the startup disk's used space: `kind` one of MacStatsDiskPart's words (a later word
/// is shown as Other), `bytes` its size.
public struct MacStatsDiskPart: Codable, Hashable, Sendable {
    public var kind: String
    public var bytes: Int64

    public init(kind: String, bytes: Int64) { self.kind = kind; self.bytes = bytes }

    public static let apps = "apps"
    public static let documents = "documents"
    public static let photos = "photos"
    public static let media = "media"
    public static let icloud = "icloud"
    public static let developer = "developer"
    public static let macOS = "macos"
    public static let systemData = "system"
}

/// One moment of the Mac's. Each reading is nil when it could not be taken (the first sample has no
/// rates: they need two).
public struct MacStatsSample: Codable, Hashable, Sendable {
    /// Seconds since 1970, the Mac's clock.
    public var t: Double
    /// All cores busy, 0…1.
    public var cpu: Double?
    /// Bytes of memory used, as Activity Monitor's Memory Used counts it.
    public var mem: Int64?
    /// Network bytes per second, in and out.
    public var netIn: Double?
    public var netOut: Double?
    /// Disk bytes per second, read and written.
    public var read: Double?
    public var write: Double?
    /// The battery's charge, 0…1.
    public var batt: Double?
    public var charging: Bool?
    /// Power drawn, watts (`MacStatsReport.power` says of what).
    public var watts: Double?

    public init(t: Double, cpu: Double? = nil, mem: Int64? = nil, netIn: Double? = nil, netOut: Double? = nil,
                read: Double? = nil, write: Double? = nil, batt: Double? = nil, charging: Bool? = nil, watts: Double? = nil) {
        self.t = t; self.cpu = cpu; self.mem = mem; self.netIn = netIn; self.netOut = netOut
        self.read = read; self.write = write; self.batt = batt; self.charging = charging; self.watts = watts
    }

    enum CodingKeys: String, CodingKey {
        case t, cpu, mem, read, write, batt, charging, watts
        case netIn = "in"
        case netOut = "out"
    }
}
