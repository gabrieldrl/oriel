import SwiftUI
import WidgetKit
import StreamProtocol

// Oriel's widgets (docs/mac-widgets-plan.md): a paired Mac's readings on the Home Screen, small or
// medium. Mac Graph is one reading over time, as a card of the stats screen shows it; Mac Stats is one
// reading now (small) or up to four (medium). Each is set in iOS's own widget settings: which Mac,
// which readings. A tap opens that Mac's stats in the app.

@main
struct OrielWidgets: WidgetBundle {
    var body: some Widget {
        MacGraphWidget()
        MacStatsWidget()
    }
}

struct MacGraphWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShare.graphKind, intent: GraphIntent.self, provider: GraphProvider()) { entry in
            GraphWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetGround() }
                .widgetURL(entry.macID.map(WidgetShare.statsURL))
        }
        .configurationDisplayName("Mac Graph")
        .description("One of your Mac’s readings over time: CPU, memory, power, network or battery.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct MacStatsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: WidgetShare.statsKind, intent: StatsIntent.self, provider: StatsProvider()) { entry in
            StatsWidgetView(entry: entry)
                .containerBackground(for: .widget) { WidgetGround() }
                .widgetURL(entry.macID.map(WidgetShare.statsURL))
        }
        .configurationDisplayName("Mac Stats")
        .description("Your Mac’s readings now: one on a small widget, up to four on a medium one.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Pieces

/// The ground: the stats screen's dark, a little lifted.
struct WidgetGround: View {
    var body: some View {
        LinearGradient(colors: [Color(hex: 0x1A1C21), Color(hex: 0x0F1013)], startPoint: .top, endPoint: .bottom)
    }
}

extension MacWidgetStat {
    var tint: Color {
        switch self {
        case .cpu: return MacStatsStyle.cpu
        case .memory: return MacStatsStyle.memory
        case .power: return MacStatsStyle.power
        case .battery: return MacStatsStyle.battery
        case .network: return MacStatsStyle.download
        case .disk: return MacStatsStyle.disk
        }
    }
}

/// The last line: the Mac's name and when its readings are from, or why they are not newer.
struct WidgetFooter: View {
    let entry: MacEntry

    var body: some View {
        HStack(spacing: 4) {
            Text(entry.mac).lineLimit(1)
            if let problem = entry.problem, entry.snapshot != nil {
                Text("·")
                Image(systemName: problem == .locked ? "lock.fill" : "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 4)
            if let at = entry.snapshot?.at {
                Text(at, style: .time).monospacedDigit()
            }
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.muted)
    }
}

/// No readings at all: what to do about it.
struct WidgetEmpty: View {
    let entry: MacEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: entry.problem == .noMac ? "laptopcomputer" : "laptopcomputer.slash")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 0)
            Text(MacWidgetPolicy.words(entry.problem ?? .offline, mac: entry.mac))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            if entry.problem != .noMac {
                Text(entry.mac).font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// A ring: how full, in the reading's colour.
struct WidgetRing: View {
    let fraction: Double
    let tint: Color
    var width: CGFloat = 6

    var body: some View {
        ZStack {
            Circle().stroke(Color.white.opacity(0.1), lineWidth: width)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0), 1))
                .stroke(tint, style: StrokeStyle(lineWidth: width, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .widgetAccentable()
        }
    }
}

// MARK: - Mac Graph

struct GraphWidgetView: View {
    let entry: MacEntry
    @Environment(\.widgetFamily) private var family

    private var stat: MacWidgetStat { entry.stats.first ?? .cpu }

    var body: some View {
        if let snap = entry.snapshot {
            content(snap)
                .opacity(entry.stale ? 0.6 : 1)
        } else {
            WidgetEmpty(entry: entry)
        }
    }

    private func content(_ snap: MacSnapshot) -> some View {
        let samples = snap.report.samples
        let reading = MacWidgetPolicy.reading(stat, report: snap.report, samples: samples)
        let lines = MacWidgetPolicy.lines(stat, samples: samples, memTotal: snap.report.memTotal)
        let tints = stat == .network ? [MacStatsStyle.download, MacStatsStyle.upload] : [stat.tint]
        let names = stat == .network ? ["Download", "Upload"] : [stat.title]
        let series = lines.enumerated().map { i, l in
            MetricChart.Series(name: names[min(i, names.count - 1)], tint: tints[min(i, tints.count - 1)],
                               points: l.map { MetricChart.Point(t: $0.t, value: $0.v) })
        }
        let end = Date(timeIntervalSince1970: samples.last?.t ?? snap.at.timeIntervalSince1970)
        let x = end.addingTimeInterval(-Double(entry.minutes) * 60)...end
        let high = lines.flatMap { $0 }.filter { $0.t >= x.lowerBound.timeIntervalSince1970 }.map(\.v).max() ?? 0
        let top = MacWidgetPolicy.top(stat, high: high)
        let words: (Double) -> String = { v in
            switch stat {
            case .power: return "\(Int(v.rounded())) W"
            case .network: return MacStatsDisplay.rate(v)
            default: return MacStatsDisplay.percent(v)
            }
        }
        let small = family == .systemSmall

        return VStack(alignment: .leading, spacing: small ? 4 : 8) {
            if small {
                Label(stat.title, systemImage: stat.symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(stat.tint)
                    .widgetAccentable()
                Text(reading.value)
                    .font(.system(size: 26, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(stat.title, systemImage: stat.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(stat.tint)
                        .widgetAccentable()
                        .layoutPriority(1)
                    if let detail = reading.detail {
                        Text(detail).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    Text(reading.value)
                        .font(.system(size: 26, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
            }
            MetricChart(series: series, x: x, top: top, words: words, axes: small ? .none : .full, lineWidth: small ? 1.6 : 2)
                .frame(maxHeight: .infinity)
                .overlay {
                    if series.allSatisfy({ $0.points.isEmpty }) {
                        Text("No readings").font(.system(size: 12)).foregroundStyle(Palette.muted)
                    }
                }
            WidgetFooter(entry: entry)
        }
    }
}

// MARK: - Mac Stats

struct StatsWidgetView: View {
    let entry: MacEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        if let snap = entry.snapshot {
            Group {
                if family == .systemSmall { small(snap) } else { medium(snap) }
            }
            .opacity(entry.stale ? 0.6 : 1)
        } else {
            WidgetEmpty(entry: entry)
        }
    }

    private func reading(_ s: MacWidgetStat, _ snap: MacSnapshot) -> MacWidgetPolicy.Reading {
        MacWidgetPolicy.reading(s, report: snap.report, samples: snap.report.samples)
    }

    /// One reading: its ring with the value in it where it has a whole, else the value large.
    private func small(_ snap: MacSnapshot) -> some View {
        let stat = entry.stats.first ?? .cpu
        let r = reading(stat, snap)
        return VStack(alignment: .leading, spacing: 4) {
            Label(stat.title, systemImage: stat.symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(stat.tint)
                .widgetAccentable()
            Spacer(minLength: 0)
            if let f = r.fraction {
                ZStack {
                    WidgetRing(fraction: f, tint: stat.tint, width: 8)
                    Text(r.value)
                        .font(.system(size: 22, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Palette.text)
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                }
                .frame(width: 78, height: 78)
                .frame(maxWidth: .infinity)
            } else {
                Text(r.value)
                    .font(.system(size: 30, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
            }
            if let d = r.detail, r.fraction == nil || stat == .memory || stat == .disk {
                Text(d).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            WidgetFooter(entry: entry)
        }
    }

    /// Up to four tiles, two by two (one row for two or fewer).
    private func medium(_ snap: MacSnapshot) -> some View {
        let stats = entry.stats
        let rows: [[MacWidgetStat]] = stats.count <= 2 ? [stats] : [Array(stats.prefix(2)), Array(stats.dropFirst(2))]
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 8) {
                    ForEach(row, id: \.self) { tile($0, reading($0, snap), tall: rows.count == 1) }
                    if row.count == 1, stats.count > 2 { Color.clear.frame(maxWidth: .infinity) }
                }
                .frame(maxHeight: .infinity)
            }
            WidgetFooter(entry: entry)
        }
    }

    private func tile(_ stat: MacWidgetStat, _ r: MacWidgetPolicy.Reading, tall: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Label(stat.title, systemImage: stat.symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(stat.tint)
                    .widgetAccentable()
                Text(r.value)
                    .font(.system(size: tall ? 26 : 19, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                if let d = r.detail {
                    Text(d).font(.system(size: 10)).foregroundStyle(Palette.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            Spacer(minLength: 0)
            if let f = r.fraction {
                WidgetRing(fraction: f, tint: stat.tint, width: tall ? 6 : 4)
                    .frame(width: tall ? 44 : 28, height: tall ? 44 : 28)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.06)))
    }
}

// MARK: - Previews

#Preview("Graph", as: .systemMedium) {
    MacGraphWidget()
} timeline: {
    MacEntry.sample([.power])
}

#Preview("Stats", as: .systemMedium) {
    MacStatsWidget()
} timeline: {
    MacEntry.sample([.cpu, .memory, .network, .battery])
}
