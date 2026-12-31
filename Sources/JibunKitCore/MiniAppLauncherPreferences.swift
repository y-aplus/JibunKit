import Foundation

/// Display mode of the host mini-app launcher.
public enum MiniAppLauncherLayout: String, Codable, CaseIterable, Sendable {
    case list
    case grid
}

/// Action taken when tapping vs. long-pressing the back button inside a mini app.
public enum MiniAppBackButtonAction: String, Codable, CaseIterable, Sendable {
    /// Tap returns to the home launcher; touch and hold opens the app switcher.
    case homeOnTap
    /// Tap opens the app switcher; touch and hold returns to the home launcher.
    case switcherOnTap
}

/// Ordering rule for non-pinned mini apps on the launcher.
public enum MiniAppLauncherSortOrder: String, Codable, CaseIterable, Sendable {
    case custom
    case recent
    case alphabetical
}

/// Host-only launcher preferences (layout, sort order, pinned IDs, custom order).
/// Stores only IDs and display choices, never Feature data.
public struct MiniAppLauncherPreferences: @unchecked Sendable {
    public static let layoutStorageKey = "jibunkit.launcher.layout"
    public static let sortOrderStorageKey = "jibunkit.launcher.sort-order"
    public static let pinnedIDsStorageKey = "jibunkit.launcher.pinned-ids"
    public static let customOrderStorageKey = "jibunkit.launcher.custom-order"
    public static let backButtonActionStorageKey = "jibunkit.launcher.back-button-action"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var layout: MiniAppLauncherLayout {
        get {
            guard let raw = defaults.string(forKey: Self.layoutStorageKey),
                  let parsed = MiniAppLauncherLayout(rawValue: raw) else {
                return .list
            }
            return parsed
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.layoutStorageKey)
        }
    }

    public var sortOrder: MiniAppLauncherSortOrder {
        get {
            guard let raw = defaults.string(forKey: Self.sortOrderStorageKey),
                  let parsed = MiniAppLauncherSortOrder(rawValue: raw) else {
                return .custom
            }
            return parsed
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.sortOrderStorageKey)
        }
    }

    public var backButtonAction: MiniAppBackButtonAction {
        get {
            guard let raw = defaults.string(forKey: Self.backButtonActionStorageKey),
                  let parsed = MiniAppBackButtonAction(rawValue: raw) else {
                return .homeOnTap
            }
            return parsed
        }
        nonmutating set {
            defaults.set(newValue.rawValue, forKey: Self.backButtonActionStorageKey)
        }
    }

    public var pinnedIDs: [MiniAppID] {
        get { readIDs(forKey: Self.pinnedIDsStorageKey) }
        nonmutating set { writeIDs(newValue, forKey: Self.pinnedIDsStorageKey) }
    }

    public var customOrderIDs: [MiniAppID] {
        get { readIDs(forKey: Self.customOrderStorageKey) }
        nonmutating set { writeIDs(newValue, forKey: Self.customOrderStorageKey) }
    }

    public func isPinned(_ id: MiniAppID) -> Bool {
        pinnedIDs.contains(id)
    }

    public func togglePin(_ id: MiniAppID) {
        guard id.isValid else { return }
        var current = pinnedIDs
        if let index = current.firstIndex(of: id) {
            current.remove(at: index)
        } else {
            current.append(id)
        }
        pinnedIDs = current
    }

    /// Updates custom ordering for the given visible unpinned list while
    /// preserving saved positions of any hidden or Focus-filtered IDs.
    public func saveCustomOrder(_ visibleUnpinnedOrder: [MiniAppID]) {
        let visibleSet = Set(visibleUnpinnedOrder)
        let trailingHidden = customOrderIDs.filter { !visibleSet.contains($0) }
        customOrderIDs = visibleUnpinnedOrder + trailingHidden
    }

    /// Updates pinned ordering for the given visible pinned list while
    /// preserving any pinned IDs hidden by Focus or disabled state.
    public func savePinnedOrder(_ visiblePinnedOrder: [MiniAppID]) {
        let visibleSet = Set(visiblePinnedOrder)
        let trailingHidden = pinnedIDs.filter { !visibleSet.contains($0) }
        pinnedIDs = visiblePinnedOrder + trailingHidden
    }

    /// Splits and orders the visible IDs into `(pinned, others)` without
    /// duplicating any ID across sections.
    public func ordered(
        ids: [MiniAppID],
        recent: [MiniAppID],
        titles: [MiniAppID: String]
    ) -> (pinned: [MiniAppID], others: [MiniAppID]) {
        let validSet = Set(ids)
        let pinned = pinnedIDs.filter { validSet.contains($0) }
        let pinnedSet = Set(pinned)
        let remaining = ids.filter { !pinnedSet.contains($0) }

        let orderedOthers: [MiniAppID]
        switch sortOrder {
        case .custom:
            let custom = customOrderIDs.filter { !pinnedSet.contains($0) && validSet.contains($0) }
            let customSet = Set(custom)
            orderedOthers = custom + remaining.filter { !customSet.contains($0) }
        case .recent:
            let recentFiltered = recent.filter { !pinnedSet.contains($0) && validSet.contains($0) }
            let recentSet = Set(recentFiltered)
            orderedOthers = recentFiltered + remaining.filter { !recentSet.contains($0) }
        case .alphabetical:
            orderedOthers = remaining.sorted { lhs, rhs in
                let leftTitle = titles[lhs] ?? lhs.rawValue
                let rightTitle = titles[rhs] ?? rhs.rawValue
                let cmp = leftTitle.localizedStandardCompare(rightTitle)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.rawValue < rhs.rawValue
            }
        }
        return (pinned, orderedOthers)
    }

    private func readIDs(forKey key: String) -> [MiniAppID] {
        var seen = Set<MiniAppID>()
        return (defaults.array(forKey: key) as? [String] ?? [])
            .map(MiniAppID.init(rawValue:))
            .filter { $0.isValid && seen.insert($0).inserted }
    }

    private func writeIDs(_ ids: [MiniAppID], forKey key: String) {
        var seen = Set<MiniAppID>()
        let unique = ids.filter { $0.isValid && seen.insert($0).inserted }
        defaults.set(unique.map(\.rawValue), forKey: key)
    }
}

