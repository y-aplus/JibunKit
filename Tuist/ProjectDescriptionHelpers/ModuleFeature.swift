import Foundation
import ProjectDescription

/// A Feature package under `Modules/` that declares its host connection in
/// `JibunKitFeature.json`. `Tools/jibunkit-feature.py sync` writes the list in
/// `ModuleFeatures.swift`; Tuist reads that generated helper, so adding a
/// Feature changes the manifest inputs and is not hidden by manifest caching.
public struct ModuleFeature: Sendable {
    public let id: String
    public let path: String
    public let products: [String]
    public let sources: [String]
    public let definitions: [String]
    public let widgetProducts: [String]
    public let widgetSources: [String]
    public let widgets: [String]
    public let app: FeatureBuildRequirement?
    public let widget: FeatureBuildRequirement?
    public let appShortcuts: FeatureAppShortcuts?

    public init(id: String, path: String, products: [String] = [], sources: [String] = [],
                definitions: [String] = [], widgetProducts: [String] = [], widgetSources: [String] = [],
                widgets: [String] = [], app: FeatureBuildRequirement? = nil,
                widget: FeatureBuildRequirement? = nil, appShortcuts: FeatureAppShortcuts? = nil) {
        self.id = id
        self.path = path
        self.products = products
        self.sources = sources
        self.definitions = definitions
        self.widgetProducts = widgetProducts
        self.widgetSources = widgetSources
        self.widgets = widgets
        self.app = app
        self.widget = widget
        self.appShortcuts = appShortcuts
    }
}

