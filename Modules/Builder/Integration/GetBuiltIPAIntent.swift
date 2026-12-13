#if os(iOS)
import AppIntents
import Foundation
import UniformTypeIdentifiers
import JibunKitCore
import BuilderFeature

/// Gives the last build's IPA to a shortcut, which passes it to SideStore's
/// Install action. Build opens that shortcut from its Install with SideStore
/// button. The Shortcuts text stays in English: the host's App Intents text
/// comes from the host's tables, which hold no Feature's strings.
struct GetBuiltIPAIntent: AppIntent {
    static let title: LocalizedStringResource = "Get the Built JibunKit IPA"
    static let description = IntentDescription("Returns the IPA of the last build requested in Build, downloading it if needed. Pass it to SideStore's Install action.")
    static var supportedModes: IntentModes { [.background] }

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<IntentFile> {
        do {
            // Shortcuts may cold-launch the app without opening Build.
            BuilderMiniApp.storage.recordShortcutRun()
            guard MiniAppRegistry.management.isEnabled(BuilderMiniApp.id) else {
                throw BuiltIPAIntentError(
                    message: String(localized: "Build is turned off or removed. Turn it on again in Manage Mini Apps.",
                                    bundle: BuilderResources.bundle))
            }
            let file = try await MiniAppRestoreCoordinator.shared.withStoreAccess(for: BuilderMiniApp.id) {
                try await BuiltIPA.latest(storage: BuilderMiniApp.storage, transport: BuilderMiniApp.transport,
                                          ipaDirectory: BuilderMiniApp.ipaDirectory)
            }
            // Pass a file URL rather than loading the entire IPA into memory and XPC payload;
            // larger IPAs exceed inline IntentFile(data:) limits and fail with an unknown error.
            return .result(value: IntentFile(fileURL: file, filename: GitHubBuildClient.ipaName,
                                             type: UTType(filenameExtension: "ipa")))
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as BuiltIPAIntentError {
            throw error
        } catch {
            throw BuiltIPAIntentError(message: Self.errorMessage(for: error))
        }
    }

    private static func errorMessage(for error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription, !description.isEmpty {
            return description
        }
        if let failure = error as? MiniAppKeychain.Failure {
            return "Keychain error (OSStatus \(failure.status))"
        }
        if let groupError = error as? SharedGroupResolutionError {
            return String(describing: groupError)
        }
        return error.localizedDescription
    }
}

/// Wraps thrown errors as `CustomLocalizedStringResourceConvertible` so Shortcuts
/// displays the actual error description instead of a generic "unknown error".
private struct BuiltIPAIntentError: Error, CustomLocalizedStringResourceConvertible, LocalizedError, Sendable {
    let message: String

    var localizedStringResource: LocalizedStringResource {
        "\(message)"
    }

    var errorDescription: String? { message }
}
#endif
