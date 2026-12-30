import Foundation

// The Mac's stats (docs/mac-stats-plan.md), against Sources/StreamProtocol, the host's MacStatsPolicy
// (with KeepAwakePolicy's Helper) and the device's MacStatsDisplay, compiled into this binary.
var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL (line \(line)): \(what())") }
}
let sorted = JSONEncoder(); sorted.outputFormatting = .sortedKeys
func json<T: Encodable>(_ x: T) -> String { String(decoding: try! sorted.encode(x), as: UTF8.self) }
typealias P = MacStatsPolicy
typealias V = MacStatsDisplay

// MARK: - The wire

check(StreamMessageKind.macStats.rawValue == 57 && StreamMessageKind(rawValue: 57) == .macStats, "kind 57 is the Mac's stats")
check(StreamMessageKind(rawValue: 56) == .keepAwake && StreamMessageKind(rawValue: 58) == nil, "56 is still Extended Use, 58 free")
check(RemoteTLS.statsALPN == "oriel-stats/1", "the link's ALPN")
check(RemoteTLS.serverALPNs.starts(with: ["oriel/1", "oriel-pair/1"]) && RemoteTLS.serverALPNs.contains("oriel-stats/1"),
      "offered beside the floor's two, never in their place: \(RemoteTLS.serverALPNs)")