extension ModuleFeatures {
    /// Comma-separated Feature IDs passed via `TUIST_EXCLUDED_FEATURES`
    /// to omit from this build.
    public static var excludedIDs: Set<String> {
        let raw = Environment.excludedFeatures.getString(default: "")
        return Set(raw.split(separator: ",").map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }.filter { !$0.isEmpty })
    }

    /// Module Features included in the current build after applying `excludedIDs`.
    public static var included: [ModuleFeature] {
        let excluded = excludedIDs
        guard !excluded.isEmpty else { return all }
        return all.filter { !excluded.contains($0.id.lowercased()) }
    }

    public static var packages: [Package] {
        included.map { .package(path: .relativeToManifest($0.path)) }
    }

    public static var appDependencies: [TargetDependency] {
        included.flatMap { $0.products.map { .package(product: $0) } }
    }

    public static var appSources: [SourceFileGlob] {
        included.flatMap { feature in feature.sources.map { .glob(.relativeToManifest("\(feature.path)/\($0)")) } }
    }

    public static var widgetDependencies: [TargetDependency] {
        included.flatMap { $0.widgetProducts.map { .package(product: $0) } }
    }

    public static var widgetSources: [SourceFileGlob] {
        included.flatMap { feature in feature.widgetSources.map { .glob(.relativeToManifest("\(feature.path)/\($0)")) } }
    }

    public static var appRequirements: [FeatureBuildRequirement] { included.compactMap(\.app) }
    public static var widgetRequirements: [FeatureBuildRequirement] { included.compactMap(\.widget) }
    public static var appShortcuts: [FeatureAppShortcuts] { included.compactMap(\.appShortcuts) }

    /// Whether the host widget extension has at least one widget to ship.
    public static var hasWidgets: Bool {
        !excludedIDs.contains("counter") || !included.flatMap(\.widgets).isEmpty
    }

    /// Constructs the host `Project` after applying `excludedIDs` for bundled
    /// sample Features (`counter`, `reminder`) to `targets`.
    ///
    /// Tuist's `Project.init` dumps the manifest JSON to stdout when evaluated,
    /// so `Project(...)` must be initialized only once per manifest load.
    public static func makeProject(
        name: String,
        organizationName: String? = nil,
        classPrefix: String? = nil,
        options: Project.Options = .options(),
        packages: [Package] = [],
        settings: Settings? = nil,
        targets: [Target] = [],
        schemes: [Scheme] = [],
        fileHeaderTemplate: FileHeaderTemplate? = nil,
        additionalFiles: [FileElement] = [],
        resourceSynthesizers: [ResourceSynthesizer] = .default
    ) -> Project {
        Project(
            name: name,
            organizationName: organizationName,
            classPrefix: classPrefix,
            options: options,
            packages: packages,
            settings: settings,
            targets: applyingBundledExclusions(to: targets),
            schemes: schemes,
            fileHeaderTemplate: fileHeaderTemplate,
            additionalFiles: additionalFiles,
            resourceSynthesizers: resourceSynthesizers
        )
    }

    public static func applyingBundledExclusions(to targets: [Target]) -> [Target] {
        let excluded = excludedIDs
        let excludeCounter = excluded.contains("counter")
        let excludeReminder = excluded.contains("reminder")
        guard excludeCounter || excludeReminder else { return targets }

        let includeWidgetExtension = hasWidgets
        return targets.compactMap { target in
            var updated = target
            switch target.name {
            case "JibunKit-App":
                var dropped: [TargetDependency] = []
                if excludeCounter {
                    dropped += [.package(product: "CounterFeature"), .package(product: "CounterIntegration")]
                    updated.settings = appendingCompilationCondition("JIBUNKIT_EXCLUDE_COUNTER", to: updated.settings)
                }
                if excludeReminder {
                    dropped += [.package(product: "ReminderFeature"), .package(product: "ReminderIntegration")]
                    updated.settings = appendingCompilationCondition("JIBUNKIT_EXCLUDE_REMINDER", to: updated.settings)
                }
                if !includeWidgetExtension {
                    dropped.append(.target(name: "JibunKitWidget-Extension"))
                }
                updated.dependencies.removeAll { dropped.contains($0) }
                return updated
            case "JibunKitWidget-Extension":
                guard includeWidgetExtension else { return nil }
                if excludeCounter {
                    updated.dependencies.removeAll { $0 == .package(product: "CounterFeature") }
                    updated.settings = appendingCompilationCondition("JIBUNKIT_EXCLUDE_COUNTER", to: updated.settings)
                }
                return updated
            default:
                return updated
            }
        }
    }

    private static func appendingCompilationCondition(_ condition: String, to settings: Settings?) -> Settings {
        var updated = settings ?? .settings()
        switch updated.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] {
        case .array(var values):
            if !values.contains(condition) { values.append(condition) }
            updated.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = .array(values)
        case .string(let value):
            let parts = value.split(separator: " ").map(String.init)
            updated.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = .array(parts.contains(condition) ? parts : parts + [condition])
        case nil:
            updated.base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = .array(["$(inherited)", condition])
        }
        return updated
    }

    /// Writes the app's registry additions and the widget bundle additions.
    /// Both files are replaced on every generation, also when no module exists.
    public static func writeSources(registry: String, widgets: String) throws {
        let active = included
        let appImports = Set(active.flatMap(\.products)).sorted()
        let registrySource = """
            // Generated from Modules/*/JibunKitFeature.json; edit those files instead.
            #if os(iOS)
            import JibunKitCore
            \(appImports.map { "import \($0)\n" }.joined())
            @MainActor
            enum ModuleFeatureRegistry {
                static var definitions: [MiniAppDefinition] {
                    [
            \(active.flatMap(\.definitions).map { "            \($0),\n" }.joined())        ]
                }
            }
            #endif

            """
        let widgetImports = Set(active.flatMap(\.widgetProducts)).sorted()
        let widgetSource = """
            // Generated from Modules/*/JibunKitFeature.json; edit those files instead.
            #if os(iOS)
            import SwiftUI
            import WidgetKit
            \(widgetImports.map { "import \($0)\n" }.joined())
            enum ModuleWidgets {
                @MainActor @WidgetBundleBuilder
                static var all: some Widget {
            \(active.flatMap(\.widgets).map { "        \($0)\n" }.joined())    }
            }
            #endif

            """
        for (source, destination) in [(registrySource, registry), (widgetSource, widgets)] {
            let target = URL(fileURLWithPath: destination)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try source.write(to: target, atomically: true, encoding: .utf8)
        }
    }
}
