import Charts
import SwiftUI
import StreamProtocol

/// A Mac's stats (docs/mac-stats-plan.md), one card a reading: CPU, memory and power each with its
/// value now over its graph (the last 5 or 30 minutes), the battery and the network now in two square
/// cards, and the disk's space split by kind as System Settings shows it, with its reads and writes
/// now. From the stream, a tap on the Mac's name opens it as a sheet (`.sheet`: Liquid Glass at half
/// height, the stream under it); from a home card, full screen (`.full`), before any session. Either
/// way it reads the Mac over its own link (MacStatsModel), never the session.
struct MacStatsScreen: View {
    enum Presentation { case sheet, full }

    @ObservedObject var client: StreamClient
    @StateObject private var model: MacStatsModel
    let presentation: Presentation
    let close: () -> Void
    @State private var minutes = MacStatsDisplay.ranges[0]
    @Environment(\.horizontalSizeClass) private var sizeClass

    init(client: StreamClient, macID: String, presentation: Presentation, close: @escaping () -> Void) {
        self.client = client
        self.presentation = presentation
        self.close = close
        _model = StateObject(wrappedValue: MacStatsModel(client: client, macID: macID))
    }

    #if DEBUG
    /// `-SillStatsDemo`: a made-up Mac's (MacStatsModel.demo).
    init(demo model: MacStatsModel, client: StreamClient, presentation: Presentation, close: @escaping () -> Void) {
        self.client = client
        self.presentation = presentation
        self.close = close
        _model = StateObject(wrappedValue: model)
    }
    #endif

