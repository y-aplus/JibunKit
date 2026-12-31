import Foundation

public enum BuiltIPAError: Error, Equatable, LocalizedError {
    case notConfigured
    case noBuild
    case building
    case failed

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            BuilderText.localized("Enter the repository and a GitHub token in Build first.")
        case .noBuild:
            BuilderText.localized("No build has been requested in Build yet.")
        case .building:
            BuilderText.localized("The build has not finished yet. Try again in a few minutes.")
        case .failed:
            BuilderText.localized("The last build failed. Open Build to see why.")
        }
    }
}

/// Navigation routes handled by `BuilderRootView`.
public enum BuilderRoute: Hashable, Sendable {
    case shortcutSetup
}

/// The IPA of the last build requested in Build. The Shortcuts action that
/// passes it to SideStore reads it from here, without the Build screen.
public enum BuiltIPA {
    /// The name of the shortcut that Build runs to install with SideStore.
    public static var shortcutName: String { BuilderText.localized("Install JibunKit") }

    /// Callback destination returned by Shortcuts when `Install with SideStore` fails.
    public static let shortcutSetupDestination = "shortcut-setup"

    /// Deep link passed to Shortcuts' `x-error` parameter.
    public static var shortcutErrorCallbackURL: URL {
        URL(string: "jibunkit://mini-app/builder?destination=\(shortcutSetupDestination)")!
    }

    /// Opens the Shortcuts app and runs the shortcut named `name`.
    /// When `errorURL` is given, uses `x-callback-url` so Shortcuts returns to
    /// JibunKit if the shortcut does not exist or fails.
    public static func shortcutURL(named name: String, errorURL: URL? = nil) -> URL {
        var components = URLComponents()
        components.scheme = "shortcuts"
        if let errorURL {
            components.host = "x-callback-url"
            components.path = "/run-shortcut"
            components.queryItems = [
                URLQueryItem(name: "name", value: name),
                URLQueryItem(name: "x-error", value: errorURL.absoluteString),
            ]
        } else {
            components.host = "run-shortcut"
            components.queryItems = [URLQueryItem(name: "name", value: name)]
        }
        return components.url!
    }

    /// Official BariStore website for setup instructions.
    public static let bariStoreWebsiteURL = URL(string: "https://barismd.github.io/BariStore/")!

    /// Maximum Base64url part length accepted by BariStore links (`links.py`).
    static let bariStoreMaxPartLength = 4096

    /// Builds a BariStore link (`ashell://baristore%20open%20ipa.<base64url>`)
    /// that hands an HTTPS IPA download URL to BariStore inside a-Shell.
    /// Returns `nil` when `ipaURL` is not an `https://` URL without credentials
    /// or exceeds BariStore's link length limit.
    public static func bariStoreURL(for ipaURL: URL, scheme: BariStoreAppScheme = .auto) -> URL? {
        guard var components = URLComponents(url: ipaURL, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.port != 0
        else { return nil }
        components.fragment = nil
        guard let normalized = components.url?.absoluteString,
              !normalized.contains(where: { $0.isWhitespace || $0 == "\\" })
        else { return nil }
        let encoded = Data(normalized.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        guard encoded.count <= bariStoreMaxPartLength else { return nil }
        return URL(string: "\(scheme.rawValue)://baristore%20open%20ipa.\(encoded)")
    }

    /// Parses a callback URL returned from Shortcuts' `x-error` parameter.
    /// Returns `nil` when `url` is not Builder's shortcut-setup callback.
    public static func shortcutError(from url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "jibunkit",
              components.host?.lowercased() == "mini-app",
              components.path == "/builder",
              let items = components.queryItems,
              items.contains(where: { $0.name == "destination" && $0.value == shortcutSetupDestination })
        else { return nil }
        return items.first(where: { $0.name == "errorMessage" })?.value ?? ""
    }

    /// Where the IPA of `run` is kept.
    public static func file(for run: BuildRun, in directory: URL) -> URL {
        directory
            .appendingPathComponent("build-\(run.id)", isDirectory: true)
            .appendingPathComponent(GitHubBuildClient.ipaName)
    }

    /// Follows the last requested build until now and returns its IPA,
    /// downloading it when this device does not have it yet.
    public static func latest(storage: any BuilderStorage, transport: any BuildHTTPTransport, ipaDirectory: URL,
                              now: Date = Date()) async throws -> URL {
        var state = try storage.loadState()
        guard let repository = state.repository, let token = try storage.token() else { throw BuiltIPAError.notConfigured }
        guard var request = state.request else { throw BuiltIPAError.noBuild }
        let client = GitHubBuildClient(repository: repository, token: token, transport: transport)
        if !(request.run?.isFinished ?? false) {
            request = try await client.refresh(request, now: now)
            state.request = request
            try storage.saveState(state)
        }
        guard case .finished(let run) = BuildProgress(request) else { throw BuiltIPAError.building }
        guard run.succeeded else { throw BuiltIPAError.failed }
        let file = file(for: run, in: ipaDirectory)
        if !FileManager.default.fileExists(atPath: file.path) {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await client.downloadIPA(runID: run.id, to: file)
        }
        return file
    }
}
