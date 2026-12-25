import Foundation

/// The build of the running app. `Tools/package-ipa.sh` writes these keys into
/// the app's Info.plist on GitHub; a build made elsewhere has none, so Build
/// cannot tell whether a published build is newer.
public struct InstalledBuild: Equatable, Sendable {
    public static let runIDKey = "JibunKitBuildRunID"
    public static let commitKey = "JibunKitBuildCommit"

    public var runID: Int
    public var commit: String

    public init(runID: Int, commit: String) {
        self.runID = runID
        self.commit = commit
    }

    public init?(infoDictionary: [String: Any]?) {
        guard let text = infoDictionary?[Self.runIDKey] as? String, let runID = Int(text), runID > 0 else { return nil }
        self.init(runID: runID, commit: infoDictionary?[Self.commitKey] as? String ?? "")
    }

    public static var current: InstalledBuild? { InstalledBuild(infoDictionary: Bundle.main.infoDictionary) }
}

extension GitHubBuildClient {
    /// The newest successful build of the branch that has a `build-RUN_ID`
    /// prerelease with an IPA and was built after `installed`; nil when there
    /// is none.
    public func newerBuild(than installed: InstalledBuild) async throws -> BuildRun? {
        for id in try await publishedRunIDs() where id > installed.runID {
            if let build = try await publishedBuild(runID: id) { return build.run }
        }
        return nil
    }
}
