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

    #if os(iOS)
    public static func current() -> SharedStorageDiagnosis {
        make(bundleURL: Bundle.main.bundleURL, infoDictionary: Bundle.main.infoDictionary ?? [:],
             homeURL: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }
    }
    #endif

    static func make(bundleURL: URL, infoDictionary: [String: Any], homeURL: URL,
                     resolveContainer: (String) -> URL?) -> SharedStorageDiagnosis {
        let group = try? SharedGroupResolver().resolve(infoDictionary: infoDictionary)
        let container = group.flatMap(resolveContainer)
        let plugIns = (try? FileManager.default.contentsOfDirectory(
            at: bundleURL.appendingPathComponent("PlugIns"), includingPropertiesForKeys: nil)) ?? []
        let extensions = plugIns.filter { $0.pathExtension == "appex" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return SharedStorageDiagnosis(
            group: group,
            isAvailable: container != nil,
            recordedGroups: infoDictionary[SharedGroupResolver.signedGroupsInfoKey] as? [String] ?? [],
            bundles: ([bundleURL] + extensions).map(signedBundle),
            ownSettingsBytes: group.flatMap { settingsBytes(of: $0, in: homeURL) },
            sharedSettingsBytes: group.flatMap { group in container.flatMap { settingsBytes(of: group, in: $0) } }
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
        return lines.joined(separator: "\n")
    }

    private static func settingsBytes(of group: String, in folder: URL) -> Int? {
        let file = folder.appendingPathComponent("Library/Preferences/\(group).plist")
        return (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? Int
    }

    private static func signedBundle(at url: URL) -> SignedBundle {
        let info = (try? Data(contentsOf: url.appendingPathComponent("Info.plist"))).flatMap(propertyList)
        let executable = (info?["CFBundleExecutable"] as? String)
            .flatMap { try? Data(contentsOf: url.appendingPathComponent($0), options: .mappedIfSafe) }
        let profile = try? Data(contentsOf: url.appendingPathComponent("embedded.mobileprovision"))
        return SignedBundle(name: url.lastPathComponent,
                            signedGroups: executable.flatMap(entitlements(inExecutable:)).map(groups),
                            profileGroups: profile.flatMap(entitlements(inProfile:)).map(groups))
    }

    private static func groups(in entitlements: [String: Any]) -> [String] {
        entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    private static func propertyList(_ data: Data) -> [String: Any]? {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    /// A profile is a signed message around an XML property list.
    static func entitlements(inProfile data: Data) -> [String: Any]? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        return propertyList(Data(data[start.lowerBound..<end.upperBound]))?["Entitlements"] as? [String: Any]
    }

    /// Finds the XML entitlements in the code signature of a thin 64-bit Mach-O
    /// file. A signature without entitlements gives an empty dictionary.
    static func entitlements(inExecutable data: Data) -> [String: Any]? {
        func number(at offset: Int, bigEndian: Bool = false) -> Int? {
            guard offset >= 0, offset <= data.count - 4 else { return nil }
            let bytes = (0..<4).map { Int(data[data.startIndex + offset + $0]) }
            return (bigEndian ? bytes : bytes.reversed()).reduce(0) { $0 << 8 | $1 }
        }
        guard number(at: 0) == 0xFEED_FACF, let commandCount = number(at: 16) else { return nil }
        var command = 32
        var signature: Int?
        for _ in 0..<commandCount {
            guard let kind = number(at: command), let size = number(at: command + 4), size >= 8 else { return nil }
            if kind == 0x1D { // LC_CODE_SIGNATURE
                signature = number(at: command + 8)
                break
            }
            command += size
        }
        guard let signature, number(at: signature, bigEndian: true) == 0xFADE_0CC0,
              let blobCount = number(at: signature + 8, bigEndian: true) else { return nil }
        for index in 0..<blobCount {
            let entry = signature + 12 + index * 8
            guard let slot = number(at: entry, bigEndian: true),
                  let offset = number(at: entry + 4, bigEndian: true) else { return nil }
            guard slot == 5 else { continue } // CSSLOT_ENTITLEMENTS
            let blob = signature + offset
            guard number(at: blob, bigEndian: true) == 0xFADE_7171,
                  let length = number(at: blob + 4, bigEndian: true),
                  length >= 8, length <= data.count - blob else { return nil }
            return propertyList(Data(data[(data.startIndex + blob + 8)..<(data.startIndex + blob + length)]))
        }
        return [:]
    }
}
