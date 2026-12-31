#if os(iOS)
import JibunKitCore
import Observation
import SwiftUI
import UIKit

@MainActor
@Observable
private final class LauncherState {
    private let preferences: MiniAppLauncherPreferences
    var layout: MiniAppLauncherLayout
    var sortOrder: MiniAppLauncherSortOrder
    var backButtonAction: MiniAppBackButtonAction
    var pinnedIDs: [MiniAppID]
    var customOrderIDs: [MiniAppID]

    init(preferences: MiniAppLauncherPreferences = MiniAppLauncherPreferences()) {
        self.preferences = preferences
        self.layout = preferences.layout
        self.sortOrder = preferences.sortOrder
        self.backButtonAction = preferences.backButtonAction
        self.pinnedIDs = preferences.pinnedIDs
        self.customOrderIDs = preferences.customOrderIDs
    }

    func setLayout(_ next: MiniAppLauncherLayout) {
        layout = next
        preferences.layout = next
    }

    func setSortOrder(_ next: MiniAppLauncherSortOrder) {
        sortOrder = next
        preferences.sortOrder = next
    }

    func setBackButtonAction(_ next: MiniAppBackButtonAction) {
        backButtonAction = next
        preferences.backButtonAction = next
    }

    func isPinned(_ id: MiniAppID) -> Bool {
        pinnedIDs.contains(id)
    }

    func togglePin(_ id: MiniAppID) {
        preferences.togglePin(id)
        pinnedIDs = preferences.pinnedIDs
    }

    func movePinned(from source: IndexSet, to destination: Int, current: [MiniAppDefinition]) {
        var ids = current.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        preferences.savePinnedOrder(ids)
        pinnedIDs = preferences.pinnedIDs
    }

    func moveOthers(from source: IndexSet, to destination: Int, current: [MiniAppDefinition]) {
        var ids = current.map(\.id)
        ids.move(fromOffsets: source, toOffset: destination)
        preferences.saveCustomOrder(ids)
        customOrderIDs = preferences.customOrderIDs
        if sortOrder != .custom {
            setSortOrder(.custom)
        }
    }

