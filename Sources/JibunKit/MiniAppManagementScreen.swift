#if os(iOS)
import JibunKitCore
import SwiftUI

struct MiniAppManagementScreen: View {
    @Environment(\.dismiss) private var dismiss
    @State private var deleting: MiniAppDefinition?
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var authenticating = false
    private let management = MiniAppRegistry.management

    private var filteredApps: [MiniAppDefinition] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return MiniAppRegistry.all }
        return MiniAppRegistry.all.filter {
            $0.title.localizedStandardContains(query)
                || $0.id.rawValue.localizedStandardContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage {
                    Section("Couldn’t Complete") {
                        Text(errorMessage).foregroundStyle(.red)
                            .accessibilityIdentifier("management.error")
                    }
                }
                Section {
                    ForEach(filteredApps) { definition in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .firstTextBaseline) {
                                Label { Text(verbatim: definition.title) } icon: { definition.icon }
                                    .font(.headline)
                                Spacer(minLength: 8)
                                Text(statusText(management.status(for: definition.id)))
                                    .font(.caption)
                                    .foregroundStyle(statusColor(management.status(for: definition.id)))
                                    .accessibilityIdentifier("management.status.\(definition.id.rawValue)")
                            }
                            if let failure = MiniAppRegistry.launchState.errors[definition.id] {
                                Text("Registration at launch failed: \(failure)")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                Text("Enabling doesn’t register again. Fix the registration conditions, then restart the app.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if let failure = management.failures[definition.id] {
                                Text("Failed at step: \(stageText(failure.stage)). \(failure.message)")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            if let failure = MiniAppRegistry.continuingStatus.errors[definition.id],
                               management.isEnabled(definition.id) {
                                Text("Can’t confirm the ongoing activity. \(failure)")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .accessibilityIdentifier("management.continuing.error.\(definition.id.rawValue)")
                                Button("Check Again") {
                                    MiniAppRegistry.reconcileContinuingSurfaces(for: definition.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(MiniAppRegistry.continuingStatus.pending.contains(definition.id)
                                    || management.stages[definition.id] != nil)
                            }
                            if let stage = management.stages[definition.id] {
                                ProgressView(stageText(stage))
                                    .font(.caption)
                                if stage == .stopping, let runtime = definition.lifetime?.runtime {
                                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                                        let progress = runtime.shutdownProgress
                                        Text("Waiting to finish: \(progress.pendingTaskCount) tasks, \(progress.remainingCleanupCount) cleanups")
                                            .font(.caption)
                                    }
                                }
                            } else {
                                actions(for: definition)
                            }
                            if management.isEnabled(definition.id) {
                                Toggle("Lock", isOn: Binding(
                                    get: { MiniAppRegistry.lock.isLocked(definition.id) },
                                    set: { setLocked($0, for: definition) }
                                ))
                                .font(.subheadline)
                                .disabled(authenticating)
                                .accessibilityIdentifier("management.lock.\(definition.id.rawValue)")
                            }
                            if !definition.permissions.isEmpty {
                                Divider()
                                ForEach(definition.permissions) { permission in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Picker("Use in This App", selection: Binding(
                                            get: { MiniAppRegistry.consents.consent(for: definition.id, permissionID: permission.id) },
                                            set: { consent in
                                                do {
                                                    try definition.setConsent(consent, permissionID: permission.id,
                                                                              in: MiniAppRegistry.consents)
                                                    errorMessage = nil
                                                } catch { errorMessage = String(describing: error) }
                                            }
                                        )) {
                                            Text("Not Determined").tag(MiniAppConsent.notDetermined)
                                            Text("Allow").tag(MiniAppConsent.allowed)
                                            Text("Deny").tag(MiniAppConsent.denied)
                                        }
                                        .pickerStyle(.menu)
                                        .font(.subheadline)
                                        .accessibilityIdentifier("management.consent.\(definition.id.rawValue).\(permission.id)")
                                        .disabled(!management.isEnabled(definition.id))
                                        Text(verbatim: "\(permission.title): \(permission.purpose)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        Text("If denied: \(permission.deniedBehavior)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 2)
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("A locked mini app asks for Face ID, Touch ID or the passcode every time you open it. Its widgets, notifications, search results and shortcuts still show their contents.")
                        Text("Consent is saved for each mini app. iOS permissions are shared by all of JibunKit and aren’t changed by allowing here.")
                        Text("Deleting removes the registration and owned data. Removing the built-in code requires a rebuild.")
                    }
                }
                Section {
                    NavigationLink {
                        CrashReportsScreen()
                    } label: {
                        Label("Crash Reports", systemImage: "exclamationmark.triangle")
                    }
                    .accessibilityIdentifier("management.crashReports")
                } footer: {
                    Text("Reports from iOS about times JibunKit stopped or froze, to share with whoever fixes the app.")
                }
                Section {
                    NavigationLink {
                        SharedStorageScreen()
                    } label: {
                        Label("Shared Storage", systemImage: "folder.badge.gearshape")
                    }
                    .accessibilityIdentifier("management.sharedStorage")
                } footer: {
                    Text("Whether the app, its widgets and the share sheet can use the same folder.")
                }
            }
            .accessibilityIdentifier("management.list")
            .navigationTitle("Manage Mini Apps")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search by app name or ID")
            .toolbar { Button("Close") { dismiss() }.disabled(!management.stages.isEmpty) }
            .interactiveDismissDisabled(!management.stages.isEmpty)
            .alert("Delete owned data?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { definition in
                Button("Cancel", role: .cancel) { deleting = nil }
                Button("Delete", role: .destructive) {
                    deleting = nil
                    perform { try await management.remove(definition.id) }
                }
            } message: { definition in
                Text("\(definition.title): \(definition.removal?.dataDescription ?? "")\nNotification and search registrations and consent are also deleted. Other mini apps’ data isn’t changed.")
            }
        }
    }

    @ViewBuilder
    private func actions(for definition: MiniAppDefinition) -> some View {
        let status = management.status(for: definition.id)
        HStack(spacing: 8) {
            if status == .enabled || status == .disabling {
                Button(status == .disabling ? "Retry Disabling" : "Disable (Keep Data)" as LocalizedStringKey) {
                    perform { try await management.disable(definition.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("management.disable.\(definition.id.rawValue)")
            } else if status == .disabled || status == .removed {
                Button(status == .removed ? "Register from Scratch" : "Enable Again" as LocalizedStringKey) {
                    perform { try await management.enable(definition.id) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("management.enable.\(definition.id.rawValue)")
            }
            if status != .removed, management.canRemove(definition.id) {
                Button(status == .removing ? "Retry Deleting" : "Delete Registration and Owned Data" as LocalizedStringKey, role: .destructive) {
                    deleting = definition
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityIdentifier("management.delete.\(definition.id.rawValue)")
            }
        }
        if status != .removed, !management.canRemove(definition.id) {
            Text("This app hasn’t declared the data to delete yet. Disabling is available.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Asks first either way: turning it on proves that the owner can unlock it.
    private func setLocked(_ locked: Bool, for definition: MiniAppDefinition) {
        guard !authenticating else { return }
        errorMessage = nil
        authenticating = true
        Task { @MainActor in
            defer { authenticating = false }
            let reason = locked ? String(localized: "Lock \(definition.title)") : String(localized: "Turn off the lock of \(definition.title)")
            let result = await MiniAppLockAuthentication.request(reason)
            if result == .success { MiniAppRegistry.lock.setLocked(locked, for: definition.id) }
            else { errorMessage = MiniAppLockAuthentication.message(for: result) }
        }
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        errorMessage = nil
        // The operation outlives the button/view; management persists its intent.
        Task { @MainActor in
            do { try await operation() }
            catch let failure as MiniAppManagement.Failure { errorMessage = failure.message }
            catch { errorMessage = String(describing: error) }
        }
    }

    private func statusColor(_ status: MiniAppManagement.Status?) -> Color {
        switch status {
        case .enabled: .green
        case .disabled, .removed, nil: .secondary
        case .disabling, .removing: .orange
        }
    }

    private func statusText(_ status: MiniAppManagement.Status?) -> String {
        switch status {
        case .enabled: String(localized: "Enabled")
        case .disabled: String(localized: "Disabled (Data Kept)")
        case .removed: String(localized: "Deleted")
        case .disabling: String(localized: "Disabling isn’t complete. New launches are stopped.")
        case .removing: String(localized: "Deleting isn’t complete. Retry to finish the remaining work.")
        case nil: String(localized: "Not Registered")
        }
    }

    private func stageText(_ stage: MiniAppManagement.Stage) -> String {
        switch stage {
        case .reservation: String(localized: "Checking storage use")
        case .externalAccess: String(localized: "Accepting requests from widgets and extensions")
        case .stopping: String(localized: "Ending owned work")
        case .unregistering: String(localized: "Unregistering notifications, search and more")
        case .deletingData: String(localized: "Deleting owned data")
        case .clearingConsent: String(localized: "Deleting consent")
        case .enabling: String(localized: "Enabling registrations again")
        }
    }
}
#endif
