import Foundation

/// Copies what the app kept in its own folder while it couldn't open the App
/// Group folder. That is the data the owner has been using, so it replaces
/// older data of the same name in the shared folder, which is first copied to
/// a backup in the app's folder. The original stays, so an earlier build still
/// finds it; if such a build then changes it, the next launch copies it again.
struct SharedStorageMigration {
    enum Outcome: String {
        case notNeeded = "not needed"
        case alreadyDone = "already done"
        case done
    }

    enum Failure: Error, Equatable {
        case unreadableSettings
        case settingsNotSaved
    }

    let homeURL: URL
    let containerURL: URL
    let logicalGroup: String
    let signedGroup: String

    /// The JibunKit folders a mini app may have used in the app's own folder.
    /// Other folders, such as crash reports, belong to the app alone.
    private static let folders = ["Features", "SharedState", "ContinuingSurfaces"]
    private var files: FileManager { .default }
    private var workURL: URL {
        homeURL.appendingPathComponent("Library/Application Support/JibunKit/SharedStorageMigration", isDirectory: true)
    }
    private var markerURL: URL { workURL.appendingPathComponent("copied.json") }
    private var unfinishedBackupURL: URL { workURL.appendingPathComponent("backup-unfinished", isDirectory: true) }

    func run(settings: UserDefaults) throws -> Outcome {
        let state = try fingerprint()
        guard !state.isEmpty else { return .notNeeded }
        if let data = try? Data(contentsOf: markerURL),
           (try? JSONDecoder().decode([String: String].self, from: data)) == state { return .alreadyDone }

        try files.createDirectory(at: unfinishedBackupURL, withIntermediateDirectories: true)
        for folder in Self.folders { try copyFolder(folder) }
        try copySettings(to: settings)

        let backup = workURL.appendingPathComponent("backup-\(Int(Date().timeIntervalSince1970 * 1000))", isDirectory: true)
        try files.moveItem(at: unfinishedBackupURL, to: backup)
        try JSONEncoder().encode(state).write(to: markerURL, options: .atomic)
        return .done
    }

    private func settingsURL(_ group: String, in folder: URL) -> URL {
        folder.appendingPathComponent("Library/Preferences/\(group).plist")
    }

    private func folderURL(_ name: String, in folder: URL) -> URL {
        folder.appendingPathComponent("Library/Application Support/JibunKit/\(name)", isDirectory: true)
    }

    private func children(of folder: URL) throws -> [URL] {
        guard files.fileExists(atPath: folder.path) else { return [] }
        return try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension != "lock" }
    }

    /// Size and modification time of every file to copy, by its path.
    private func fingerprint() throws -> [String: String] {
        var result: [String: String] = [:]
        func add(_ url: URL, name: String) throws {
            let attributes = try files.attributesOfItem(atPath: url.path)
            if attributes[.type] as? FileAttributeType == .typeDirectory {
                for child in try children(of: url) { try add(child, name: name + "/" + child.lastPathComponent) }
            } else {
                let changed = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                result[name] = "\((attributes[.size] as? NSNumber)?.int64Value ?? 0) \(Int64(changed * 1000))"
            }
        }
        let settings = settingsURL(logicalGroup, in: homeURL)
        if files.fileExists(atPath: settings.path) { try add(settings, name: "settings") }
        for folder in Self.folders {
            for child in try children(of: folderURL(folder, in: homeURL)) {
                try add(child, name: folder + "/" + child.lastPathComponent)
            }
        }
        return result
    }

    /// Replaces a mini app's whole entry, because mixing the files of two
    /// databases would damage them.
    private func copyFolder(_ name: String) throws {
        let target = folderURL(name, in: containerURL)
        for source in try children(of: folderURL(name, in: homeURL)) {
            try files.createDirectory(at: target, withIntermediateDirectories: true)
            let destination = target.appendingPathComponent(source.lastPathComponent)
            let staged = target.appendingPathComponent(".migrating-" + source.lastPathComponent)
            if files.fileExists(atPath: staged.path) { try files.removeItem(at: staged) }
            try files.copyItem(at: source, to: staged)
            if files.fileExists(atPath: destination.path) {
                try backUp(destination, as: name + "/" + source.lastPathComponent)
                try files.removeItem(at: destination)
            }
            try files.moveItem(at: staged, to: destination)
        }
    }

    private func copySettings(to defaults: UserDefaults) throws {
        let source = settingsURL(logicalGroup, in: homeURL)
        guard files.fileExists(atPath: source.path) else { return }
        guard let values = SignedEntitlements.propertyList(try Data(contentsOf: source)) else {
            throw Failure.unreadableSettings
        }
        let target = settingsURL(signedGroup, in: containerURL)
        if files.fileExists(atPath: target.path) {
            guard let old = SignedEntitlements.propertyList(try Data(contentsOf: target)) else {
                throw Failure.unreadableSettings
            }
            try backUp(target, as: "settings.plist")
            for key in old.keys where values[key] == nil { defaults.removeObject(forKey: key) }
        }
        for (key, value) in values { defaults.set(value, forKey: key) }
        defaults.synchronize()
        let saved = values.keys.reduce(into: [String: Any]()) { $0[$1] = defaults.object(forKey: $1) }
        guard NSDictionary(dictionary: saved).isEqual(NSDictionary(dictionary: values)) else {
            throw Failure.settingsNotSaved
        }
    }

    /// After an interrupted run the first backup holds the original data, so it is kept.
    private func backUp(_ url: URL, as name: String) throws {
        let copy = unfinishedBackupURL.appendingPathComponent(name)
        guard !files.fileExists(atPath: copy.path) else { return }
        try files.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = copy.deletingLastPathComponent().appendingPathComponent(".copying-" + copy.lastPathComponent)
        if files.fileExists(atPath: staged.path) { try files.removeItem(at: staged) }
        try files.copyItem(at: url, to: staged)
        try files.moveItem(at: staged, to: copy)
    }
}