    private var mac: String { model.macName }
    private var report: MacStatsReport? { model.report }
    /// The graphs' samples: the range and a little either side, cut once a sample, not every frame.
    private var shown: [MacStatsSample] {
        guard let last = model.samples.last?.t else { return [] }
        return MacStatsDisplay.scrolling(model.samples, minutes: minutes, end: last - (report?.every ?? 2))
    }
    private var scroll: MetricCard.Scroll {
        MetricCard.Scroll(last: model.samples.last?.t, arrived: model.arrived, every: report?.every ?? 2, minutes: minutes)
    }
    /// Two columns of cards where there is room (an iPad full screen), one on a phone.
    private var columns: [GridItem] {
        let two = sizeClass == .regular && presentation == .full
        return Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .top), count: two ? 2 : 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 12) {
                        statusRow
                        Spacer(minLength: 0)
                        Picker("Range", selection: $minutes) {
                            ForEach(MacStatsDisplay.ranges, id: \.self) { Text("\($0) min").tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        .accessibilityLabel("Graph range")
                    }
                    LazyVGrid(columns: columns, spacing: 12) { cards }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
                .frame(maxWidth: 980)
                .frame(maxWidth: .infinity)
            }
            .background { if presentation == .full { Color.black.ignoresSafeArea() } }
            .navigationTitle(mac)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done", action: close) }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
    }

    // MARK: The status line

    private var statusRow: some View {
        let (text, dot) = status
        return HStack(spacing: 7) {
            Circle().fill(dot).frame(width: 8, height: 8)
            Text(text)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var status: (String, Color) {
        let gray = Color(white: 0.45)
        switch model.state {
        case .connecting: return ("Connecting to \(mac)…", gray)
        case .live(let way): return (way.map { "Live · \($0)" } ?? "Live", Color(red: 0.2, green: 0.82, blue: 0.4))
        case .offline: return ("Can’t reach \(mac). Trying again…", gray)
        case .older: return ("Update Oriel on \(mac) to see its stats.", .orange)
        case .closed(let words): return (words, .orange)
        case .unpaired: return ("Pair with \(mac) to see its stats.", .orange)
        }
    }

    // MARK: The cards

    @ViewBuilder private var cards: some View {
        let s = model.samples
        let w = shown
        let domain = scroll
        let memTotal = report?.memTotal
        let mem = MacStatsDisplay.latest(s) { $0.mem }
        let watts = MacStatsDisplay.latest(s) { $0.watts }

        MetricCard(icon: "cpu", title: "CPU", tint: MacStatsStyle.cpu,
                   value: MacStatsDisplay.percent(MacStatsDisplay.latest(s) { $0.cpu }), detail: "All cores",
                   points: Self.points(w) { $0.cpu }, domain: domain, top: 1, words: { MacStatsDisplay.percent($0) })
        MetricCard(icon: "memorychip", title: "Memory", tint: MacStatsStyle.memory,
                   value: MacStatsDisplay.percent(MacStatsDisplay.share(mem, of: memTotal)),
                   detail: MacStatsDisplay.memoryLine(used: mem, total: memTotal),
                   points: Self.points(w) { MacStatsDisplay.share($0.mem, of: memTotal) }, domain: domain, top: 1,
                   words: { MacStatsDisplay.percent($0) })
        MetricCard(icon: "bolt.fill", title: "Power", tint: MacStatsStyle.power,
                   value: MacStatsDisplay.watts(watts), detail: MacStatsDisplay.powerLine(report, mac: mac),
                   points: Self.points(w) { $0.watts }, domain: domain, top: nil, words: { "\(Int($0.rounded())) W" })
        HStack(alignment: .top, spacing: 12) {
            if report?.battery == true {
                BatteryCard(level: MacStatsDisplay.latest(s) { $0.batt }, charging: MacStatsDisplay.latest(s) { $0.charging } ?? false,
                            line: MacStatsDisplay.batteryLine(report, charging: MacStatsDisplay.latest(s) { $0.charging }))
            }
            NetworkCard(down: MacStatsDisplay.latest(s) { $0.netIn }, up: MacStatsDisplay.latest(s) { $0.netOut },
                        square: report?.battery == true)
        }
        DiskCard(segments: MacStatsDisplay.diskSegments(parts: report?.diskParts, total: report?.diskTotal, free: report?.diskFree),
                 used: MacStatsDisplay.diskUsedLine(free: report?.diskFree, total: report?.diskTotal),
                 note: MacStatsDisplay.diskAccessLine(report, mac: mac),
                 read: MacStatsDisplay.latest(s) { $0.read }, write: MacStatsDisplay.latest(s) { $0.write })
    }

    private static func points(_ s: [MacStatsSample], _ value: (MacStatsSample) -> Double?) -> [MetricCard.Point] {
        s.compactMap { sample in value(sample).map { MetricCard.Point(t: sample.t, value: $0) } }
    }

}

/// A card's ground.
private struct CardBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

private extension View {
    func card() -> some View { modifier(CardBackground()) }
}

/// A card's name, in its colour, with its symbol.
private struct CardTitle: View {
    let icon: String
    let title: String
    let tint: Color

    var body: some View {
        Label(title, systemImage: icon)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(tint)
    }
}

/// One reading: its name, its value now and a line under it, then its graph over the range, its
/// line in the card's colour over a soft fill.
struct MetricCard: View {
    /// Where the graph's window is at a moment: it glides (MacStatsDisplay.scrollEnd).
    struct Scroll {
        let last: Double?
        let arrived: Date
        let every: Double
        let minutes: Int

        func domain(at now: Date) -> ClosedRange<Date> {
            let endT = last.map { MacStatsDisplay.scrollEnd(last: $0, since: now.timeIntervalSince(arrived), every: every) }
                ?? Date().timeIntervalSince1970
            let end = Date(timeIntervalSince1970: endT)
            return end.addingTimeInterval(-Double(minutes) * 60)...end
        }

        /// Smooth at 5 minutes (a sample is ~3 pt there); over 30, a sample is half a point, so a
        /// few frames a second look the same.
        var frame: Double { minutes <= 5 ? 1.0 / 30 : 0.5 }
    }

    typealias Point = MetricChart.Point

    let icon: String
    let title: String
    let tint: Color
    let value: String
    let detail: String?
    let points: [Point]
    let domain: Scroll
    /// The axis's top; nil to fit the highest reading.
    let top: Double?
    let words: (Double) -> String

    private var yTop: Double {
        if let top { return top }
        // In steps of 10, so the axis moves seldom.
        let high = (points.map(\.value).max() ?? 0) * 1.15
        return max((high / 10).rounded(.up) * 10, 10)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    CardTitle(icon: icon, title: title, tint: tint)
                    if let detail {
                        Text(detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Text(value)
                    .font(.system(size: 28, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.6), value: value)
            }
            TimelineView(.animation(minimumInterval: domain.frame)) { ctx in
                chart(domain.domain(at: ctx.date))
            }
            .frame(height: 110)
            .overlay {
                if points.isEmpty {
                    Text("No readings yet").font(.system(size: 13)).foregroundStyle(Palette.muted)
                }
            }
        }
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(value)" + (detail.map { ", \($0)" } ?? ""))
    }

    private func chart(_ x: ClosedRange<Date>) -> some View {
        MetricChart(series: [.init(name: title, tint: tint, points: points)], x: x, top: yTop, words: words)
            .animation(.smooth(duration: 0.6), value: yTop)
    }
}

/// The battery, square: its charge in a ring, and whether it charges and how long it has.
private struct BatteryCard: View {
    let level: Double?
    let charging: Bool
    let line: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CardTitle(icon: charging ? "battery.100percent.bolt" : "battery.75percent", title: "Battery", tint: MacStatsStyle.battery)
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(Color.white.opacity(0.1), lineWidth: 9)
                Circle()
                    .trim(from: 0, to: level ?? 0)
                    .stroke(MacStatsStyle.battery, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(.easeOut(duration: 0.4), value: level)
                Text(MacStatsDisplay.percent(level))
                    .font(.system(size: 22, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .contentTransition(.numericText())
                    .animation(.smooth(duration: 0.6), value: level)
            }
            .frame(width: 84, height: 84)
            .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            Text(line)
                .font(.system(size: 12))
                .foregroundStyle(Palette.muted)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .aspectRatio(1, contentMode: .fit)
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Battery, \(MacStatsDisplay.percent(level)), \(line)")
    }
}

/// The network now: down and up. Square beside the battery, wide without one.
private struct NetworkCard: View {
    let down: Double?
    let up: Double?
    let square: Bool

    var body: some View {
        Group {
            if square {
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(icon: "network", title: "Network", tint: MacStatsStyle.download)
                    Spacer(minLength: 0)
                    row("arrow.down", MacStatsDisplay.rate(down), "Download", MacStatsStyle.download)
                    row("arrow.up", MacStatsDisplay.rate(up), "Upload", MacStatsStyle.upload)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .aspectRatio(1, contentMode: .fit)
            } else {
                // Wide, with no battery beside it: one row.
                VStack(alignment: .leading, spacing: 10) {
                    CardTitle(icon: "network", title: "Network", tint: MacStatsStyle.download)
                    HStack(alignment: .top, spacing: 12) {
                        row("arrow.down", MacStatsDisplay.rate(down), "Download", MacStatsStyle.download)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        row("arrow.up", MacStatsDisplay.rate(up), "Upload", MacStatsStyle.upload)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .card()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Network, \(MacStatsDisplay.rate(down)) down, \(MacStatsDisplay.rate(up)) up")
    }

    private func row(_ icon: String, _ value: String, _ name: String, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Label(name, systemImage: icon)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(tint)
            Text(value)
                .font(.system(size: 20, weight: .semibold).monospacedDigit())
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.6), value: value)
        }
    }
}

/// The disk: how much is used, a bar split by kind as System Settings › General › Storage shows it,
/// each kind's size under it, then what it reads and writes now.
private struct DiskCard: View {
    let segments: [MacStatsDisplay.DiskSegment]
    let used: String?
    let note: String?
    let read: Double?
    let write: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                CardTitle(icon: "internaldrive", title: "Disk", tint: MacStatsStyle.disk)
                Spacer(minLength: 8)
                if let used {
                    Text(used).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.muted)
                }
            }
            bar
            if segments.count > 1 {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 6) {
                    ForEach(segments, id: \.kind) { s in
                        HStack(spacing: 6) {
                            Circle().fill(MacStatsStyle.disk(s.kind)).frame(width: 8, height: 8)
                            Text(MacStatsDisplay.diskName(s.kind)).foregroundStyle(Palette.text)
                            Text(MacStatsDisplay.bytes(s.bytes)).foregroundStyle(Palette.muted)
                        }
                        .font(.system(size: 12))
                        .lineLimit(1)
                    }
                }
            }
            if let note {
                Label(note, systemImage: "lock")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider().overlay(Color.white.opacity(0.08))
            HStack(spacing: 18) {
                activity("arrow.down.doc", "Read", read)
                activity("arrow.up.doc", "Write", write)
                Spacer(minLength: 0)
            }
        }
        .card()
        .accessibilityElement(children: .combine)
    }

    /// Each kind's share of the whole disk, in order; free space is the rest of the track.
    private var bar: some View {
        GeometryReader { g in
            HStack(spacing: 1.5) {
                ForEach(segments, id: \.kind) { s in
                    Rectangle().fill(MacStatsStyle.disk(s.kind))
                        .frame(width: max(g.size.width * s.share - 1.5, 2))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 16)
        .background(Color.white.opacity(0.1))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private func activity(_ icon: String, _ name: String, _ rate: Double?) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon).foregroundStyle(Palette.muted)
            Text(name).foregroundStyle(Palette.muted)
            Text(MacStatsDisplay.rate(rate))
                .foregroundStyle(Palette.text)
                .monospacedDigit()
                .contentTransition(.numericText())
                .animation(.smooth(duration: 0.6), value: rate)
        }
        .font(.system(size: 13, weight: .medium))
    }
}
