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
    var pinnedIDs: [MiniAppID]
    var customOrderIDs: [MiniAppID]

    init(preferences: MiniAppLauncherPreferences = MiniAppLauncherPreferences()) {
        self.preferences = preferences
        self.layout = preferences.layout
        self.sortOrder = preferences.sortOrder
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

    var body: some View {
        let owner = navigation.activeID
        NavigationStack(path: navigation.pathBinding) {
            // A disabled owner's presenting root stays mounted until the
            // departure acknowledgement; it is no longer an admitted entry.
            if let owner, let miniApp = MiniAppRegistry.all.first(where: { $0.id == owner }) {
                Group {
                    if let failure = MiniAppRegistry.launchState.errors[owner] {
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
                        if navigation.path.isEmpty {
                            ToolbarItem(placement: .topBarLeading) {
                                // Tap returns to the list; a long press switches
                                // Features. The host keeps the bottom edge free.
                                Menu {
                                    Button("All Mini Apps", systemImage: "square.grid.2x2") { navigation.showList() }
                                        .accessibilityIdentifier("miniapp.switch.list")
                                    Section("Switch") {
                                        ForEach(shownApps.filter { $0.id != owner }) { other in
                                            Button { navigation.open(other.id) } label: {
                                                Label(other.title, systemImage: other.systemImage)
                                            }
                                            .accessibilityIdentifier("miniapp.switch.\(other.id.rawValue)")
                                        }
                                    }
                                } label: {
                                    Label("Mini Apps", systemImage: "chevron.left")
                                } primaryAction: {
                                    navigation.showList()
                                }
                                .accessibilityLabel("Mini Apps")
                                .accessibilityHint("Touch and hold to switch to another mini app.")
                                .accessibilityIdentifier("miniapp.back-to-list")
                            }
                        }
                    }
            } else {
                launcher
            }
        }
        // Feature-local destination types may be identical in different apps.
        // Rebuild the stack for its owner while retaining that owner's path.
        .id(navigation.stackID)
        .onChange(of: MiniAppRegistry.registeredIDs) { _, _ in navigation.discardUnavailableOwners() }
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
        .sheet(item: $navigation.hostSheet, onDismiss: navigation.hostSheetDidDismiss) { sheet in
            switch sheet {
            case .backup: BackupScreen(definitions: MiniAppRegistry.enabled,
                                      lifecycleForDefinition: { MiniAppWindowOwnership.restoreLifecycle(for: $0) })
            case .management: MiniAppManagementScreen()
            case .incoming: MiniAppIncomingScreen(navigation: navigation)
            case .search: MiniAppSearchContinuationScreen(navigation: navigation)
            }
        }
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
        .searchable(text: $searchText, prompt: "Search by app name or ID")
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
        let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if let failure = MiniAppRegistry.launchState.hostError {
                    Text("Setup at launch failed: \(failure)")
                        .foregroundStyle(.red)
                        .padding(.horizontal)
                }
                if !sections.pinned.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Pinned")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(sections.pinned) { miniApp in
                                gridCard(for: miniApp)
                            }
                        }
                    }
                }
                if !sections.others.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        if !sections.pinned.isEmpty {
                            Text("All Mini Apps")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                        LazyVGrid(columns: columns, spacing: 12) {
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
            .padding()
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
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    iconBadge(for: miniApp, size: 42, cornerRadius: 11)
                    Spacer(minLength: 0)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: miniApp.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if let subtitle = miniApp.subtitle, !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    if let failure = MiniAppRegistry.launchState.errors[miniApp.id] {
                        Text("Preparation failed: \(failure)")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 116, alignment: .topLeading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
        if let url = MiniAppLink.url(for: miniApp.id) {
            Button {
                UIPasteboard.general.string = url.absoluteString
            } label: {
                Label("Copy Link", systemImage: "link")
            }
        }
    }

    private func iconBadge(for miniApp: MiniAppDefinition, size: CGFloat, cornerRadius: CGFloat) -> some View {
        let tint = Self.color(for: miniApp)
        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.gradient)
                .frame(width: size, height: size)
            Image(systemName: miniApp.systemImage)
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
    }

    private static func color(for miniApp: MiniAppDefinition) -> Color {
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
#endif
