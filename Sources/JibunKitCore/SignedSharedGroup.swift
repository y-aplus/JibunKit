import Foundation

/// The App Group name in this bundle's signature, decided once per process.
///
/// While JibunKit looked for the unsigned name, iOS kept the settings in the
/// app's own folder. The app moves them before anything reads the shared
/// folder. If that fails, it keeps the old name, and so the old data, and tries
/// again at the next launch.
struct SignedSharedGroup: Sendable {
    let logical: String?
    let signed: String?
    let migration: String

    static let current = make(bundle: .main)

    func group(for identifier: String) -> String? {
        identifier == logical ? signed : nil
    }

    /// The signed name when it differs from the logical one. nil keeps the logical name.
    static func match(_ logical: String, in groups: [String]) -> String? {
        guard !groups.contains(logical) else { return nil }
        let matches = Set(groups.filter { $0.hasPrefix(logical + ".") })
        return matches.count == 1 ? matches.first : nil
    }

    // Runs inside `current`: it must not use SharedGroupResolver.
    private static func make(bundle: Bundle) -> SignedSharedGroup {
        let info = bundle.infoDictionary ?? [:]
        let logical = info[SharedGroupResolver.logicalGroupInfoKey] as? String
        func result(_ signed: String?, _ migration: String) -> SignedSharedGroup {
            SignedSharedGroup(logical: logical, signed: signed, migration: migration)
        }
        #if os(iOS)
        guard let logical, !logical.isEmpty, info[SharedGroupResolver.signedGroupsInfoKey] == nil,
              let signed = match(logical, in: signedGroups(of: bundle)) else { return result(nil, "not needed") }
        guard let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: signed) else {
            return result(nil, "the signed group isn't available")
        }
        // An extension has its own folder and never held the app's data.
        guard bundle.bundleURL.pathExtension != "appex" else { return result(signed, "not needed") }
        do {
            guard let settings = UserDefaults(suiteName: signed) else {
                return result(nil, "failed: the shared settings can't be opened")
            }
            let outcome = try SharedStorageMigration(
                homeURL: URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true), containerURL: container,
                logicalGroup: logical, signedGroup: signed).run(settings: settings)
            return result(signed, outcome.rawValue)
        } catch {
            return result(nil, "failed: \(error)")
        }
        #else
        return result(nil, "not needed")
        #endif
    }

    private static func signedGroups(of bundle: Bundle) -> [String] {
        let executable = bundle.executableURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        if let entitlements = executable.flatMap(SignedEntitlements.inExecutable) {
            return SignedEntitlements.appGroups(in: entitlements)
        }
        let profile = try? Data(contentsOf: bundle.bundleURL.appendingPathComponent("embedded.mobileprovision"))
        return profile.flatMap(SignedEntitlements.inProfile).map(SignedEntitlements.appGroups) ?? []
    }
}
