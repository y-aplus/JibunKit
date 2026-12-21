#if os(iOS)
import AppIntents
import Foundation
import JibunKitCore
import SwiftUI
import WidgetKit

struct MiniAppLauncherWidget: Widget {
    nonisolated static let kind = "JibunKitLauncherWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: Self.kind,
            intent: SelectLauncherMiniAppIntent.self,
            provider: LauncherWidgetProvider()
        ) { entry in
            LauncherWidgetView(entry: entry)
        }
        .configurationDisplayName(LocalizedStringKey(LauncherWidgetCopy.string(.galleryName)))
        .description(LocalizedStringKey(LauncherWidgetCopy.string(.galleryDescription)))
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct LauncherWidgetMiniAppEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mini App"
    static let defaultQuery = LauncherWidgetMiniAppQuery()

    let id: String
    let title: String
    let systemImage: String
    let tintColorName: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    init(_ entry: MiniAppLauncherEntry) {
        id = entry.id
        title = entry.title
        systemImage = entry.systemImage
        tintColorName = entry.tintColorName
    }
}

struct LauncherWidgetMiniAppQuery: EntityQuery {
    init() {}

    func entities(for identifiers: [String]) async throws -> [LauncherWidgetMiniAppEntity] {
        let catalog = LauncherWidgetProvider.loadCatalog()
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0].map(LauncherWidgetMiniAppEntity.init) }
    }

    func suggestedEntities() async throws -> [LauncherWidgetMiniAppEntity] {
        LauncherWidgetProvider.loadCatalog().map(LauncherWidgetMiniAppEntity.init)
    }

    func defaultResult() async -> LauncherWidgetMiniAppEntity? {
        LauncherWidgetProvider.loadCatalog().first.map(LauncherWidgetMiniAppEntity.init)
    }
}

struct SelectLauncherMiniAppIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Mini App"
    static let description = IntentDescription("Opens the chosen mini app directly from the Home Screen or Lock Screen.")

    @Parameter(title: "Mini App")
    var miniApp: LauncherWidgetMiniAppEntity?

    init() {}
}

private struct LauncherWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let app: MiniAppLauncherEntry?
}

private struct LauncherWidgetProvider: AppIntentTimelineProvider {
    static func loadCatalog() -> [MiniAppLauncherEntry] {
        guard let defaults = try? MiniAppStorage.sharedDefaults() else { return [] }
        return MiniAppLauncherCatalog.load(defaults: defaults)
    }

    func placeholder(in context: Context) -> LauncherWidgetEntry {
        LauncherWidgetEntry(
            date: .now,
            app: MiniAppLauncherEntry(
                id: "jibunkit",
                title: LauncherWidgetCopy.string(.placeholderTitle),
                systemImage: "square.grid.2x2",
                tintColorName: "blue"
            )
        )
    }

    func snapshot(for configuration: SelectLauncherMiniAppIntent, in context: Context) async -> LauncherWidgetEntry {
        entry(for: configuration)
    }

    func timeline(for configuration: SelectLauncherMiniAppIntent, in context: Context) async -> Timeline<LauncherWidgetEntry> {
        Timeline(entries: [entry(for: configuration)], policy: .after(.now.addingTimeInterval(60 * 60)))
    }

    private func entry(for configuration: SelectLauncherMiniAppIntent) -> LauncherWidgetEntry {
        let catalog = Self.loadCatalog()
        if let selected = configuration.miniApp,
           let matched = catalog.first(where: { $0.id == selected.id }) {
            return LauncherWidgetEntry(date: .now, app: matched)
        }
        return LauncherWidgetEntry(date: .now, app: catalog.first)
    }
}

private struct LauncherWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: LauncherWidgetEntry

    private var targetURL: URL? {
        guard let app = entry.app else { return nil }
        return MiniAppLink.url(for: MiniAppID(app.id))
    }

    private var accentColor: Color {
        guard let app = entry.app else { return .accentColor }
        let name = MiniAppTintPalette.resolvedName(explicit: app.tintColorName, for: MiniAppID(app.id))
        switch name {
        case "blue": return .blue
        case "indigo": return .indigo
        case "teal": return .teal
        case "green": return .green
        case "orange": return .orange
        case "purple": return .purple
        case "pink": return .pink
        case "mint": return .mint
        case "cyan": return .cyan
        case "red": return .red
        default: return .accentColor
        }
    }

    var body: some View {
        Group {
            switch family {
            case .accessoryCircular:
                ZStack {
                    AccessoryWidgetBackground()
                    Image(systemName: entry.app?.systemImage ?? "square.grid.2x2")
                        .font(.title3)
                }
            case .accessoryRectangular:
                HStack(spacing: 8) {
                    Image(systemName: entry.app?.systemImage ?? "square.grid.2x2")
                        .font(.title3)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.app?.title ?? LauncherWidgetCopy.string(.emptyTitle))
                            .font(.headline)
                            .lineLimit(1)
                        Text(verbatim: LauncherWidgetCopy.string(.openAction))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
            default:
                VStack(alignment: .leading, spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(accentColor.gradient)
                            .frame(width: 44, height: 44)
                        Image(systemName: entry.app?.systemImage ?? "square.grid.2x2")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: entry.app?.title ?? LauncherWidgetCopy.string(.emptyTitle))
                        .font(.headline)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)
                    Text(verbatim: LauncherWidgetCopy.string(.openAction))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .containerBackground(.fill.tertiary, for: .widget)
        .widgetURL(targetURL)
    }
}

enum LauncherWidgetCopy {
    enum Key: String, CaseIterable {
        case galleryName = "launcher.gallery.name"
        case galleryDescription = "launcher.gallery.description"
        case placeholderTitle = "launcher.placeholder.title"
        case emptyTitle = "launcher.empty.title"
        case openAction = "launcher.action.open"
    }

    static func string(_ key: Key) -> String {
        Bundle.main.localizedString(forKey: key.rawValue, value: nil, table: nil)
    }
}
#endif