/// Lightweight snapshot of enabled mini apps published by the host into the
/// shared App Group defaults so the launcher widget can pick and open any app.
public struct MiniAppLauncherEntry: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    public let systemImage: String
    public let tintColorName: String?
    /// Rendered custom symbol, used as a template image. The widget cannot read
    /// the Feature's bundle, so the host publishes the pixels.
    public let iconPNG: Data?

    public init(id: String, title: String, systemImage: String, tintColorName: String? = nil,
                iconPNG: Data? = nil) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.tintColorName = tintColorName
        self.iconPNG = iconPNG
    }
}

public enum MiniAppLauncherCatalog {
    public static let storageKey = "jibunkit.launcher.catalog.v1"

    public static func save(_ entries: [MiniAppLauncherEntry], defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        defaults.set(data, forKey: storageKey)
    }

    public static func load(defaults: UserDefaults) -> [MiniAppLauncherEntry] {
        guard let data = defaults.data(forKey: storageKey),
              let entries = try? JSONDecoder().decode([MiniAppLauncherEntry].self, from: data) else {
            return []
        }
        return entries.filter { MiniAppID($0.id).isValid }
    }
}

/// Deterministic fallback tint name for mini apps that do not declare a custom
/// tint color, keeping icons visually distinct across the launcher and widgets.
public enum MiniAppTintPalette {
    public static let names: [String] = [
        "blue", "indigo", "teal", "green", "orange", "purple", "pink", "mint", "cyan", "red",
    ]

    public static func resolvedName(explicit: String?, for id: MiniAppID) -> String {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           names.contains(explicit) {
            return explicit
        }
        var hash: UInt64 = 14695981039346656037
        for byte in id.rawValue.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return names[Int(hash % UInt64(names.count))]
    }
}
