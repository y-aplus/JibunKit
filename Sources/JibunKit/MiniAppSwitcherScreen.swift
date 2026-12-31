#if os(iOS)
import JibunKitCore
import SwiftUI
import UIKit

/// In-app card switcher modeled after the iOS App Switcher.
/// Tapping any card opens that mini app, swiping a card upward closes its
/// session, and tapping the empty background returns to the home launcher.
struct MiniAppSwitcherScreen: View {
    let apps: [MiniAppDefinition]
    let snapshots: MiniAppSnapshotStore
    let isLocked: @MainActor (MiniAppID) -> Bool
    let onOpen: @MainActor (MiniAppID) -> Void
    let onClose: @MainActor (MiniAppID) -> Void
    let onGoHome: @MainActor () -> Void

    var body: some View {
        GeometryReader { proxy in
            let cardWidth = min(max(proxy.size.width * 0.72, 236), 340)
            let cardHeight = min(max(proxy.size.height * 0.60, 320), 560)
            let horizontalInset = max((proxy.size.width - cardWidth) / 2, 16)

            ZStack {
                Color(uiColor: .systemGroupedBackground)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onGoHome)
                    .accessibilityIdentifier("switcher.background")

                VStack(spacing: 20) {
                    Spacer(minLength: 16)

                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 18) {
                            ForEach(apps) { miniApp in
                                SwitcherCardView(
                                    miniApp: miniApp,
                                    snapshot: isLocked(miniApp.id) ? nil : snapshots.image(for: miniApp.id),
                                    isLocked: isLocked(miniApp.id),
                                    cardWidth: cardWidth,
                                    cardHeight: cardHeight,
                                    onOpen: { onOpen(miniApp.id) },
                                    onClose: { onClose(miniApp.id) }
                                )
                                .scrollTransition(.interactive, axis: .horizontal) { content, phase in
                                    content
                                        .scaleEffect(phase.isIdentity ? 1.0 : 0.90)
                                        .opacity(phase.isIdentity ? 1.0 : 0.86)
                                }
                            }
                        }
                        .scrollTargetLayout()
                        .padding(.vertical, 12)
                    }
                    .scrollTargetBehavior(.viewAligned)
                    .contentMargins(.horizontal, horizontalInset, for: .scrollContent)
                    .onTapGesture(perform: onGoHome)

                    Spacer(minLength: 8)

                    Button(action: onGoHome) {
                        Label("Home Screen", systemImage: "square.grid.2x2")
                            .font(.subheadline.weight(.medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(.regularMaterial, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("switcher.home")
                    .padding(.bottom, 12)
                }
            }
        }
        .toolbar(.hidden, for: .navigationBar)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("switcher.screen")
    }
}

private struct SwitcherCardView: View {
    private enum DragAxis {
        case horizontal
        case vertical
    }

    let miniApp: MiniAppDefinition
    let snapshot: UIImage?
    let isLocked: Bool
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let onOpen: @MainActor () -> Void
    let onClose: @MainActor () -> Void

    @State private var verticalOffset: CGFloat = 0
    @State private var dragAxis: DragAxis?
    @State private var isDismissing = false

    var body: some View {
        let tint = MiniAppAppearance.color(for: miniApp)
        let dismissProgress = min(max(Double(-verticalOffset / (cardHeight * 0.85)), 0), 1)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                MiniAppAppearance.iconBadge(for: miniApp, size: 26, cornerRadius: 6)
                Text(verbatim: miniApp.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4)

            ZStack {
                if isLocked {
                    lockedPlaceholder(tint: tint)
                } else if let snapshot {
                    Image(uiImage: snapshot)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: cardWidth, height: cardHeight, alignment: .top)
                        .clipped()
                } else {
                    splashPlaceholder(tint: tint)
                }
            }
            .frame(width: cardWidth, height: cardHeight)
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .strokeBorder(.primary.opacity(0.08), lineWidth: 0.75)
            }
            .shadow(color: .black.opacity(0.18), radius: 18, x: 0, y: 10)
        }
        .frame(width: cardWidth)
        .offset(y: verticalOffset)
        .opacity(1.0 - dismissProgress * 0.85)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isDismissing else { return }
            onOpen()
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 12)
                .onChanged { value in
                    guard !isDismissing else { return }
                    if dragAxis == nil {
                        let horizontal = abs(value.translation.width)
                        let vertical = abs(value.translation.height)
                        if vertical > horizontal * 1.25 && value.translation.height < 0 {
                            dragAxis = .vertical
                        } else if horizontal > 6 || value.translation.height > 6 {
                            dragAxis = .horizontal
                        }
                    }
                    guard dragAxis == .vertical else { return }
                    verticalOffset = min(0, value.translation.height)
                }
                .onEnded { value in
                    defer { dragAxis = nil }
                    guard dragAxis == .vertical, !isDismissing else { return }
                    if value.translation.height < -110 || value.predictedEndTranslation.height < -180 {
                        dismissCard()
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                            verticalOffset = 0
                        }
                    }
                }
        )
        .contextMenu {
            Button(role: .destructive, action: dismissCard) {
                Label("Close", systemImage: "xmark")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text(verbatim: miniApp.title))
        .accessibilityHint("Swipe up to close, or double-tap to open.")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("switcher.card.\(miniApp.id.rawValue)")
        .accessibilityAction(named: String(localized: "Close")) {
            dismissCard()
        }
    }

    private func dismissCard() {
        guard !isDismissing else { return }
        isDismissing = true
        let feedback = UIImpactFeedbackGenerator(style: .light)
        feedback.impactOccurred()
        withAnimation(.easeOut(duration: 0.2)) {
            verticalOffset = -(cardHeight + 160)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            onClose()
        }
    }

    private func lockedPlaceholder(tint: Color) -> some View {
        ZStack {
            Color(uiColor: .secondarySystemGroupedBackground)
            VStack(spacing: 14) {
                ZStack(alignment: .bottomTrailing) {
                    MiniAppAppearance.iconBadge(for: miniApp, size: 64, cornerRadius: 16)
                    Image(systemName: "lock.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(6)
                        .background(tint, in: Circle())
                        .overlay(Circle().stroke(Color(uiColor: .secondarySystemGroupedBackground), lineWidth: 2))
                        .offset(x: 6, y: 6)
                }
                Text(verbatim: miniApp.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text("Locked")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .padding(24)
        }
    }

    private func splashPlaceholder(tint: Color) -> some View {
        ZStack {
            LinearGradient(
                colors: [
                    tint.opacity(0.18),
                    Color(uiColor: .secondarySystemGroupedBackground),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(spacing: 14) {
                MiniAppAppearance.iconBadge(for: miniApp, size: 68, cornerRadius: 17)
                Text(verbatim: miniApp.title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                if let subtitle = miniApp.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
            .padding(24)
        }
    }
}
#endif
