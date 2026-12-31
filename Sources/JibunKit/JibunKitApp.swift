#if os(iOS)
import Foundation
import SwiftUI
import JibunKitCore
import CoreSpotlight
import WidgetKit

@main
struct JibunKitApp: App {
    @UIApplicationDelegateAdaptor(NotificationAppDelegate.self)
    private var notificationAppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var lifecycle = MiniAppRegistry.makeLifecycleDispatcher()

    init() {
        #if DEBUG
        // Tools/smoke-test.py asks a Simulator build which mini apps to open.
        if CommandLine.arguments.contains("-JibunKitListMiniApps") {
            print("jibunkit-smoke-capabilities\tready-marker")
            for definition in MiniAppRegistry.all {
                print("jibunkit-mini-app\t\(definition.id.rawValue)\t\(definition.title)")
            }
            fflush(nil)
            exit(0)
        }
        #endif
    }

    var body: some Scene {
        WindowGroup {
            MiniAppSceneRoot()
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active:
                lifecycle.update(.active)
                MiniAppRegistry.publishLauncherCatalog()
                WidgetCenter.shared.reloadTimelines(ofKind: "JibunKitLauncherWidget")
                // The system calls the filter's perform when a Focus changes;
                // reading the current filter also covers a missed call.
                Task {
                    guard let current = try? await JibunKitFocusFilter.current else { return }
                    await MiniAppRegistry.applyFocus(current.shownIDs)
                }
            case .inactive: lifecycle.update(.inactive)
            case .background: lifecycle.update(.background)
            @unknown default: break
            }
        }
    }
}

/// State is instantiated inside WindowGroup's view hierarchy, once per window.
private struct MiniAppSceneRoot: View {
    @State private var navigation = AppNavigation()
    @SceneStorage("jibunkit.selected-mini-app") private var restoredOwner: String?
    @State private var registration: UUID?
    @State private var activity = MiniAppRegistry.makeSceneActivityDispatcher()
    @State private var activityConnectionID: UUID?
    @State private var lockCover = MiniAppLockCover()
    @State private var windowConnection = MiniAppWindowConnectionBridge(registry: AppSceneRouting.windows)
    @Environment(\.scenePhase) private var scenePhase

    private var activityPhase: MiniAppSceneActivity.Phase {
        switch scenePhase {
        case .active: .active
        case .background: .background
        default: .inactive
        }
    }

    var body: some View {
        MiniAppListScreen(navigation: navigation)
            .environment(\.miniAppConsentStore, MiniAppRegistry.consents)
            .environment(\.miniAppSceneActivityID, activityConnectionID)
            .environment(\.miniAppWindowRegistry, AppSceneRouting.windows)
            .environment(\.miniAppWindowConnection, windowConnection.connection)
            // SwiftUI delivers this URL to a particular scene; keep that target.
            .onOpenURL { navigation.openURL($0) }
            .onContinueUserActivity(CSSearchableItemActionType) { userActivity in
                // SwiftUI selected this scene; do not broadcast or select a
                // different window through the process notification router.
                if let route = MiniAppSpotlightRoute.resolve(userActivity, registeredIDs: MiniAppRegistry.registeredIDs) {
                    navigation.open(route)
                }
            }
            .onContinueUserActivity(CSQueryContinuationActionType) { userActivity in
                if let query = MiniAppSearchContinuation.query(from: userActivity) {
                    navigation.continueSearch(query)
                }
            }
            .modifier(FeatureUserActivityRouting(
                types: MiniAppUserActivityRouter.activityTypes(MiniAppRegistry.userActivityRegistrations(MiniAppRegistry.all))
            ) { navigation.continueUserActivity($0) })
            .background(MiniAppSceneConnection(connect: {
                activity.connect(phase: activityPhase, selectedID: navigation.activeID)
                activityConnectionID = activity.connectionID
                guard registration == nil else { return }
                registration = AppSceneRouting.shared.register(isActive: scenePhase == .active) { [weak navigation] route in
                    navigation?.openNotificationRoute(route)
                }
            }, disconnect: {
                activity.disconnect()
                activityConnectionID = nil
                windowConnection.disconnect()
                lockCover.disconnect()
                navigation.snapshots.detach()
                if let registration { AppSceneRouting.shared.unregister(registration) }
                registration = nil
            }, connectScene: { scene in
                lockCover.connect(scene: scene, navigation: navigation)
                navigation.snapshots.attach(scene: scene)
                windowConnection.connect(scene: scene, navigation: navigation,
                    phase: activityPhase, selectedID: navigation.activeID)
            }))
            .onChange(of: scenePhase) { _, phase in
                activity.update(phase: activityPhase, selectedID: navigation.activeID)
                windowConnection.update(phase: activityPhase, selectedID: navigation.activeID)
                if let registration { AppSceneRouting.shared.update(registration, isActive: phase == .active) }
            }
            .onChange(of: navigation.activeID) { _, selectedID in
                restoredOwner = selectedID?.rawValue
                UserDefaults.standard.set(selectedID?.rawValue, forKey: CrashReportStore.lastMiniAppKey)
                activity.update(phase: activityPhase, selectedID: selectedID)
                windowConnection.update(phase: activityPhase, selectedID: selectedID)
            }
            .onChange(of: restoredOwner, initial: true) { _, restoredOwner in
                #if DEBUG
                if CommandLine.arguments.contains("-JibunKitSmokeReady")
                    || CommandLine.arguments.contains("-JibunKitOpenMiniApp") {
                    return
                }
                #endif
                guard navigation.activeID == nil, let restoredOwner else { return }
                let candidate = MiniAppID(restoredOwner)
                guard MiniAppRegistry.registeredIDs.contains(candidate) else {
                    // A rejected selection must not survive until this owner
                    // is enabled or introduced again in a later process.
                    self.restoredOwner = nil
                    return
                }
                navigation.open(candidate)
            }
            #if DEBUG
            // Tools/smoke-test.py opens one mini app per launch; a URL would
            // first ask whether to open JibunKit.
            .task {
                let arguments = CommandLine.arguments
                let smokeReady = arguments.contains("-JibunKitSmokeReady")
                let target: String
                if let index = arguments.firstIndex(of: "-JibunKitOpenMiniApp"), index + 1 < arguments.count {
                    target = arguments[index + 1]
                    navigation.open(MiniAppID(target))
                } else {
                    target = "home"
                    if smokeReady {
                        navigation.showList()
                    }
                }
                if smokeReady {
                    await Self.emitSmokeReady(target: target)
                }
            }
            #endif
    }

    #if DEBUG
    @MainActor
    private static func emitSmokeReady(target: String) async {
        // Yield across two main-runloop turns so SwiftUI finishes evaluating
        // the mounted root/mini-app view and initial layout before signaling ready.
        await Task.yield()
        for _ in 0..<2 {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.async {
                    continuation.resume()
                }
            }
        }
        guard !Task.isCancelled else { return }
        print("jibunkit-smoke-ready\t\(target)")
        fflush(nil)
    }
    #endif
}

/// SwiftUI needs one handler per activity type; the types come from Features.
private struct FeatureUserActivityRouting: ViewModifier {
    let types: [String]
    let handle: @MainActor (NSUserActivity) -> Void

    func body(content: Content) -> some View {
        types.reduce(AnyView(content)) { view, type in
            AnyView(view.onContinueUserActivity(type) { handle($0) })
        }
    }
}
#endif
