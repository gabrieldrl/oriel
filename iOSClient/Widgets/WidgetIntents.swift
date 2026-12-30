import AppIntents
import WidgetKit

// The widgets' settings, as iOS shows them when a widget is edited (docs/mac-widgets-plan.md): which
// Mac, and which readings.

/// The Macs to choose from: those this device paired with, as the app last shared them
/// (WidgetShare), by name, each a Mac ID. Options, not an AppEntity: an EntityQuery built with the
/// iOS 27.2 SDK needs a symbol iOS 27.0 lacks, and the widget extension then fails to load there.
struct MacOptions: DynamicOptionsProvider {
    func results() async throws -> ItemCollection<String> {
        ItemCollection(sections: [ItemSection(items: WidgetMacs.all().map { IntentItem($0.id, title: "\($0.name)") })])
    }

    /// A new widget's Mac: the one used last.
    func defaultResult() async -> String? { WidgetMacs.all().first?.id }
}

/// A saved Mac by its ID and the name this device gives it.
struct WidgetMac {
    let id: String
    let name: String
}

/// The saved Macs, the one used last first.
enum WidgetMacs {
    static func saved() -> [SavedMac] {
        SavedMacs.decode(WidgetShare.read())
            .sorted { ($0.lastConnectedAt ?? $0.pairedAt) > ($1.lastConnectedAt ?? $1.pairedAt) }
    }

    static func all() -> [WidgetMac] {
        let list = saved()
        let names = SavedMacs.displayNames(list)
        return list.map { WidgetMac(id: $0.macID, name: names[$0.macID] ?? $0.name) }
    }
}

extension MacWidgetStat: AppEnum {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reading"
    static let caseDisplayRepresentations: [MacWidgetStat: DisplayRepresentation] = [
        .cpu: DisplayRepresentation(title: "CPU", image: .init(systemName: "cpu")),
        .memory: DisplayRepresentation(title: "Memory", image: .init(systemName: "memorychip")),
        .power: DisplayRepresentation(title: "Power", image: .init(systemName: "bolt.fill")),
        .battery: DisplayRepresentation(title: "Battery", image: .init(systemName: "battery.75percent")),
        .network: DisplayRepresentation(title: "Network", image: .init(systemName: "network")),
        .disk: DisplayRepresentation(title: "Disk", image: .init(systemName: "internaldrive")),
    ]
}

/// The Graph widget's readings: those with a history (MacWidgetStat.graphs).
enum GraphReading: String, AppEnum {
    case cpu, memory, power, network, battery

    var stat: MacWidgetStat { MacWidgetStat(rawValue: rawValue) ?? .cpu }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Reading"
    static let caseDisplayRepresentations: [GraphReading: DisplayRepresentation] = [
        .cpu: DisplayRepresentation(title: "CPU", image: .init(systemName: "cpu")),
        .memory: DisplayRepresentation(title: "Memory", image: .init(systemName: "memorychip")),
        .power: DisplayRepresentation(title: "Power", image: .init(systemName: "bolt.fill")),
        .network: DisplayRepresentation(title: "Network", image: .init(systemName: "network")),
        .battery: DisplayRepresentation(title: "Battery", image: .init(systemName: "battery.75percent")),
    ]
}

/// The graph's window, as the stats screen's two.
enum GraphRange: String, AppEnum {
    case five = "5", thirty = "30"

    var minutes: Int { Int(rawValue) ?? MacWidgetPolicy.graphMinutes }

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Range"
    static let caseDisplayRepresentations: [GraphRange: DisplayRepresentation] = [
        .five: "5 minutes",
        .thirty: "30 minutes",
    ]
}

struct GraphIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Mac Graph"
    static let description = IntentDescription("One of your Mac’s readings over time.")

    @Parameter(title: "Mac", optionsProvider: MacOptions())
    var mac: String?

    @Parameter(title: "Reading", default: .cpu)
    var reading: GraphReading

    @Parameter(title: "Range", default: .thirty)
    var range: GraphRange
}

struct StatsIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Mac Stats"
    static let description = IntentDescription("Your Mac’s readings now: one on a small widget, up to four on a medium one.")

    @Parameter(title: "Mac", optionsProvider: MacOptions())
    var mac: String?

    @Parameter(title: "Reading", default: .cpu)
    var first: MacWidgetStat

    @Parameter(title: "Second Reading", default: .memory)
    var second: MacWidgetStat?

    @Parameter(title: "Third Reading", default: .power)
    var third: MacWidgetStat?

    @Parameter(title: "Fourth Reading", default: .battery)
    var fourth: MacWidgetStat?

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemSmall) {
            Summary {
                \.$mac
                \.$first
            }
        } otherwise: {
            Summary {
                \.$mac
                \.$first
                \.$second
                \.$third
                \.$fourth
            }
        }
    }

    func chosen(_ family: WidgetFamily) -> [MacWidgetStat] {
        MacWidgetPolicy.pick([first, second, third, fourth],
                             limit: family == .systemSmall ? MacWidgetPolicy.smallCount : MacWidgetPolicy.mediumCount)
    }
}