    func ordered(_ definitions: [MiniAppDefinition], recent: [MiniAppID]) -> (pinned: [MiniAppDefinition], others: [MiniAppDefinition]) {
        let byID = Dictionary(definitions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let titles = Dictionary(definitions.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        let result = preferences.ordered(ids: definitions.map(\.id), recent: recent, titles: titles)
        return (
            result.pinned.compactMap { byID[$0] },
            result.others.compactMap { byID[$0] }
        )
    }
}

struct MiniAppListScreen: View {
    @Bindable var navigation: AppNavigation
    @State private var launcherState = LauncherState()
    @State private var searchText = ""
    @State private var windowError: String?
    @State private var shortcutGuideApp: MiniAppDefinition?
    @State private var editMode: EditMode = .inactive
    @State private var recentSnapshot: [MiniAppID] = MiniAppRegistry.recentUsage.ids

    /// Enabled Features the current Focus shows.
    private var shownApps: [MiniAppDefinition] {
        MiniAppRegistry.enabled.filter { MiniAppRegistry.focus.isShown($0.id) }
    }

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingApps: [MiniAppDefinition] {
        guard !trimmedSearch.isEmpty else { return shownApps }
        return shownApps.filter {
            $0.title.localizedStandardContains(trimmedSearch)
                || $0.id.rawValue.localizedStandardContains(trimmedSearch)
                || ($0.subtitle?.localizedStandardContains(trimmedSearch) ?? false)
        }
    }

    private var orderedApps: (pinned: [MiniAppDefinition], others: [MiniAppDefinition]) {
        launcherState.ordered(shownApps, recent: recentSnapshot)
    }

    private var switcherApps: [MiniAppDefinition] {
        let byID = Dictionary(shownApps.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return navigation.visibleSwitcherIDs.compactMap { byID[$0] }
    }

    private var backButtonLabel: String {
        switch launcherState.backButtonAction {
        case .homeOnTap: String(localized: "Mini Apps")
        case .switcherOnTap: String(localized: "App Switcher")
        }
    }

    private var backButtonHint: String {
        switch launcherState.backButtonAction {
        case .homeOnTap: String(localized: "Touch and hold to open the app switcher.")
        case .switcherOnTap: String(localized: "Touch and hold to open the home screen.")
        }
    }

    private var backButtonLongPressTitle: String {
        switch launcherState.backButtonAction {
        case .homeOnTap: String(localized: "App Switcher")
        case .switcherOnTap: String(localized: "Home Screen")
        }
    }

    private func handleBackTap() {
        switch launcherState.backButtonAction {
        case .homeOnTap: navigation.showList()
        case .switcherOnTap: navigation.showSwitcher()
        }
    }

    private func handleBackLongPress() {
        switch launcherState.backButtonAction {
        case .homeOnTap: navigation.showSwitcher()
        case .switcherOnTap: navigation.showList()
        }
    }

    var body: some View {
        let owner = navigation.activeID
        let isLocked = !navigation.lock.showsContent
        // Without the Feature's root, nothing can show its path's screens.
        NavigationStack(path: isLocked ? .constant(NavigationPath()) : navigation.pathBinding) {
            // A disabled owner's presenting root stays mounted until the
            // departure acknowledgement; it is no longer an admitted entry.
            if let owner, let miniApp = MiniAppRegistry.all.first(where: { $0.id == owner }) {
                Group {
                    if isLocked {
                        MiniAppLockScreen(miniApp: miniApp, session: navigation.lock)
                    } else if let failure = MiniAppRegistry.launchState.errors[owner] {
                        ContentUnavailableView("Preparation at launch failed", systemImage: "exclamationmark.triangle",
                            description: Text("\(failure)\nFix the registration conditions, then restart the app."))
                            .accessibilityIdentifier("miniapp.launch.error.\(owner.rawValue)")
                    } else {
                        miniApp.makeDestination()
                    }
                }
                    .disabled(!MiniAppRegistry.management.isEnabled(owner))
                    .navigationTitle(miniApp.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        if isLocked || navigation.path.isEmpty {
                            ToolbarItem(placement: .topBarLeading) {
                                // Tap and touch-and-hold navigate directly between
                                // the home launcher and the in-app switcher.
                                // The host keeps the bottom edge free.
                                MiniAppBackButton(
                                    accessibilityLabelText: backButtonLabel,
                                    accessibilityHintText: backButtonHint,
                                    longPressActionTitle: backButtonLongPressTitle,
                                    onTap: handleBackTap,
                                    onLongPress: handleBackLongPress
                                )
                            }
                        }
                    }
            } else if navigation.launcherSurface == .switcher && !switcherApps.isEmpty {
                MiniAppSwitcherScreen(
                    apps: switcherApps,
                    snapshots: navigation.snapshots,
                    isLocked: { MiniAppRegistry.lock.isLocked($0) },
                    onOpen: { navigation.open($0) },
                    onClose: { id in
                        withAnimation(.snappy(duration: 0.25)) {
                            navigation.closeInSwitcher(id)
                        }
                    },
                    onGoHome: {
                        withAnimation(.snappy(duration: 0.25)) {
                            navigation.showList()
                        }
                    }
                )
            } else {
                launcher
            }
        }
        // Feature-local destination types may be identical in different apps.
        // Rebuild the stack for its owner while retaining that owner's path.
        .id(StackIdentity(stack: navigation.stackID, isLocked: isLocked))
        .onChange(of: MiniAppRegistry.registeredIDs) { _, _ in navigation.discardUnavailableOwners() }
        .onChange(of: MiniAppRegistry.lock.lockedIDs) { _, _ in navigation.syncSwitcherState() }
        .onChange(of: MiniAppRegistry.focus.shownIDs) { _, _ in navigation.syncSwitcherState() }
        .onChange(of: navigation.activeID) { _, active in
            if active == nil {
                recentSnapshot = MiniAppRegistry.recentUsage.ids
            }
        }
        .alert("Couldn’t Open a Window", isPresented: Binding(
            get: { windowError != nil }, set: { if !$0 { windowError = nil } }
        )) {
            Button("Close", role: .cancel) { windowError = nil }
        } message: { Text(windowError ?? "") }
        .sheet(item: $shortcutGuideApp) { miniApp in
            MiniAppShortcutSheet(miniApp: miniApp)
        }
        .sheet(item: $navigation.hostSheet, onDismiss: navigation.hostSheetDidDismiss) { sheet in
            switch sheet {
            case .backup: BackupScreen(definitions: MiniAppRegistry.enabled,
                                      lifecycleForDefinition: { MiniAppWindowOwnership.restoreLifecycle(for: $0) },
                                      authorizeExport: Self.authorizeExport)
            case .management: MiniAppManagementScreen()
            case .incoming: MiniAppIncomingScreen(navigation: navigation)
            case .search: MiniAppSearchContinuationScreen(navigation: navigation)
            }
        }
    }

    private struct StackIdentity: Hashable {
        let stack: UUID
        let isLocked: Bool
    }

    /// The exported file isn't encrypted, so it would show a locked mini app's data.
    private static func authorizeExport(_ ids: Set<MiniAppID>) async -> MiniAppLockResult {
        guard ids.contains(where: MiniAppRegistry.lock.isLocked) else { return .success }
        return await MiniAppLockAuthentication.request(String(localized: "Export the data of a locked mini app"))
    }

    @ViewBuilder
    private var launcher: some View {
        Group {
            if launcherState.layout == .grid && trimmedSearch.isEmpty && editMode == .inactive {
                gridLauncher
            } else {
                listLauncher
            }
        }
        .navigationTitle("Mini Apps")
        .toolbar(.visible, for: .navigationBar)
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: trimmedSearch.isEmpty ? .automatic : .always),
            prompt: "Search by app name or ID"
        )
        .overlay {
            if matchingApps.isEmpty && !trimmedSearch.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Manage", systemImage: "slider.horizontal.3") { navigation.requestHostSheet(.management) }
                    .accessibilityIdentifier("management.open")
            }
            ToolbarItem(placement: .topBarTrailing) {
                if editMode == .active {
                    Button("Done") { editMode = .inactive }
                        .accessibilityIdentifier("launcher.reorder.done")
                } else {
                    Menu {
                        Section("Layout") {
                            Button {
                                launcherState.setLayout(.list)
                            } label: {
                                Label("List View", systemImage: launcherState.layout == .list ? "checkmark" : "list.bullet")
                            }
                            .accessibilityIdentifier("launcher.layout.list")
                            Button {
                                launcherState.setLayout(.grid)
                            } label: {
                                Label("Grid View", systemImage: launcherState.layout == .grid ? "checkmark" : "square.grid.2x2")
                            }
                            .accessibilityIdentifier("launcher.layout.grid")
                        }
                        Section("Sort Order") {
                            Button {
                                launcherState.setSortOrder(.custom)
                            } label: {
                                Label("Custom Order", systemImage: launcherState.sortOrder == .custom ? "checkmark" : "line.3.horizontal")
                            }
                            Button {
                                launcherState.setSortOrder(.recent)
                            } label: {
                                Label("Recently Used", systemImage: launcherState.sortOrder == .recent ? "checkmark" : "clock")
                            }
                            Button {
                                launcherState.setSortOrder(.alphabetical)
                            } label: {
                                Label("Name", systemImage: launcherState.sortOrder == .alphabetical ? "checkmark" : "textformat.abc")
                            }
                        }
                        Section("Back Button") {
                            Button {
                                launcherState.setBackButtonAction(.homeOnTap)
                            } label: {
                                Label("Tap: Home, Hold: Switcher", systemImage: launcherState.backButtonAction == .homeOnTap ? "checkmark" : "chevron.left")
                            }
                            .accessibilityIdentifier("launcher.backButton.homeOnTap")
                            Button {
                                launcherState.setBackButtonAction(.switcherOnTap)
                            } label: {
                                Label("Tap: Switcher, Hold: Home", systemImage: launcherState.backButtonAction == .switcherOnTap ? "checkmark" : "square.stack")
                            }
                            .accessibilityIdentifier("launcher.backButton.switcherOnTap")
                        }
                        if shownApps.count > 1 {
                            Button {
                                launcherState.setLayout(.list)
                                launcherState.setSortOrder(.custom)
                                editMode = .active
                            } label: {
                                Label("Reorder Mini Apps", systemImage: "arrow.up.arrow.down")
                            }
                            .accessibilityIdentifier("launcher.reorder")
                        }
                    } label: {
                        Label("View Options", systemImage: launcherState.layout == .grid ? "square.grid.2x2" : "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityIdentifier("launcher.viewOptions")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Backup", systemImage: "externaldrive") { navigation.requestHostSheet(.backup) }
                    .accessibilityIdentifier("backup.open")
            }
            ToolbarItem(placement: .bottomBar) {
                Button("Inbox", systemImage: "tray.and.arrow.down") { navigation.requestHostSheet(.incoming) }
                    .accessibilityIdentifier("incoming.open")
            }
            if !switcherApps.isEmpty {
                ToolbarItem(placement: .bottomBar) {
                    Button("App Switcher", systemImage: "square.stack") {
                        withAnimation(.snappy(duration: 0.25)) {
                            navigation.showSwitcher()
                        }
                    }
                    .accessibilityIdentifier("launcher.switcher.open")
                }
            }
            if UIApplication.shared.supportsMultipleScenes {
                ToolbarItem(placement: .bottomBar) {
                    Button("New Window", systemImage: "rectangle.badge.plus") {
                        MiniAppUIKitWindowSceneRequester().requestWindow(userActivity: nil) {
                            windowError = $0.localizedDescription
                        }
                    }
                    .accessibilityIdentifier("window.new")
                }
            }
        }
    }

    private var listLauncher: some View {
        let sections = orderedApps
        return List {
            if let failure = MiniAppRegistry.launchState.hostError {
                Text("Setup at launch failed: \(failure)").foregroundStyle(.red)
            }
            if !trimmedSearch.isEmpty {
                ForEach(matchingApps) { miniApp in
                    listRow(for: miniApp)
                }
            } else {
                if !sections.pinned.isEmpty {
                    Section("Pinned") {
                        ForEach(sections.pinned) { miniApp in
                            listRow(for: miniApp)
                        }
                        .onMove { source, destination in
                            launcherState.movePinned(from: source, to: destination, current: sections.pinned)
                        }
                    }
                }
                Section {
                    ForEach(sections.others) { miniApp in
                        listRow(for: miniApp)
                    }
                    .onMove { source, destination in
                        launcherState.moveOthers(from: source, to: destination, current: sections.others)
                    }
                } header: {
                    if !sections.pinned.isEmpty {
                        Text("All Mini Apps")
                    }
                }
            }
            if shownApps.count < MiniAppRegistry.enabled.count {
                Section {} footer: {
                    Text("The current Focus hides some mini apps. They still open from links and notifications.")
                        .accessibilityIdentifier("focus.hidden")
                }
            }
        }
        .environment(\.editMode, $editMode)
    }

    private var gridLauncher: some View {
        let sections = orderedApps
        let columns = [
            GridItem(.flexible(), spacing: 12, alignment: .top),
            GridItem(.flexible(), spacing: 12, alignment: .top),
            GridItem(.flexible(), spacing: 12, alignment: .top),
        ]
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if let failure = MiniAppRegistry.launchState.hostError {
                    Text("Setup at launch failed: \(failure)")
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
                if !sections.pinned.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Pinned")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(sections.pinned) { miniApp in
                                gridCard(for: miniApp)
                            }
                        }
                    }
                }
                if !sections.others.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        if !sections.pinned.isEmpty {
                            Text("All Mini Apps")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(sections.others) { miniApp in
                                gridCard(for: miniApp)
                            }
                        }
                    }
                }
                if shownApps.count < MiniAppRegistry.enabled.count {
                    Text("The current Focus hides some mini apps. They still open from links and notifications.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .accessibilityIdentifier("focus.hidden")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .background(Color(uiColor: .systemGroupedBackground))
    }

    private func listRow(for miniApp: MiniAppDefinition) -> some View {
        let isPinned = launcherState.isPinned(miniApp.id)
        return Button { navigation.open(miniApp.id) } label: {
            HStack(spacing: 12) {
                iconBadge(for: miniApp, size: 34, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: miniApp.title)
                        .foregroundStyle(.primary)
                    if let subtitle = miniApp.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let failure = MiniAppRegistry.launchState.errors[miniApp.id] {
                        Text("Preparation failed: \(failure)").font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("miniapp.\(miniApp.id.rawValue)")
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                launcherState.togglePin(miniApp.id)
            } label: {
                if isPinned {
                    Label("Unpin", systemImage: "pin.slash")
                } else {
                    Label("Pin", systemImage: "pin")
                }
            }
            .tint(.orange)
        }
        .contextMenu { miniAppContextMenu(for: miniApp) }
    }

    private func gridCard(for miniApp: MiniAppDefinition) -> some View {
        let isPinned = launcherState.isPinned(miniApp.id)
        return Button { navigation.open(miniApp.id) } label: {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    iconBadge(for: miniApp, size: 60, cornerRadius: 15)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(4)
                            .background(.orange, in: Circle())
                            .offset(x: 5, y: -5)
                    }
                }
                VStack(spacing: 2) {
                    Text(verbatim: miniApp.title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle = miniApp.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                    }
                    if let failure = MiniAppRegistry.launchState.errors[miniApp.id] {
                        Text("Preparation failed: \(failure)")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("miniapp.\(miniApp.id.rawValue)")
        .contextMenu { miniAppContextMenu(for: miniApp) }
    }

    @ViewBuilder
    private func miniAppContextMenu(for miniApp: MiniAppDefinition) -> some View {
        let isPinned = launcherState.isPinned(miniApp.id)
        Button {
            launcherState.togglePin(miniApp.id)
        } label: {
            if isPinned {
                Label("Unpin", systemImage: "pin.slash")
            } else {
                Label("Pin", systemImage: "pin")
            }
        }
        Button {
            shortcutGuideApp = miniApp
        } label: {
            Label("Add to Home Screen", systemImage: "plus.app")
        }
        if let url = MiniAppLink.url(for: miniApp.id) {
            Button {
                UIPasteboard.general.string = url.absoluteString
            } label: {
                Label("Copy Link", systemImage: "link")
            }
        }
    }

    private func iconBadge(for miniApp: MiniAppDefinition, size: CGFloat, cornerRadius: CGFloat) -> some View {
        MiniAppAppearance.iconBadge(for: miniApp, size: size, cornerRadius: cornerRadius)
    }
}

enum MiniAppAppearance {
    @MainActor
    static func iconBadge(for miniApp: MiniAppDefinition, size: CGFloat, cornerRadius: CGFloat) -> some View {
        let tint = color(for: miniApp)
        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.gradient)
                .frame(width: size, height: size)
            miniApp.icon
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    static func color(for miniApp: MiniAppDefinition) -> Color {
        switch MiniAppTintPalette.resolvedName(explicit: miniApp.tintColorName, for: miniApp.id) {
        case "blue": .blue
        case "indigo": .indigo
        case "teal": .teal
        case "green": .green
        case "orange": .orange
        case "purple": .purple
        case "pink": .pink
        case "mint": .mint
        case "cyan": .cyan
        case "red": .red
        default: .accentColor
        }
    }
}

private struct MiniAppShortcutSheet: View {
    let miniApp: MiniAppDefinition
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var copiedName = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        miniApp.icon
                            .font(.title2)
                            .foregroundStyle(Color.accentColor)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: miniApp.title)
                                .font(.headline)
                            Text("Create a 1×1 Home Screen icon using the Shortcuts app.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)

                    if let createURL = URL(string: "shortcuts://create-shortcut") {
                        Button {
                            UIPasteboard.general.string = miniApp.title
                            copiedName = true
                            openURL(createURL)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.up.forward.app")
                                Text("Create Shortcut")
                            }
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    }
                } footer: {
                    if copiedName {
                        Text("Copied the mini app name to the clipboard.")
                    }
                }

                Section("Steps") {
                    Text("1. Tap Create Shortcut above to open the Shortcuts app.")
                    Text("2. Search for JibunKit, add “Open Mini App”, and choose \(miniApp.title).")
                    Text("3. Tap the shortcut’s Share or menu button and choose “Add to Home Screen”.")
                }
            }
            .navigationTitle("Add to Home Screen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
#endif
