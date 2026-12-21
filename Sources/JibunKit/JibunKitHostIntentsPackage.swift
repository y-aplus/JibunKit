#if os(iOS)
import AppIntents
import JibunKitCore

/// Includes JibunKitCore's shared WidgetConfigurationIntent and entity/query
/// in the host app's `Metadata.appintents` alongside the widget extension.
struct JibunKitHostIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [JibunKitCoreIntentsPackage.self]
    }
}
#endif
