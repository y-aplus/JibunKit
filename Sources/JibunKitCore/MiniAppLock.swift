import Foundation
#if os(iOS)
import Observation
#endif

/// The mini apps the owner chose to open only after Face ID, Touch ID or the
/// passcode. This is a privacy screen in front of a mini app's own screens. It
/// doesn't encrypt data and doesn't restrict other Features' code.
#if os(iOS)
@Observable
#endif
@MainActor
public final class MiniAppLockStore {
    public nonisolated static let defaultStorageKey = "jibunkit.lock.ids"

    #if os(iOS)
    @ObservationIgnored
    #endif
    private let defaults: UserDefaults
    #if os(iOS)
    @ObservationIgnored
    #endif
    private let storageKey: String
    public private(set) var lockedIDs: Set<MiniAppID>

    public init(defaults: UserDefaults, storageKey: String = MiniAppLockStore.defaultStorageKey) {
        self.defaults = defaults
        self.storageKey = storageKey
        lockedIDs = Set((defaults.stringArray(forKey: storageKey) ?? []).map { MiniAppID($0) }.filter(\.isValid))
    }

    public func isLocked(_ id: MiniAppID) -> Bool { lockedIDs.contains(id) }

    /// The caller authenticates the owner first, for turning it on and off.
    public func setLocked(_ locked: Bool, for id: MiniAppID) {
        guard id.isValid, lockedIDs.contains(id) != locked else { return }
        if locked { lockedIDs.insert(id) } else { lockedIDs.remove(id) }
        defaults.set(lockedIDs.map(\.rawValue).sorted(), forKey: storageKey)
    }
}

public enum MiniAppLockResult: Equatable, Sendable {
    case success
    case cancelled
    /// The device has no passcode, so nobody can be authenticated.
    case passcodeNotSet
    case failed(String)
}

/// What one window shows of the mini app it has open. The host tells it which
/// mini app is selected and when the window stops being in front.
///
/// Before the first unlock the mini app's screen isn't created. After it, the
/// screen stays, so leaving JibunKit doesn't lose unsaved input, and a cover
/// hides it. Selecting another mini app or the list ends the unlock.
#if os(iOS)
@Observable
#endif
@MainActor
public final class MiniAppLockSession {
    public enum Cover: Equatable, Sendable {
        case none
        /// Hides the screen while JibunKit isn't in front, such as in the app switcher.
        case privacy
        /// Asks for authentication.
        case locked
    }

    public typealias Authenticate = @MainActor (MiniAppID) async -> MiniAppLockResult

    public private(set) var selectedID: MiniAppID?
    public private(set) var isAuthenticating = false
    /// Why the last attempt didn't unlock. nil after a cancellation.
    public private(set) var failure: MiniAppLockResult?
    private var isUnlocked = false
    private var hasOpened = false
    private var isActive = false

    #if os(iOS)
    @ObservationIgnored
    #endif
    private let store: MiniAppLockStore
    #if os(iOS)
    @ObservationIgnored
    #endif
    private let authenticate: Authenticate
    /// Called synchronously, before iOS takes the app switcher's picture.
    #if os(iOS)
    @ObservationIgnored
    #endif
    public var onChange: (@MainActor () -> Void)?
    #if os(iOS)
    @ObservationIgnored
    #endif
    private var attempt: UUID?
    #if os(iOS)
    @ObservationIgnored
    #endif
    private var asked = false

    public init(store: MiniAppLockStore, authenticate: @escaping Authenticate) {
        self.store = store
        self.authenticate = authenticate
    }

    private var requiresUnlock: Bool { selectedID.map(store.isLocked) ?? false }

    /// Whether the selected mini app's screen may exist.
    public var showsContent: Bool { !requiresUnlock || hasOpened }

    public var cover: Cover {
        guard requiresUnlock, hasOpened else { return .none }
        if !isUnlocked { return .locked }
        return isActive ? .none : .privacy
    }

    /// Selecting the open mini app again, as a link to it does, changes nothing.
    public func select(_ id: MiniAppID?) {
        guard id != selectedID else { return }
        selectedID = id
        hasOpened = false
        relock()
        changed()
    }

    public func didBecomeActive() {
        isActive = true
        changed()
    }

    /// Also happens under a system prompt or Control Center, so it only covers.
    public func willResignActive() {
        isActive = false
        changed()
    }

    public func didEnterBackground() {
        isActive = false
        relock()
        changed()
    }

    public func unlock() {
        guard requiresUnlock, !isUnlocked, attempt == nil, let id = selectedID else { return }
        let current = UUID()
        attempt = current
        asked = true
        isAuthenticating = true
        failure = nil
        Task {
            let result = await authenticate(id)
            // The mini app was left, or JibunKit was, while iOS was asking.
            guard attempt == current else { return }
            attempt = nil
            isAuthenticating = false
            switch result {
            case .success:
                isUnlocked = true
                hasOpened = true
            case .cancelled: break
            case .passcodeNotSet, .failed: failure = result
            }
            changed()
        }
    }

    private func relock() {
        isUnlocked = false
        attempt = nil
        asked = false
        isAuthenticating = false
        failure = nil
    }

    /// Asks once by itself. After a cancellation the owner uses the button.
    private func changed() {
        if isActive, !asked { unlock() }
        onChange?()
    }
}
