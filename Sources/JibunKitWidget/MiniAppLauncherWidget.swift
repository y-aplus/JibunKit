#if os(iOS)
import AppIntents
import Foundation
import JibunKitCore
import SwiftUI
import UIKit
import WidgetKit

/// Includes JibunKitCore's shared WidgetConfigurationIntent and entity/query
/// in the widget extension's `Metadata.appintents`.
struct JibunKitWidgetIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [JibunKitCoreIntentsPackage.self]
    }
}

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

private struct LauncherWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let app: MiniAppLauncherEntry?
}

private struct LauncherWidgetProvider: AppIntentTimelineProvider {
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
        let catalog = LauncherWidgetMiniAppQuery.loadCatalog()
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
                    LauncherWidgetIcon(app: entry.app)
                        .font(.title3)
                }
            case .accessoryRectangular:
                HStack(spacing: 8) {
                    LauncherWidgetIcon(app: entry.app)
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
                        LauncherWidgetIcon(app: entry.app)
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

/// The Feature's published custom symbol, or its SF Symbol. The published image
/// is a bitmap, so it gets a frame that matches a `.title3` symbol.
private struct LauncherWidgetIcon: View {
    let app: MiniAppLauncherEntry?
    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 24

    var body: some View {
        if let data = app?.iconPNG, let image = UIImage(data: data) {
            Image(uiImage: image)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
                .accessibilityHidden(true)
        } else {
            Image(systemName: app?.systemImage ?? "square.grid.2x2")
        }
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
