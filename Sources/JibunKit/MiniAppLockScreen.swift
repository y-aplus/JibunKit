#if os(iOS)
import JibunKitCore
import LocalAuthentication
import SwiftUI
import UIKit
#if DEBUG && targetEnvironment(simulator)
import notify
#endif

/// Face ID or Touch ID, then the passcode, as iOS offers them.
@MainActor
enum MiniAppLockAuthentication {
    /// The prompt on screen. A newer request replaces it, for example when a
    /// notification opens another locked mini app.
    private static var current: LAContext?

    static func request(_ reason: String) async -> MiniAppLockResult {
        #if DEBUG && targetEnvironment(simulator)
        if UserDefaults.standard.bool(forKey: "JibunKitSimulatedUnlock") { return await simulatedRequest() }
        #endif
        current?.invalidate()
        let context = LAContext()
        current = context
        defer { if current === context { current = nil } }
        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { @Sendable success, error in
                continuation.resume(returning: success ? .success : result(for: error))
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    /// UI tests can't answer the system prompt, so they post this instead.
    private static func simulatedRequest() async -> MiniAppLockResult {
        var token: Int32 = 0
        var posted: Int32 = 0
        notify_register_check("com.jibunkit.debug.unlock", &token)
        defer { notify_cancel(token) }
        // The first check always reports a change.
        notify_check(token, &posted)
        for _ in 0..<600 {
            try? await Task.sleep(for: .milliseconds(100))
            notify_check(token, &posted)
            if posted != 0 { return .success }
        }
        return .cancelled
    }
    #endif

    static func unlock(_ id: MiniAppID) async -> MiniAppLockResult {
        let title = MiniAppRegistry.all.first { $0.id == id }?.title ?? id.rawValue
        return await request(String(localized: "Open \(title)"))
    }

    nonisolated private static func result(for error: (any Error)?) -> MiniAppLockResult {
        switch (error as? LAError)?.code {
        case .userCancel, .appCancel, .systemCancel, .notInteractive: .cancelled
        case .passcodeNotSet: .passcodeNotSet
        default: .failed(error?.localizedDescription ?? "")
        }
    }

    /// nil when there is nothing to tell the owner.
    static func message(for result: MiniAppLockResult) -> String? {
        switch result {
        case .success, .cancelled: nil
        case .passcodeNotSet: String(localized: "This device has no passcode. Set one in the Settings app, then try again.")
        case .failed(let reason): String(localized: "Couldn’t confirm it’s you. \(reason)")
        }
    }
}

/// Shown instead of a locked mini app, and over it while it is hidden.
struct MiniAppLockScreen: View {
    let miniApp: MiniAppDefinition
    let session: MiniAppLockSession
    /// Set where the navigation bar and its button aren't visible.
    var showList: (@MainActor () -> Void)?

    var body: some View {
        ContentUnavailableView {
            Label { Text(verbatim: miniApp.title) } icon: { Image(systemName: "lock.fill") }
        } description: {
            if session.cover != .privacy {
                Text("This mini app is locked.")
                if let failure = session.failure.flatMap(MiniAppLockAuthentication.message) {
                    Text(failure).accessibilityIdentifier("lock.failure")
                }
            }
        } actions: {
            if session.cover != .privacy {
                Button("Unlock") { session.unlock() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.isAuthenticating)
                    .accessibilityIdentifier("lock.unlock")
                if let showList {
                    Button("All Mini Apps") { showList() }
                        .accessibilityIdentifier("lock.list")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

/// Covers one window, including the sheets and alerts a mini app presents,
/// which an overlay in the host's own view can't. It follows UIKit's scene
/// notifications because the cover has to be up before the app switcher's picture.
@MainActor
final class MiniAppLockCover: NSObject {
    private weak var scene: UIWindowScene?
    private weak var navigation: AppNavigation?
    private weak var coveredKeyWindow: UIWindow?
    private var window: UIWindow?
    private var coveredID: MiniAppID?
    private var removal: Task<Void, Never>?

    func connect(scene: UIWindowScene, navigation: AppNavigation) {
        disconnect()
        self.scene = scene
        self.navigation = navigation
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(activated), name: UIScene.didActivateNotification, object: scene)
        center.addObserver(self, selector: #selector(deactivates), name: UIScene.willDeactivateNotification, object: scene)
        center.addObserver(self, selector: #selector(backgrounded), name: UIScene.didEnterBackgroundNotification, object: scene)
        navigation.lock.onChange = { [weak self] in self?.update() }
        if scene.activationState == .foregroundActive { navigation.lock.didBecomeActive() } else { update() }
    }

    func disconnect() {
        NotificationCenter.default.removeObserver(self)
        navigation?.lock.onChange = nil
        remove()
        scene = nil
        navigation = nil
    }

    @objc private func activated(_ notification: Notification) { navigation?.lock.didBecomeActive() }
    @objc private func deactivates(_ notification: Notification) { navigation?.lock.willResignActive() }
    @objc private func backgrounded(_ notification: Notification) { navigation?.lock.didEnterBackground() }

    private func update() {
        guard let scene, let navigation else { return }
        let cover = navigation.lock.cover
        if cover != .none, let id = navigation.lock.selectedID,
           let miniApp = MiniAppRegistry.all.first(where: { $0.id == id }) {
            show(miniApp, navigation: navigation, in: scene)
            if cover == .locked { takeInput(in: scene) }
        } else if window != nil {
            // An unlocked mini app reappears at once. A mini app that was left
            // stays covered until its sheets are gone.
            if coveredID == navigation.lock.selectedID, navigation.lock.showsContent { remove() }
            else { removeAfterDismissal(in: scene) }
        }
    }

    private func show(_ miniApp: MiniAppDefinition, navigation: AppNavigation, in scene: UIWindowScene) {
        removal?.cancel()
        removal = nil
        guard window == nil || coveredID != miniApp.id else { return }
        let window = self.window ?? UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.accessibilityViewIsModal = true
        window.rootViewController = UIHostingController(rootView: MiniAppLockScreen(
            miniApp: miniApp, session: navigation.lock, showList: { [weak navigation] in navigation?.showList() }))
        self.window = window
        coveredID = miniApp.id
        window.isHidden = false
        window.layoutIfNeeded()
        for other in scene.windows where other !== window { other.accessibilityElementsHidden = true }
    }

    /// A hardware keyboard must not reach the hidden screen.
    private func takeInput(in scene: UIWindowScene) {
        guard let window, !window.isKeyWindow else { return }
        for other in scene.windows where other !== window {
            if other.isKeyWindow { coveredKeyWindow = other }
            other.endEditing(true)
        }
        window.makeKey()
    }

    private func removeAfterDismissal(in scene: UIWindowScene) {
        guard removal == nil else { return }
        removal = Task { [weak self, weak scene] in
            // SwiftUI removes the old screen in its next update, and a sheet
            // takes its dismissal animation. A host sheet may follow, so don't wait forever.
            for attempt in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                guard !Task.isCancelled, let self else { return }
                let presents = scene?.windows.contains {
                    $0 !== self.window && $0.rootViewController?.presentedViewController != nil
                } ?? false
                if attempt > 0, !presents { break }
            }
            self?.remove()
        }
    }

    private func remove() {
        removal?.cancel()
        removal = nil
        guard let window else { return }
        self.window = nil
        coveredID = nil
        for other in scene?.windows ?? [] where other !== window { other.accessibilityElementsHidden = false }
        if window.isKeyWindow { coveredKeyWindow?.makeKey() }
        coveredKeyWindow = nil
        window.isHidden = true
        window.rootViewController = nil
    }
}
#endif
