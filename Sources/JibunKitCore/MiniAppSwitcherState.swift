import Foundation

/// Tracks the ordered list of open mini-app sessions shown in the in-app switcher.
/// The most recently used mini app stays at index 0.
public struct MiniAppSwitcherSessions: Equatable, Sendable {
    public private(set) var ids: [MiniAppID]

    public init(ids: [MiniAppID] = []) {
        var seen = Set<MiniAppID>()
        self.ids = ids.filter { $0.isValid && seen.insert($0).inserted }
    }

    public var isEmpty: Bool { ids.isEmpty }

    /// Records that a mini app was opened or selected, moving it to the front.
    public mutating func recordOpen(_ id: MiniAppID) {
        guard id.isValid else { return }
        ids.removeAll { $0 == id }
        ids.insert(id, at: 0)
    }

    /// Closes a mini app session from the switcher.
    public mutating func close(_ id: MiniAppID) {
        ids.removeAll { $0 == id }
    }

    /// Removes sessions for mini apps that are no longer enabled or registered.
    public mutating func prune(keeping allowedIDs: Set<MiniAppID>) {
        ids.removeAll { !allowedIDs.contains($0) }
    }

    /// Returns sessions visible under the current enabled set and Focus filter.
    public func visibleIDs(enabled: Set<MiniAppID>, isShown: (MiniAppID) -> Bool) -> [MiniAppID] {
        ids.filter { enabled.contains($0) && isShown($0) }
    }
}
