#if os(iOS)
import JibunKitCore
import Observation
import UIKit

/// In-memory preview snapshots for the in-app switcher, scoped to one window scene.
/// Locked mini apps are never captured, and snapshots are dropped on memory pressure.
@MainActor
@Observable
final class MiniAppSnapshotStore {
    private(set) var images: [MiniAppID: UIImage] = [:]
    @ObservationIgnored private weak var scene: UIWindowScene?
    @ObservationIgnored private var memoryWarningTask: Task<Void, Never>?

    func attach(scene: UIWindowScene) {
        self.scene = scene
        memoryWarningTask?.cancel()
        memoryWarningTask = Task { [weak self] in
            for await _ in NotificationCenter.default.notifications(
                named: UIApplication.didReceiveMemoryWarningNotification
            ) {
                guard !Task.isCancelled else { break }
                self?.removeAll()
            }
        }
    }

    func detach() {
        memoryWarningTask?.cancel()
        memoryWarningTask = nil
        scene = nil
    }

    func image(for id: MiniAppID) -> UIImage? {
        images[id]
    }

    func capture(for id: MiniAppID) {
        guard let window = targetWindow,
              window.bounds.width > 0,
              window.bounds.height > 0 else { return }
        let bounds = window.bounds
        let format = UIGraphicsImageRendererFormat()
        // Cap scale at 2x to keep switcher preview memory modest on 3x devices.
        format.scale = min(window.traitCollection.displayScale, 2.0)
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
        let snapshot = renderer.image { _ in
            window.drawHierarchy(in: bounds, afterScreenUpdates: false)
        }
        images[id] = snapshot
    }

    func remove(_ id: MiniAppID) {
        images.removeValue(forKey: id)
    }

    func prune(keeping allowedIDs: Set<MiniAppID>) {
        images = images.filter { allowedIDs.contains($0.key) }
    }

    func removeLocked(isLocked: (MiniAppID) -> Bool) {
        images = images.filter { !isLocked($0.key) }
    }

    func removeAll() {
        images.removeAll()
    }

    private var targetWindow: UIWindow? {
        guard let scene else { return nil }
        let normalWindows = scene.windows.filter { $0.windowLevel == .normal && !$0.isHidden }
        return normalWindows.first(where: \.isKeyWindow)
            ?? normalWindows.first
            ?? scene.windows.first(where: { !$0.isHidden })
    }
}
#endif
