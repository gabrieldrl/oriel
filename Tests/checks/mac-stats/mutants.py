"""The Mac's stats mutants: each must compile and make mac-stats/main.swift fail. usage: mutants.py ROOT"""
import os, sys
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import module
W = "Sources/StreamProtocol/MacStats.swift"
K = "Sources/StreamProtocol/StreamMessage.swift"
T = "Sources/StreamProtocol/RemoteTLS.swift"
S = "Sources/StreamProtocol/Switcher.swift"
P = "Sources/SillHost/MacStats/MacStatsPolicy.swift"
V = "iOSClient/MacStats/MacStatsDisplay.swift"
G = "iOSClient/MacStats/MacWidgetPolicy.swift"
M = [
    ("the kind at 58", K, "case macStats = 57", "case macStats = 58"),
    ("the ALPN renamed", T, 'public static let statsALPN = "oriel-stats/1"', 'public static let statsALPN = "oriel/stats"'),
    ("the stats ALPN not offered", T, "public static let serverALPNs = [sessionALPN, pairingALPN, statsALPN]", "public static let serverALPNs = [sessionALPN, pairingALPN]"),
    ("the stats ALPN first", T, "public static let serverALPNs = [sessionALPN, pairingALPN, statsALPN]", "public static let serverALPNs = [statsALPN, sessionALPN, pairingALPN]"),
    ("the short key `in` lost", W, '        case netIn = "in"\n', "        case netIn\n"),
    ("the list's stats dropped", S, "        self.stats = stats\n", ""),
    ("a reset read as a huge rate", P, "guard let before, seconds > 0, now >= before else { return nil }", "guard let before, seconds > 0 else { return nil }\n        guard now >= before else { return Double(now &- before) / seconds }"),
    ("idle counted busy", P, "let total = busy + (now.idle - b.idle)", "let total = busy"),
    ("nice not busy", P, "let busy = (now.user - b.user) + (now.system - b.system) + (now.nice - b.nice)", "let busy = (now.user - b.user) + (now.system - b.system)"),
    ("purgeable counted used", P, "let app = pages > purgeable ? pages - purgeable : 0", "let app = pages"),
    ("compressed not counted", P, "(app + wired + compressed) &* pageSize", "(app + wired) &* pageSize"),
    ("the newest dropped, not the oldest", P, "if h.count > keep { h.removeFirst(h.count - keep) }", "if h.count > keep { h.removeLast(h.count - keep) }"),
    ("tunnels counted", P, 'type == 6 /* IFT_ETHER */ && !name.hasPrefix("lo")', '!name.hasPrefix("lo")'),
    ("on power, full: to empty shown", P, "let m = charging ? toFull : (onPower ? nil : toEmpty)", "let m = charging ? toFull : toEmpty"),
    ("a negative count shown", P, "guard let m, m >= 0 else { return nil }", "guard let m else { return nil }"),
    ("milliwatts as watts", P, "return Double(mw) / 1000", "return Double(mw)"),
    ("a laptop asks the daemon", P, "        if telemetry { return .wholeMac }\n", ""),
    ("the daemon without approval", P, "case .requiresApproval, .notRegistered, .notFound: return .none(MacStatsReport.approval)", "case .requiresApproval, .notRegistered, .notFound: return .daemon"),
    ("registered with nobody watching", P, "!telemetry && bundled && watched && (helper", "!telemetry && bundled && (helper"),
    ("registered again", P, "(helper == .notRegistered || helper == .notFound)", "helper != .unavailable"),
    ("asked every sample unwatched", P, "return watched || sinceLast >= idleDaemonEvery - 0.5", "return true"),
    ("asked while waiting", P, "        guard !waiting else { return false }\n", ""),
    ("a stale daemon reading kept", P, "age <= 2 * every + 0.5 ? watts : nil", "watts"),
    ("a history added to, not replacing", V, "        if report.count > 1 {\n            out = report", "        if report.count > 1 {\n            out = samples + report"),
    ("an old sample added again", V, "} else if let s = report.first, s.t > (samples.last?.t ?? -.infinity) {", "} else if let s = report.first {"),
    ("the range from this device's clock", V, "guard let last = samples.last?.t else { return [] }", "guard samples.last != nil else { return [] }\n        let last = Date().timeIntervalSince1970"),
    ("percent over 100", V, "return \"\\(Int((min(max(x, 0), 1) * 100).rounded()))%\"", "return \"\\(Int((max(x, 0) * 100).rounded()))%\""),
    ("watts without a decimal under 10", V, "x < 10 ? String(format: \"%.1f W\", x)", "x < 1 ? String(format: \"%.1f W\", x)"),
    ("charging says on battery", V, "if charge { return left.map { \"Charging · \\($0) to full\" } ?? \"Charging\" }\n", ""),
    ("approval not said", V, "case MacStatsReport.approval?: return \"Allow Oriel in Login Items on \\(mac) to see its power draw.\"\n", ""),
    ("disk parts out of order", V, "        for kind in diskOrder {\n            guard let b = known[kind]", "        for kind in diskOrder.reversed() {\n            guard let b = known[kind]"),
    ("a part past the used space", V, "            let take = min(b, left)", "            let take = b"),
    ("no Other", V, "        if left > 0 { out.append(DiskSegment(kind: otherKind", "        if false { out.append(DiskSegment(kind: otherKind"),
    ("a share of the used space", V, "out.append(DiskSegment(kind: kind, bytes: take, share: Double(take) / Double(total)))", "out.append(DiskSegment(kind: kind, bytes: take, share: Double(take) / Double(used)))"),
    ("1000 GB, not 1 TB", V, "while v >= 999.5, i < units.count - 1", "while v >= 1000, i < units.count - 1"),
    ("a decimal from 100", V, "if v >= 99.95 { return", "if v >= 999.95 { return"),
    ("the edge ahead of the newest", V, "last - every + min(max(since, 0), every)", "last - every + max(since, 0)"),
    ("the edge on the newest", V, "last - every + min(max(since, 0), every)", "last"),
    ("no sample before the window", V, "guard let first = samples.lastIndex(where: { $0.t < from }) else { return samples }\n        return Array(samples[first...])", "return samples.filter { $0.t >= from }"),
    ("a scan while no one watches", P, "        guard watched, !scanning else { return false }\n        guard let lastAt", "        guard !scanning else { return false }\n        guard let lastAt"),
    ("a grant waits half an hour", P, "return fullDisk != lastFullDisk || now - lastAt >= diskScanEvery", "return now - lastAt >= diskScanEvery"),
    ("guarded folders without access", P, "        if fullDisk {\n            roots += [", "        if true {\n            roots += ["),
    ("a file counted twice", P, "            if !inside { kept.append((r.kind, p)) }", "            kept.append((r.kind, p))"),
    ("a prefix taken for a folder", P, "p.hasPrefix(k.path.hasSuffix(\"/\") ? k.path : k.path + \"/\")", "p.hasPrefix(k.path)"),
    ("parts past the used space", P, "            let take = min(bytes, left)\n            out.append(MacStatsDiskPart(kind: kind, bytes: take))", "            let take = bytes\n            out.append(MacStatsDiskPart(kind: kind, bytes: take))"),
    ("no System Data", P, "        if left > 0 { out.append(MacStatsDiskPart(kind: MacStatsDiskPart.systemData", "        if false { out.append(MacStatsDiskPart(kind: MacStatsDiskPart.systemData"),
    ("Full Disk Access said with it", V, "report?.diskAccess == false\n", "report?.diskAccess != true\n"),
    ("no glance field", W, "    public var glance: Bool?\n", "    public var glance: Bool? { get { nil } set {} }\n"),
    ("a failure waits as long as a fetch", G, "now.addingTimeInterval(fetched ? refreshEvery : retryEvery)", "now.addingTimeInterval(refreshEvery)"),
    ("a snapshot from the future reused", G, "return age >= 0 && age < shareFor", "return age < shareFor"),
    ("an old snapshot reused", G, "return age >= 0 && age < shareFor", "return age >= 0"),
    ("a reading twice", G, "where !out.contains(s) && out.count < limit", "where out.count < limit"),
    ("past the limit", G, "where !out.contains(s) && out.count < limit", "where !out.contains(s)"),
    ("nothing when none chosen", G, "return out.isEmpty ? [.cpu] : out", "return out"),
    ("the disk's free as used", G, "let used = MacStatsDisplay.share(max(total - free, 0), of: total)", "let used = MacStatsDisplay.share(free, of: total)"),
    ("upload first", G, "case .network: return [line { $0.netIn }, line { $0.netOut }]", "case .network: return [line { $0.netOut }, line { $0.netIn }]"),
    ("memory in bytes", G, "case .memory: return [line { MacStatsDisplay.share($0.mem, of: memTotal) }]", "case .memory: return [line { $0.mem.map(Double.init) }]"),
    ("no floor", G, "guard x.isFinite, x > floor else { return floor }", "guard x.isFinite, x > 0 else { return floor }"),
    ("no 2 step", G, "for m in [1.0, 2, 5, 10]", "for m in [1.0, 5, 10]"),
    ("power without headroom", G, "case .power: return max((high * 1.15 / 10).rounded(.up) * 10, 10)", "case .power: return max((high / 10).rounded(.up) * 10, 10)"),
]
sys.exit(0 if module.mutate("mac-stats", M, sys.argv[1]) else 1)