check(json(MacStatsRequest()) == #"{"v":1}"#, "the request: \(json(MacStatsRequest()))")
let sample = MacStatsSample(t: 100, cpu: 0.25, mem: 8, netIn: 1, netOut: 2, read: 3, write: 4, batt: 0.5, charging: true, watts: 12)
check(json(sample) == #"{"batt":0.5,"charging":true,"cpu":0.25,"in":1,"mem":8,"out":2,"read":3,"t":100,"watts":12,"write":4}"#,
      "a sample's keys: \(json(sample))")
check(json(MacStatsSample(t: 1)) == #"{"t":1}"#, "a sample without readings is its time alone")
let report = MacStatsReport(every: 2, memTotal: 36, power: MacStatsReport.wholeMac, samples: [MacStatsSample(t: 1)])
check(json(report) == #"{"every":2,"memTotal":36,"power":"mac","samples":[{"t":1}]}"#, "a report: \(json(report))")
check(Wire.decode(MacStatsReport.self, from: Data(#"{"samples":[{"t":3,"later":true}],"later":1}"#.utf8))?.samples.first?.t == 3,
      "later fields are skipped")
check(Wire.decode(MacStatsReport.self, from: Data(#"{"power":"wall"}"#.utf8)) == nil, "no samples: not a report")
check(MacStatsReport.wholeMac == "mac" && MacStatsReport.chip == "chip" && MacStatsReport.approval == "approval"
      && MacStatsReport.unavailable == "unavailable" && MacStatsReport.generation == 1, "the words and the generation")
let list = WindowList(macName: "Mac", windows: [], active: .desktop, stats: 1)
check(Wire.decode(WindowList.self, from: Wire.encode(list))?.stats == 1, "the window list says stats 1")
check(Wire.decode(WindowList.self, from: Wire.encode(WindowList(macName: "Mac", windows: [], active: .desktop)))?.stats == nil,
      "an older host's list says nothing")

// MARK: - The Mac's rules

check(P.rate(nil, 100, seconds: 2) == nil, "no earlier reading: no rate")
check(P.rate(100, 300, seconds: 2) == 100, "200 bytes in 2 s: 100/s")
check(P.rate(300, 100, seconds: 2) == nil, "a counter that went back is a reset, no rate")
check(P.rate(100, 100, seconds: 0) == nil, "no time passed: no rate")
check(P.rate(100, 100, seconds: 2) == 0, "nothing moved: 0")

let t0 = P.Ticks(user: 10, system: 10, idle: 80, nice: 0)
check(P.cpu(nil, t0) == nil, "no earlier ticks: no CPU")
check(P.cpu(t0, P.Ticks(user: 20, system: 15, idle: 160, nice: 5)) == 0.2, "20 busy of 100: 20%")
check(P.cpu(t0, t0) == nil, "no tick passed: none")
check(P.cpu(t0, P.Ticks(user: 5, system: 10, idle: 90, nice: 0)) == nil, "a count that went back: none")
check(P.cpu(t0, P.Ticks(user: 110, system: 10, idle: 80, nice: 0)) == 1, "all busy: 100%")

check(P.memoryUsed(internal: 100, purgeable: 20, wired: 30, compressed: 10, pageSize: 16384) == 120 * 16384,
      "app memory (internal less purgeable), wired and compressed")
check(P.memoryUsed(internal: 10, purgeable: 20, wired: 0, compressed: 0, pageSize: 16384) == 0, "more purgeable than internal: no app memory")

var history: [MacStatsSample] = []
for i in 0..<905 { history = P.appending(MacStatsSample(t: Double(i)), to: history) }
check(history.count == 900 && history.first?.t == 5 && history.last?.t == 904, "the last 900 kept, oldest dropped")
check(P.keep == 900 && P.every == 2, "30 minutes at 2 s")

check(P.countsInterface(name: "en0", type: 6), "Wi-Fi counts")
check(P.countsInterface(name: "awdl0", type: 6), "AWDL (Direct Wireless) counts")
check(!P.countsInterface(name: "lo0", type: 24), "loopback never")
check(!P.countsInterface(name: "utun4", type: 1), "a tunnel never: its carrier counts it already")

check(P.minutesLeft(onPower: false, charging: false, toEmpty: 90, toFull: nil) == 90, "on battery: to empty")
check(P.minutesLeft(onPower: true, charging: true, toEmpty: nil, toFull: 40) == 40, "charging: to full")
check(P.minutesLeft(onPower: true, charging: false, toEmpty: 300, toFull: 0) == nil, "on power, full: none")
check(P.minutesLeft(onPower: false, charging: false, toEmpty: -1, toFull: nil) == nil, "still working it out: none")

check(P.watts(milliwatts: 36663) == 36.663, "mW to W")
check(P.watts(milliwatts: 0) == nil && P.watts(milliwatts: nil) == nil, "nothing read: none")

check(P.power(telemetry: true, bundled: false, helper: .notRegistered) == .wholeMac, "a laptop: the whole Mac, no root")
check(P.power(telemetry: false, bundled: true, helper: .enabled) == .daemon, "a desktop with the helper: the chip, through it")
check(P.power(telemetry: false, bundled: true, helper: .requiresApproval) == .none(MacStatsReport.approval), "waiting for Login Items")
check(P.power(telemetry: false, bundled: true, helper: .notRegistered) == .none(MacStatsReport.approval), "not yet registered: it will ask")
check(P.power(telemetry: false, bundled: false, helper: .enabled) == .none(MacStatsReport.unavailable), "no helper in the bundle")
check(P.power(telemetry: false, bundled: true, helper: .unavailable) == .none(MacStatsReport.unavailable), "a helper that can't")

check(P.register(telemetry: false, bundled: true, watched: true, helper: .notRegistered), "a desktop watched: registered")
check(!P.register(telemetry: false, bundled: true, watched: false, helper: .notRegistered), "nobody watching: never registered")
check(!P.register(telemetry: true, bundled: true, watched: true, helper: .notRegistered), "a laptop never needs it")
check(!P.register(telemetry: false, bundled: true, watched: true, helper: .requiresApproval), "registered already: not again")
check(!P.register(telemetry: false, bundled: false, watched: true, helper: .notFound), "nothing to register")

check(P.askDaemon(watched: false, sinceLast: nil, waiting: false), "the first ask goes")
check(P.askDaemon(watched: true, sinceLast: 2, waiting: false), "watched: every sample")
check(!P.askDaemon(watched: false, sinceLast: 10, waiting: false), "not watched: not every sample")
check(P.askDaemon(watched: false, sinceLast: 30, waiting: false), "not watched: every 30 s")
check(!P.askDaemon(watched: true, sinceLast: 60, waiting: true), "never while an answer is awaited")

check(P.powerWord(.wholeMac, any: true) == "mac" && P.powerWord(.daemon, any: true) == "chip", "what the samples measure")
check(P.powerWord(.wholeMac, any: false) == nil && P.powerWord(.none("approval"), any: true) == nil, "nothing measured: no word")
check(P.freshDaemonWatts(5, age: 4) == 5 && P.freshDaemonWatts(5, age: 6) == nil, "a daemon reading at most two samples old")

// MARK: - The device's

let a = MacStatsSample(t: 10), b = MacStatsSample(t: 12), c = MacStatsSample(t: 14)
check(V.merge([], with: [a, b]).map(\.t) == [10, 12], "a history fills an empty screen")
check(V.merge([a], with: [b, c]).map(\.t) == [12, 14], "a history after a redial replaces what was there")
check(V.merge([a, b], with: [c]).map(\.t) == [10, 12, 14], "a new sample is added")
check(V.merge([a, b], with: [b]).map(\.t) == [10, 12], "a sample already here is not added again")
check(V.merge([a, b], with: []).map(\.t) == [10, 12], "a report with no sample changes nothing")
check(V.merge(Array(repeating: a, count: 900), with: [b]).count == 900, "at most 900")

let s = (0...200).map { MacStatsSample(t: Double($0) * 2) }
check(V.window(s, minutes: 5).first?.t == 100 && V.window(s, minutes: 5).last?.t == 400, "5 minutes back from the newest sample")
check(V.window([], minutes: 5).isEmpty, "nothing to show")

check(V.percent(0.234) == "23%" && V.percent(1.2) == "100%" && V.percent(nil) == "–", "percent: \(V.percent(0.234))")
check(V.rate(512) == "512 B/s" && V.rate(nil) == "–", "a small rate in bytes: \(V.rate(512))")
check(V.rate(1_200_000) == "1.2 MB/s", "a rate: \(V.rate(1_200_000))")
check(V.watts(36.663) == "37 W" && V.watts(4.21) == "4.2 W" && V.watts(nil) == "–", "watts: \(V.watts(36.663)), \(V.watts(4.21))")
check(V.duration(minutes: 72) == "1 h 12 min" && V.duration(minutes: 45) == "45 min" && V.duration(minutes: 120) == "2 h", "durations")
check(V.batteryLine(MacStatsReport(onPower: true, minutesLeft: 72), charging: true) == "Charging · 1 h 12 min to full", "charging")
check(V.batteryLine(MacStatsReport(onPower: false, minutesLeft: 180), charging: false) == "On battery · 3 h left", "on battery")
check(V.batteryLine(MacStatsReport(onPower: true), charging: false) == "On power", "on power, full")
check(V.powerLine(MacStatsReport(powerProblem: MacStatsReport.approval), mac: "Mac mini")
      == "Allow Oriel in Login Items on Mac mini to see its power draw.", "waiting for Login Items says where")
check(V.powerLine(MacStatsReport(power: "mac"), mac: "M") == "Whole Mac" && V.powerLine(MacStatsReport(power: "chip"), mac: "M")?.hasPrefix("Chip") == true,
      "whose draw")
check(V.powerLine(MacStatsReport(power: "wall"), mac: "M") == nil, "a later word: nothing said")
check(V.share(9, of: 36) == 0.25 && V.share(9, of: 0) == nil && V.share(nil, of: 36) == nil, "shares")
check(V.latest([MacStatsSample(t: 1, cpu: 0.5), MacStatsSample(t: 2)]) { $0.cpu } == 0.5, "the newest reading skips samples without one")

// The disk's bar: System Settings' order, Other for what the parts leave, never past the used space.
typealias Part = MacStatsDiskPart
let segs = V.diskSegments(parts: [Part(kind: Part.systemData, bytes: 100), Part(kind: Part.apps, bytes: 50),
                                  Part(kind: "wall", bytes: 30), Part(kind: Part.photos, bytes: 0)], total: 1000, free: 700)
check(segs.map(\.kind) == [Part.apps, Part.systemData, V.otherKind], "disk order, empty parts left out: \(segs.map(\.kind))")
check(segs.last?.bytes == 150 && segs.reduce(0) { $0 + $1.bytes } == 300, "a later kind and the rest are Other: \(segs.map(\.bytes))")
check(segs.first?.share == 0.05, "a part's share is of the whole disk")
let over = V.diskSegments(parts: [Part(kind: Part.apps, bytes: 400), Part(kind: Part.documents, bytes: 400)], total: 1000, free: 500)
check(over.map(\.bytes) == [400, 100], "parts past the used space are cut: \(over.map(\.bytes))")
check(V.diskSegments(parts: nil, total: 1000, free: 250).map(\.bytes) == [750], "no parts: used alone")
check(V.diskSegments(parts: [], total: nil, free: 250).isEmpty && V.diskSegments(parts: nil, total: 0, free: 0).isEmpty, "no disk: no bar")
check(V.diskName(Part.systemData) == "System Data" && V.diskName("wall") == "Other", "disk names")
check(V.diskUsedLine(free: 412_000_000_000, total: 994_662_584_320) == "583 GB of 995 GB used", "used line: \(V.diskUsedLine(free: 412_000_000_000, total: 994_662_584_320) ?? "nil")")
check(V.bytes(19_930_000_000) == "19.9 GB" && V.bytes(48_000_000_000) == "48 GB" && V.bytes(1_240_000_000_000) == "1.2 TB"
      && V.bytes(999) == "999 bytes" && V.bytes(-5) == "0 bytes", "byte words: \(V.bytes(19_930_000_000)), \(V.bytes(1_240_000_000_000))")
check(V.bytes(99_960_000_000) == "100 GB" && V.bytes(999_600_000_000) == "1 TB", "rounding up a unit: \(V.bytes(99_960_000_000)), \(V.bytes(999_600_000_000))")
let wire = MacStatsReport(diskParts: [Part(kind: Part.apps, bytes: 5)])
check(json(wire).contains("\"diskParts\":[{\"bytes\":5,\"kind\":\"apps\"}]"), "disk parts on the wire: \(json(wire))")
check(try! JSONDecoder().decode(MacStatsReport.self, from: Data("{\"samples\":[]}".utf8)).diskParts == nil, "a Mac without them")

// The graphs glide: an interval behind, up to the newest over the next, held if it is late.
check(V.scrollEnd(last: 100, since: 0, every: 2) == 98 && V.scrollEnd(last: 100, since: 1, every: 2) == 99, "the edge glides from a sample behind")
check(V.scrollEnd(last: 100, since: 5, every: 2) == 100 && V.scrollEnd(last: 100, since: -3, every: 2) == 98, "held at the newest; a clock gone back holds behind")
check(V.scrollEnd(last: 100, since: 2, every: 2) == V.scrollEnd(last: 102, since: 0, every: 2), "on time, the next sample takes over where the edge is")
let run = (0...10).map { MacStatsSample(t: Double($0) * 60) }
let cut = V.scrolling(run, minutes: 5, end: 590)
check(cut.first?.t == 240 && cut.last?.t == 600, "one sample before the window, every one after: \(cut.map(\.t))")
check(V.scrolling(Array(run.suffix(3)), minutes: 5, end: 590).count == 3, "a short history: all of it")

// The disk scan (MacStatsPolicy): when, which folders, each file once, never past the used space.
check(P.diskScanDue(watched: true, scanning: false, lastAt: nil, now: 0, fullDisk: false, lastFullDisk: nil), "first scan once watched")
check(!P.diskScanDue(watched: false, scanning: false, lastAt: nil, now: 0, fullDisk: false, lastFullDisk: nil), "never unwatched")
check(!P.diskScanDue(watched: true, scanning: true, lastAt: nil, now: 0, fullDisk: false, lastFullDisk: nil), "one at a time")
check(!P.diskScanDue(watched: true, scanning: false, lastAt: 0, now: 1799, fullDisk: true, lastFullDisk: true)
      && P.diskScanDue(watched: true, scanning: false, lastAt: 0, now: 1800, fullDisk: true, lastFullDisk: true), "again after half an hour")
check(P.diskScanDue(watched: true, scanning: false, lastAt: 0, now: 5, fullDisk: true, lastFullDisk: false), "again at once after a grant")
let without = P.diskRoots(home: "/Users/g", fullDisk: false).map(\.path)
check(without == ["/Applications", "/Users/g/Applications", "/Users/g/Library/Developer"], "without Full Disk Access, no guarded folder: \(without)")
let with = P.diskRoots(home: "/Users/g", fullDisk: true)
check(with.contains { $0.path == "/Users/g/Documents" && $0.kind == Part.documents } && with.contains { $0.path == "/Users/g/Pictures" },
      "with it, Documents and Photos")
check(with.firstIndex { $0.kind == Part.icloud }! < with.firstIndex { $0.kind == Part.documents }!, "iCloud Drive before Documents")
let roots: [(kind: String, path: String)] = [(Part.icloud, "/m"), (Part.documents, "/d"), (Part.documents, "/x"), (Part.apps, "/mx")]
let kept = P.distinct(roots, resolved: ["/m", "/m/Documents", "/x", "/mx"])
check(kept.map(\.path) == ["/m", "/x", "/mx"], "a root inside an earlier one is left out, a sibling with its prefix is not: \(kept.map(\.path))")
let parts = P.diskParts(measured: [Part.apps: 100, Part.developer: 50, Part.photos: 0], macOS: 30, used: 400)
check(parts.map(\.kind) == [Part.apps, Part.developer, Part.macOS, Part.systemData] && parts.last?.bytes == 220,
      "the parts, then System Data for the rest: \(parts.map(\.kind)) \(parts.map(\.bytes))")
let cut2 = P.diskParts(measured: [Part.apps: 300, Part.documents: 300], macOS: 30, used: 400)
check(cut2.map(\.bytes) == [300, 100] && cut2.reduce(0) { $0 + $1.bytes } == 400, "never past the used space: \(cut2.map(\.bytes))")
check(V.diskAccessLine(MacStatsReport(diskAccess: false), mac: "Mac mini")
      == "Allow Full Disk Access for Oriel on Mac mini to see Documents, Photos and iCloud Drive."
      && V.diskAccessLine(MacStatsReport(diskAccess: true), mac: "M") == nil && V.diskAccessLine(MacStatsReport(), mac: "M") == nil,
      "Full Disk Access said only when the Mac lacks it")
check(json(MacStatsReport(diskAccess: false)).contains("\"diskAccess\":false"), "diskAccess on the wire")

// MARK: - The widgets (docs/mac-widgets-plan.md)

typealias W = MacWidgetPolicy
check(json(MacStatsRequest(glance: true)) == #"{"glance":true,"v":1}"#, "a widget's request says glance")
check(Wire.decode(MacStatsRequest.self, from: Data(#"{"v":1}"#.utf8))?.glance == nil, "the app's request has none")
let wt0 = Date(timeIntervalSince1970: 1_000_000)
check(W.nextRefresh(after: wt0, fetched: true) == wt0.addingTimeInterval(900)
      && W.nextRefresh(after: wt0, fetched: false) == wt0.addingTimeInterval(300), "15 minutes after a fetch, 5 after a failure")
check(W.reuse(snapshotAt: wt0.addingTimeInterval(-30), now: wt0) && !W.reuse(snapshotAt: wt0.addingTimeInterval(-60), now: wt0)
      && !W.reuse(snapshotAt: wt0.addingTimeInterval(5), now: wt0) && !W.reuse(snapshotAt: nil, now: wt0),
      "a snapshot under a minute old serves, one from the future or none does not")
check(W.stale(snapshotAt: wt0.addingTimeInterval(-1200), now: wt0) && !W.stale(snapshotAt: wt0.addingTimeInterval(-1199), now: wt0),
      "stale from 20 minutes")
check(W.pick([.cpu, .cpu, nil, .disk, .memory, .power], limit: 4) == [.cpu, .disk, .memory, .power], "none twice, nil skipped, in order")
check(W.pick([.memory, .cpu], limit: 1) == [.memory] && W.pick([nil, nil], limit: 4) == [.cpu], "the small one's first; CPU when none")
let wr = MacStatsReport(every: 2, memTotal: 48_000_000_000, diskTotal: 1_000_000_000_000, diskFree: 400_000_000_000, battery: true,
                        onPower: true, power: MacStatsReport.wholeMac,
                        samples: [MacStatsSample(t: 1, cpu: 0.2, mem: 24_000_000_000, netIn: 1_200_000, netOut: 12_000, batt: 0.8,
                                                 charging: false, watts: 18.4)])
check(W.reading(.cpu, report: wr, samples: wr.samples) == .init(value: "20%", detail: "All cores", fraction: 0.2), "CPU")
check(W.reading(.memory, report: wr, samples: wr.samples) == .init(value: "50%", detail: "24 GB of 48 GB", fraction: 0.5), "memory")
check(W.reading(.power, report: wr, samples: wr.samples) == .init(value: "18 W", detail: "Whole Mac", fraction: nil), "power")
check(W.reading(.network, report: wr, samples: wr.samples) == .init(value: "↓ 1.2 MB/s", detail: "↑ 12 KB/s", fraction: nil), "network")
check(W.reading(.disk, report: wr, samples: wr.samples) == .init(value: "60%", detail: "400 GB free", fraction: 0.6), "disk: used")
check(W.reading(.battery, report: wr, samples: wr.samples) == .init(value: "80%", detail: "On power", fraction: 0.8), "battery")
check(W.reading(.battery, report: MacStatsReport(battery: false, samples: []), samples: []).detail == "No battery", "a Mac without one")
check(W.reading(.power, report: MacStatsReport(powerProblem: MacStatsReport.approval, samples: []), samples: []).detail
      == "Allow in Login Items", "power waiting for Login Items")
let wl = W.lines(.network, samples: [MacStatsSample(t: 1, netIn: 5, netOut: 6), MacStatsSample(t: 3, netIn: 7)], memTotal: nil)
check(wl.count == 2 && wl[0].map(\.v) == [5, 7] && wl[1].map(\.t) == [1], "the network: download then upload, gaps skipped")
check(W.lines(.memory, samples: [MacStatsSample(t: 1, mem: 12)], memTotal: 48).first?.first?.v == 0.25, "memory as a share")
check(W.top(.cpu, high: 3) == 1 && W.top(.power, high: 18) == 30 && W.top(.power, high: 0) == 10, "tops: the whole; power in 10s")
check(W.niceTop(1_300_000, floor: 100_000) == 2_000_000 && W.niceTop(4_000, floor: 100_000) == 100_000
      && W.niceTop(500_000, floor: 100_000) == 500_000 && W.niceTop(6_000_000, floor: 1) == 10_000_000, "1, 2, 5 steps and the floor")
check(W.words(.locked, mac: "M") == "Unlock to update." && W.words(.offline, mac: "Mac mini") == "Can’t reach Mac mini."
      && W.words(.noMac, mac: "M") == "Open Oriel to pair with a Mac.", "the widget's words")

print(failures == 0 ? "mac-stats: all \(checks) checks passed" : "mac-stats: \(failures) of \(checks) checks FAILED")
exit(failures == 0 ? 0 : 1)
