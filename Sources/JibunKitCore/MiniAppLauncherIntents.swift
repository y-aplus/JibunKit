#if os(iOS)
import AppIntents
import Foundation

/// Exposes JibunKitCore's shared Widget/Launcher AppIntents types to both the
/// host app and the widget extension so their extracted `Metadata.appintents`
/// match identically (the same pattern verified in `Tests/InteractiveWidgets`).
public struct JibunKitCoreIntentsPackage: AppIntentsPackage {
    public init() {}
}

public struct LauncherWidgetMiniAppEntity: AppEntity, Sendable {
    public static let persistentIdentifier = "com.jibunkit.launcher.mini-app"
    public static let typeDisplayRepresentation: TypeDisplayRepresentation = "Mini App"
    public static let defaultQuery = LauncherWidgetMiniAppQuery()

    public let id: String
    public let title: String
    public let systemImage: String
    public let tintColorName: String?

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)")
    }

    public init(_ entry: MiniAppLauncherEntry) {
        id = entry.id
        title = entry.title
        systemImage = entry.systemImage
        tintColorName = entry.tintColorName
    }
}

public struct LauncherWidgetMiniAppQuery: EnumerableEntityQuery {
    public static let persistentIdentifier = "com.jibunkit.launcher.mini-app-query"

    public init() {}

    public func entities(for identifiers: [String]) async throws -> [LauncherWidgetMiniAppEntity] {
        let catalog = Self.loadCatalog()
        let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return identifiers.compactMap { byID[$0].map(LauncherWidgetMiniAppEntity.init) }
    }

    public func allEntities() async throws -> [LauncherWidgetMiniAppEntity] {
        Self.loadCatalog().map(LauncherWidgetMiniAppEntity.init)
    }

    public func suggestedEntities() async throws -> [LauncherWidgetMiniAppEntity] {
        Self.loadCatalog().map(LauncherWidgetMiniAppEntity.init)
    }

    public static func loadCatalog() -> [MiniAppLauncherEntry] {
        guard let defaults = try? MiniAppStorage.sharedDefaults() else { return [] }
        return MiniAppLauncherCatalog.load(defaults: defaults)
    }
}

public struct SelectLauncherMiniAppIntent: WidgetConfigurationIntent {
    public static let persistentIdentifier = "com.jibunkit.launcher.select-mini-app"
    public static let title: LocalizedStringResource = "Choose Mini App"
    public static let description = IntentDescription("Opens the chosen mini app directly from the Home Screen or Lock Screen.")

    @Parameter(title: "Mini App")
    public var miniApp: LauncherWidgetMiniAppEntity?

    public init() {}
}
#endif
