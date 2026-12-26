import Foundation

/// What the installed app can tell about its App Group: which group it asks
/// for, whether iOS opens it, and which groups each bundle was signed with.
/// It only reads, so it changes neither the shared folder nor the settings.
public struct SharedStorageDiagnosis: Equatable, Sendable {
    /// The App Groups of the app or one of its extensions. nil means they
    /// couldn't be read, which differs from an empty list.
    public struct SignedBundle: Equatable, Sendable {
        public let name: String
        /// From the executable's code signature.
        public let signedGroups: [String]?
        /// From `embedded.mobileprovision`.
        public let profileGroups: [String]?
    }

    /// The group JibunKit uses; nil when it couldn't choose one.
    public let group: String?
    public let isAvailable: Bool
    /// The groups the signing tool recorded in Info.plist.
    public let recordedGroups: [String]
    public let bundles: [SignedBundle]
    /// Sizes of the group's settings file in the app's own folder, where iOS
    /// keeps it without the group, and in the shared folder. nil means no file.
    public let ownSettingsBytes: Int?
    public let sharedSettingsBytes: Int?
    /// What moving data out of the app's own folder did in this launch.
    public let migration: String

    #if os(iOS)
    public static func current() -> SharedStorageDiagnosis {
        make(bundleURL: Bundle.main.bundleURL, infoDictionary: Bundle.main.infoDictionary ?? [:],
             homeURL: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true),
             migration: SignedSharedGroup.current.migration) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    }
    #endif

    static func make(bundleURL: URL, infoDictionary: [String: Any], homeURL: URL,
                     migration: String = "not needed", resolveContainer: (String) -> URL?) -> SharedStorageDiagnosis {
        let group = try? SharedGroupResolver().resolve(infoDictionary: infoDictionary)
        let container = group.flatMap(resolveContainer)
        // Without the group iOS keeps the settings under the unsigned name.
        let ownName = infoDictionary[SharedGroupResolver.logicalGroupInfoKey] as? String
        let plugIns = (try? FileManager.default.contentsOfDirectory(
            at: bundleURL.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)) ?? []
        let extensions = plugIns.filter { $0.pathExtension == "appex" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return SharedStorageDiagnosis(
            group: group,
            isAvailable: container != nil,
            recordedGroups: infoDictionary[SharedGroupResolver.signedGroupsInfoKey] as? [String] ?? [],
            bundles: ([bundleURL] + extensions).map(signedBundle),
            ownSettingsBytes: ownName.flatMap { settingsBytes(of: $0, in: homeURL) },
            sharedSettingsBytes: group.flatMap { group in container.flatMap { settingsBytes(of: group, in: $0) } },
            migration: migration
        )
    }

    /// Plain text to send to whoever looks into the problem.
    public var report: String {
        func list(_ groups: [String]?) -> String {
            guard let groups else { return "unreadable" }
            return groups.isEmpty ? "none" : groups.joined(separator: ", ")
        }
        func size(_ bytes: Int?) -> String { bytes.map { "\($0) bytes" } ?? "no file" }
        var lines = [
            "Group: \(group ?? "not resolved")",
            "Available: \(isAvailable ? "yes" : "no")",
            "Info.plist groups: \(list(recordedGroups))",
        ]
        for bundle in bundles {
            lines.append("\(bundle.name) signature: \(list(bundle.signedGroups))")
            lines.append("\(bundle.name) profile: \(list(bundle.profileGroups))")
        }
        lines.append("Settings in the app's own folder: \(size(ownSettingsBytes))")
        lines.append("Settings in the shared folder: \(size(sharedSettingsBytes))")
        lines.append("Migration: \(migration)")
        return lines.joined(separator: "\n")
    }

    private static func settingsBytes(of group: String, in folder: URL) -> Int? {
        let file = folder.appendingPathComponent("Library/Preferences/\(group).plist")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
    }

    private static func signedBundle(at url: URL) -> SignedBundle {
        let info = (try? Data(contentsOf: url.appendingPathComponent("Info.plist"))).flatMap(SignedEntitlements.propertyList)
        let executable = (info?["CFBundleExecutable"] as? String)
            .flatMap { try? Data(contentsOf: url.appendingPathComponent($0), options: .mappedIfSafe) }
        let profile = try? Data(contentsOf: url.appendingPathComponent("embedded.mobileprovision"))
        return SignedBundle(name: url.lastPathComponent,
                            signedGroups: executable.flatMap(SignedEntitlements.inExecutable).map(SignedEntitlements.appGroups),
                            profileGroups: profile.flatMap(SignedEntitlements.inProfile).map(SignedEntitlements.appGroups))
    }
}
