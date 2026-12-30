import Charts
import SwiftUI
import StreamProtocol

/// The stats' look, shared by the app's stats screen (MacStatsScreen) and the widgets
/// (iOSClient/Widgets): each reading's colour, the disk's kinds' colours, and the graph.
enum MacStatsStyle {
    static let cpu = Color(hex: 0x5AA9FF)
    static let memory = Color(hex: 0xB98CFF)
    static let battery = Color(hex: 0x4CD964)
    static let download = Color(hex: 0x40D0E0)
    static let upload = Color(hex: 0xFF9F45)
    static let power = Color(hex: 0xFFD24A)
    static let disk = Color(hex: 0x5FD3B0)

    /// A disk kind's colour in the bar, as System Settings › General › Storage colours them.
    static func disk(_ kind: String) -> Color {
        switch kind {
        case MacStatsDiskPart.apps: return Color(hex: 0xFF5F57)
        case MacStatsDiskPart.documents: return Color(hex: 0xFF9F45)
        case MacStatsDiskPart.photos: return Color(hex: 0xFFD24A)
        case MacStatsDiskPart.media: return Color(hex: 0xFF6FA8)
        case MacStatsDiskPart.icloud: return Color(hex: 0x40D0E0)
        case MacStatsDiskPart.developer: return Color(hex: 0x5AA9FF)
        case MacStatsDiskPart.macOS: return Color(hex: 0x9AA0A8)
        case MacStatsDiskPart.systemData: return Color(hex: 0x6C7178)
        default: return Color(hex: 0x4A4E55)
        }
    }
}

/// A reading's graph: each series a line in its colour over a soft fill of it, the time window `x`
/// (samples just outside it drawn and cut at its edges), the value axis from 0 to `top`.
struct MetricChart: View {
    struct Point: Identifiable {
        let t: Double
        let value: Double
        var id: Double { t }
        var date: Date { Date(timeIntervalSince1970: t) }
    }

    struct Series: Identifiable {
        let name: String
        let tint: Color
        let points: [Point]
        var id: String { name }
    }

    enum Axes {
        /// Times along the bottom, values at the right: a card, a medium widget.
        case full
        /// No labels, the grid's lines alone: a small widget.
        case none
    }

    let series: [Series]
    let x: ClosedRange<Date>
    let top: Double
    let words: (Double) -> String
    var axes: Axes = .full
    var lineWidth: CGFloat = 2

    var body: some View {
        Chart {
            ForEach(series) { s in
                ForEach(s.points) { p in
                    AreaMark(x: .value("Time", p.date), y: .value(s.name, p.value), series: .value("Series", s.name),
                             stacking: .unstacked)
                        .foregroundStyle(LinearGradient(colors: [s.tint.opacity(series.count > 1 ? 0.22 : 0.35), s.tint.opacity(0.02)],
                                                        startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", p.date), y: .value(s.name, p.value), series: .value("Series", s.name))
                        .foregroundStyle(s.tint)
                        .lineStyle(StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
            }
        }
        .chartXScale(domain: x)
        .chartYScale(domain: 0...top)
        .chartPlotStyle { $0.clipped() }
        .chartLegend(.hidden)
        .chartXAxis {
            if axes == .full {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.07))
                    AxisValueLabel(format: .dateTime.hour().minute()).foregroundStyle(Palette.muted)
                }
            } else {
                AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                }
            }
        }
        .chartYAxis {
            if axes == .full {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.07))
                    AxisValueLabel { Text(words(v.as(Double.self) ?? 0)) }.foregroundStyle(Palette.muted)
                }
            } else {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Color.white.opacity(0.06))
                }
            }
        }
    }
}
