#if os(iOS)
import AppIntents
import Foundation
import JibunKitCore

/// Opens any enabled mini app inside JibunKit from Shortcuts, Siri, Spotlight,
/// the Action Button, or a Home Screen bookmark shortcut.
struct OpenMiniAppIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Mini App"
    static let description = IntentDescription("Opens the selected mini app inside JibunKit.")
    static var supportedModes: IntentModes { [.foreground] }

    @Parameter(title: "Mini App")
    var miniApp: MiniAppEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$miniApp)")
    }

    init() {}

    init(miniApp: MiniAppEntity) {
        self.miniApp = miniApp
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let id = MiniAppID(miniApp.id)
        guard MiniAppRegistry.management.isEnabled(id),
              let url = MiniAppLink.url(for: id),
              let route = MiniAppLink.resolveRoute(url, registeredIDs: MiniAppRegistry.registeredIDs) else {
            throw OpenMiniAppError.unavailable(miniApp.title)
        }
        AppSceneRouting.shared.open(route)
        return .result()
    }
}

private enum OpenMiniAppError: LocalizedError {
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .unavailable(let title):
            String(localized: "\(title) is disabled or not installed in this build.")
        }
    }
}
#endif
