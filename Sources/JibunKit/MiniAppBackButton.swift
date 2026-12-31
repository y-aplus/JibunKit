#if os(iOS)
import SwiftUI
import UIKit

/// Navigation bar back button that directly performs distinct actions on tap
/// and on touch-and-hold without presenting a menu.
struct MiniAppBackButton: UIViewRepresentable {
    let accessibilityLabelText: String
    let accessibilityHintText: String
    let longPressActionTitle: String
    let onTap: @MainActor () -> Void
    let onLongPress: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTap: onTap, onLongPress: onLongPress)
    }

    func makeUIView(context: Context) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.image = UIImage(
            systemName: "chevron.left",
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 17, weight: .semibold)
        )
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 4, bottom: 6, trailing: 10)

        let button = UIButton(configuration: configuration)
        button.accessibilityIdentifier = "miniapp.back-to-list"
        button.accessibilityTraits = [.button]
        button.addTarget(context.coordinator, action: #selector(Coordinator.handleTap), for: .touchUpInside)

        let longPress = UILongPressGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleLongPress(_:))
        )
        longPress.minimumPressDuration = 0.45
        longPress.cancelsTouchesInView = true
        button.addGestureRecognizer(longPress)

        updateAccessibility(on: button, coordinator: context.coordinator)
        return button
    }

    func updateUIView(_ uiView: UIButton, context: Context) {
        context.coordinator.onTap = onTap
        context.coordinator.onLongPress = onLongPress
        updateAccessibility(on: uiView, coordinator: context.coordinator)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        let intrinsic = uiView.intrinsicContentSize
        return CGSize(width: max(intrinsic.width, 32), height: max(intrinsic.height, 32))
    }

    private func updateAccessibility(on button: UIButton, coordinator: Coordinator) {
        button.accessibilityLabel = accessibilityLabelText
        button.accessibilityHint = accessibilityHintText
        button.accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: longPressActionTitle) { [weak coordinator] _ in
                Task { @MainActor [weak coordinator] in
                    coordinator?.triggerLongPress()
                }
                return true
            }
        ]
    }

    @MainActor
    final class Coordinator: NSObject {
        var onTap: @MainActor () -> Void
        var onLongPress: @MainActor () -> Void

        init(onTap: @escaping @MainActor () -> Void, onLongPress: @escaping @MainActor () -> Void) {
            self.onTap = onTap
            self.onLongPress = onLongPress
        }

        @objc func handleTap() {
            onTap()
        }

        @objc func handleLongPress(_ gesture: UILongPressGestureRecognizer) {
            guard gesture.state == .began else { return }
            triggerLongPress()
        }

        func triggerLongPress() {
            let feedback = UIImpactFeedbackGenerator(style: .medium)
            feedback.impactOccurred()
            onLongPress()
        }
    }
}
#endif
