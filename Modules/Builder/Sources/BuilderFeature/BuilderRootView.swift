#if os(iOS)
import Foundation
import SwiftUI
import UIKit

/// Builds this JibunKit's IPA in GitHub Actions and hands it to SideStore
/// through a shortcut, to BariStore through an `ashell://` link, or to another
/// app through the share sheet.
public struct BuilderRootView: View {
    @State private var model: BuilderModel
    @State private var askingNotificationConsent = false
    @State private var showingSettings = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    public init(environment: BuilderEnvironment) {
        _model = State(initialValue: BuilderModel(environment: environment))
    }

    public var body: some View {
        Form {
            if model.isConfigured {
                buildSection
                featuresSection
                if model.comparesWithUpstream {
                    upstreamSection
                }
            } else {
                onboardingSection
                RepositorySettingsFields(model: model) {
                    Task {
                        await model.refresh()
                        await model.runDiagnostics()
                    }
                }
            }
            if let message = model.message {
                Section {
                    Text(message)
                        .foregroundStyle(model.isError ? .red : .secondary)
                        .accessibilityIdentifier("builder.message")
                }
            }
        }
        .navigationTitle(Text("Build", bundle: .module))
        .toolbar {
            if model.isConfigured {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingSettings = true } label: {
                        Label { Text("Settings", bundle: .module) } icon: { Image(systemName: "gearshape") }
                    }
                    .accessibilityIdentifier("builder.settings")
                }
            }
        }
        .task { await model.refresh() }
        .refreshable { await model.refresh() }
        .navigationDestination(for: BuilderRoute.self) { route in
            switch route {
            case .shortcutSetup:
                ShortcutSetupForm(errorMessage: nil)
                    .navigationTitle(Text("SideStore Shortcut Setup", bundle: .module))
                    .navigationBarTitleDisplayMode(.inline)
                    .onAppear { model.cancelPendingShortcutAttempt() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhaseChange(isActive: phase == .active)
            if phase == .active { Task { await model.refresh() } }
        }
        // ビルド実行中は画面を開いている間に進捗を自動更新する。
        .task(id: model.isBuilding) {
            while model.isBuilding, !Task.isCancelled {
                let interval = BuildTiming.pollInterval(for: model.progress)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await model.refreshBuild()
            }
        }
        // インポート等の操作実行中も進捗に応じて間隔を調整しながら自動更新する。
        .task(id: model.isImporting) {
            while model.isImporting, !Task.isCancelled {
                let isQuick = model.state.importRequest?.operation.isQuickOperation ?? false
                let interval = BuildTiming.pollInterval(for: model.importProgress, isQuickOperation: isQuick)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await model.refreshImport()
            }
        }
        .sheet(isPresented: $showingSettings) {
            BuilderSettingsSheet(model: model)
        }
        .sheet(isPresented: $model.showingShortcutSetup) {
            ShortcutSetupSheet(errorMessage: model.shortcutSetupError)
        }
        .sheet(isPresented: $model.showingBariStoreSetup) {
            BariStoreSetupSheet()
        }
        .alert(Text("Notify When the Build Is Likely Done?", bundle: .module), isPresented: $askingNotificationConsent) {
            Button { answerNotificationConsent(true) } label: { Text("Allow", bundle: .module) }
            Button(role: .cancel) { answerNotificationConsent(false) } label: { Text("Don’t Allow", bundle: .module) }
        } message: {
            Text("Sends one reminder a few minutes after each build starts.", bundle: .module)
        }
    }

    @ViewBuilder private var onboardingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text("Set Up Cloud Builds", bundle: .module)
                        .font(.headline)
                } icon: {
                    Image(systemName: "hammer.circle.fill")
                        .foregroundStyle(.blue)
                }
                Text("Build your personal JibunKit IPA on GitHub Actions without a Mac, then install it with BariStore or SideStore.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 6) {
                    Text("1. Create your private JibunKit repository on GitHub.", bundle: .module)
                    Text("2. Enter OWNER/REPO below and tap Create a Token on GitHub.", bundle: .module)
                    Text("3. Paste the token and tap Save to check the connection.", bundle: .module)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
            if let guideURL = URL(string: "https://github.com/y-aplus/JibunKit#quick-start") {
                Link(destination: guideURL) {
                    Label { Text("Open Setup Guide", bundle: .module) } icon: { Image(systemName: "book") }
                }
            }
        }
    }

    @ViewBuilder private var buildSection: some View {
        Section {
            if let newer = model.newerBuild, model.canUseNewerBuild {
                Label {
                    Text("Newer build available (\(newer.createdAt, style: .date) \(newer.createdAt, style: .time))",
                         bundle: .module)
                } icon: {
                    Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                }
                .accessibilityIdentifier("builder.newerBuild")
            }
            progressRow
            if model.installableRun != nil {
                switch model.installer {
                case .sideStore:
                    Button {
                        Task {
                            if let url = await model.prepareAndBeginShortcutInstall() {
                                openURL(url) { accepted in
                                    model.handleShortcutOpenResult(accepted: accepted)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.app")
                            Text("Install with SideStore", bundle: .module)
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("builder.installWithSideStore")
                case .bariStore:
                    Button {
                        Task {
                            if let url = await model.prepareBariStoreInstall() {
                                openURL(url) { accepted in
                                    model.handleBariStoreOpenResult(accepted: accepted)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.app")
                            Text("Install with BariStore", bundle: .module)
                        }
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                    .disabled(model.isWorking)
                    .accessibilityIdentifier("builder.installWithBariStore")
                }
            }
            if let ipaURL = model.readyIPAURL {
                ShareLink(item: ipaURL) {
                    Label { Text("Share the IPA", bundle: .module) } icon: { Image(systemName: "square.and.arrow.up") }
                }
                .accessibilityIdentifier("builder.share")
            } else if model.installableRun != nil {
                Button { Task { await model.downloadIPA() } } label: {
                    Label { Text("Download the IPA", bundle: .module) } icon: { Image(systemName: "arrow.down.circle") }
                }
                .disabled(model.isWorking)
            }
            if model.installableRun != nil {
                Button { requestBuild() } label: {
                    Label { Text("Build the IPA", bundle: .module) } icon: { Image(systemName: "hammer") }
                }
                .disabled(!model.canBuild)
                .accessibilityIdentifier("builder.build")
            } else {
                Button { requestBuild() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "hammer")
                        Text("Build the IPA", bundle: .module)
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .disabled(!model.canBuild)
                .accessibilityIdentifier("builder.build")
            }
            NavigationLink {
                BuilderPublishedBuildsView(model: model)
            } label: {
                Label { Text("Choose Another Build", bundle: .module) } icon: { Image(systemName: "clock.arrow.circlepath") }
            }
            .accessibilityIdentifier("builder.publishedBuilds")
        } footer: {
            buildFooter
        }
    }

    @ViewBuilder private var buildFooter: some View {
        if !model.isConfigured {
            Text("Enter the repository and token below.", bundle: .module)
        } else {
            let parts = buildFooterParts
            if !parts.isEmpty {
                Text(verbatim: parts.joined(separator: " · "))
            }
        }
    }

    private var buildFooterParts: [String] {
        var parts: [String] = []
        if let installed = model.environment.installedBuild {
            parts.append("build-\(installed.runID)")
        }
        let excludedNames = model.excludedFeatures.map(\.name)
        if !excludedNames.isEmpty {
            parts.append(BuilderText.localized("Excluded: %@", excludedNames.joined(separator: ", ")))
        }
        return parts
    }

    @ViewBuilder private var progressRow: some View {
        switch model.progress {
        case .none:
            if !(model.newerBuild != nil && model.canUseNewerBuild) {
                Text("No build yet", bundle: .module).foregroundStyle(.secondary)
            }
        case .waiting(let since):
            HStack {
                ProgressView()
                Text("Waiting for GitHub", bundle: .module)
                Spacer()
                Text(since, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        case .running(let run):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressView()
                    Text("Building", bundle: .module)
                    Spacer()
                    Text(run.createdAt, style: .timer)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                if let step = model.buildStepProgress, step.totalSteps > 0 {
                    ProgressView(value: step.fractionCompleted)
                    if let name = step.currentStepName {
                        Text(verbatim: "\(step.completedSteps)/\(step.totalSteps) · \(name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Link(destination: run.htmlURL) { Text("Open on GitHub", bundle: .module) }
        case .finished(let run):
            if run.succeeded {
                if model.isEarlierBuildChosen, !model.canUseNewerBuild {
                    Label {
                        Text("Earlier build selected (\(run.createdAt, style: .date) \(run.createdAt, style: .time))",
                             bundle: .module)
                    } icon: {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(.orange)
                    }
                    .accessibilityIdentifier("builder.earlierBuild")
                } else if !(model.newerBuild != nil && model.canUseNewerBuild) {
                    Label { Text("Built at \(run.createdAt, style: .time)", bundle: .module) } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }
            } else {
                Label { Text("Build failed", bundle: .module) } icon: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
                Link(destination: run.htmlURL) { Text("Open on GitHub", bundle: .module) }
            }
        }
    }

    @ViewBuilder private var featuresSection: some View {
        Section {
            NavigationLink {
                BuilderFeaturesView(model: model)
            } label: {
                LabeledContent {
                    Text(verbatim: "\(model.includedFeatureCount)/\(model.buildableFeatures.count)")
                        .foregroundStyle(.secondary)
                } label: {
                    Label { Text("Apps & Features", bundle: .module) } icon: { Image(systemName: "square.grid.2x2") }
                }
            }
            .accessibilityIdentifier("builder.features")
            if let request = model.state.importRequest, !request.operation.isUpstreamSync {
                ImportStatusView(
                    request: request,
                    stepProgress: model.importStepProgress,
                    screenshots: model.screenshots,
                    repositorySlug: model.state.repository?.slug ?? "",
                    canConnectDraft: model.canImport,
                    onConnectDraft: { draftName in
                        Task { await model.startImport(.connect(name: draftName)) }
                    }
                )
            }
        }
    }

    @ViewBuilder private var upstreamSection: some View {
        if let status = model.upstreamStatus, !status.hasUnmergedChanges {
            Section {
                HStack {
                    Label { Text("upstream up to date", bundle: .module) } icon: {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                    if let release = status.latestRelease {
                        Spacer()
                        Text(verbatim: release).foregroundStyle(.secondary)
                    }
                }
                if let request = model.state.importRequest,
                   request.operation.isUpstreamSync,
                   !(request.run?.isFinished == true && request.run?.succeeded == false) {
                    ImportStatusView(
                        request: request,
                        stepProgress: model.importStepProgress,
                        screenshots: [],
                        repositorySlug: model.state.repository?.slug ?? "",
                        canConnectDraft: false,
                        onConnectDraft: nil
                    )
                }
            }
            .accessibilityIdentifier("builder.upstream")
        } else {
            Section {
                if let status = model.upstreamStatus {
                    switch status.newCommits {
                    case let count?:
                        Label { Text("Unmerged changes: \(count)", bundle: .module) } icon: {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                        }
                    case nil:
                        Label { Text("More than \(UpstreamStatus.counted) unmerged changes", bundle: .module) } icon: {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.orange)
                        }
                    }
                    if let release = status.latestRelease {
                        LabeledContent { Text(verbatim: release) } label: { Text("Latest release", bundle: .module) }
                    }
                    Button { Task { await model.startUpstreamSync() } } label: {
                        Label { Text("Sync Upstream", bundle: .module) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
                    }
                    .disabled(!model.canImport)
                    .accessibilityIdentifier("builder.syncUpstream")
                    Link(destination: status.changesURL) { Text("View changes on GitHub", bundle: .module) }
                } else if let error = model.upstreamError {
                    Text(verbatim: error).foregroundStyle(.red)
                } else {
                    HStack {
                        ProgressView()
                        Text("Checking upstream", bundle: .module)
                    }
                }
                if let request = model.state.importRequest,
                   request.operation.isUpstreamSync,
                   !(request.run?.isFinished == true && request.run?.succeeded == false) {
                    ImportStatusView(
                        request: request,
                        stepProgress: model.importStepProgress,
                        screenshots: [],
                        repositorySlug: model.state.repository?.slug ?? "",
                        canConnectDraft: false,
                        onConnectDraft: nil
                    )
                }
            } header: {
                Text("upstream: \(model.upstream.slug)", bundle: .module)
            }
            .accessibilityIdentifier("builder.upstream")
        }
    }

    private func requestBuild() {
        guard let notifications = model.environment.notifications else {
            Task { await model.startBuild(notify: false) }
            return
        }
        switch notifications.consent() {
        case .notDetermined: askingNotificationConsent = true
        case .allowed: Task { await model.startBuild(notify: true) }
        case .denied: Task { await model.startBuild(notify: false) }
        }
    }

    private func answerNotificationConsent(_ allowed: Bool) {
        model.environment.notifications?.setConsent(allowed)
        Task { await model.startBuild(notify: allowed) }
    }

    /// `add` records HEAD when no ref was given.
    static func refLabel(_ ref: String) -> String {
        ref == "HEAD" ? String(localized: "default branch", bundle: .module) : ref
    }

    static func title(of operation: FeatureImportOperation) -> String {
        switch operation {
        case let .add(repository, _, path, name):
            let subject = !name.isEmpty ? name : path.isEmpty ? repository : "\(repository) \(path)"
            return String(localized: "Import \(subject)", bundle: .module)
        case let .update(name, _):
            return String(localized: "Update \(name)", bundle: .module)
        case let .remove(name):
            return String(localized: "Remove \(name)", bundle: .module)
        case let .inspect(repository, _, path):
            let subject = path.isEmpty ? repository : "\(repository) \(path)"
            return String(localized: "Check \(subject)", bundle: .module)
        case let .migrate(_, _, _, name):
            return String(localized: "Migrate \(name)", bundle: .module)
        case let .connect(name):
            return String(localized: "Connect \(name)", bundle: .module)
        case let .launch(draft, _, _, _, _):
            return draft.isEmpty ? String(localized: "Simulator check", bundle: .module)
                                 : String(localized: "Simulator check of \(draft)", bundle: .module)
        case .syncUpstream:
            return String(localized: "Sync upstream", bundle: .module)
        case let .scaffold(name, _):
            return String(localized: "Create \(name)", bundle: .module)
        }
    }
}

private struct RepositorySettingsFields: View {
    @Bindable var model: BuilderModel
    let onSaved: (() -> Void)?

    var body: some View {
        Section {
            TextField(String(localized: "OWNER/REPO", bundle: .module), text: $model.slug)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("builder.repository")
            TextField(String(localized: "Branch", bundle: .module), text: $model.branch)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            LabeledContent {
                TextField(BuildRepository.defaultUpstream.slug, text: $model.upstreamSlug)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .multilineTextAlignment(.trailing)
            } label: {
                Text("upstream", bundle: .module)
            }
            SecureField(model.hasToken ? String(localized: "Token saved; enter to replace", bundle: .module)
                                       : String(localized: "GitHub token", bundle: .module),
                        text: $model.tokenInput)
            Button {
                model.saveSettings()
                if !model.isError { onSaved?() }
            } label: { Text("Save", bundle: .module) }
            if model.hasToken {
                Button(role: .destructive) { model.removeToken() } label: { Text("Remove the Token", bundle: .module) }
            } else if let repository = BuildRepository(slug: model.slug, branch: model.branch) {
                Link(destination: repository.tokenCreationURL) { Text("Create a Token on GitHub", bundle: .module) }
                    .accessibilityIdentifier("builder.createToken")
            }
        } header: {
            Text("Repository", bundle: .module)
        } footer: {
            if !model.hasToken {
                Text("Requires Actions (read & write) and Contents (read). Select only this repository on GitHub.",
                     bundle: .module)
            }
        }
    }
}

private struct BuilderSettingsSheet: View {
    @Bindable var model: BuilderModel
    @Environment(\.dismiss) private var dismiss
    @State private var showingShortcutGuide = false
    @State private var showingBariStoreGuide = false

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                RepositorySettingsFields(model: model) {
                    Task {
                        await model.refresh()
                        await model.runDiagnostics()
                    }
                    dismiss()
                }
                Section {
                    Button {
                        Task { await model.runDiagnostics() }
                    } label: {
                        HStack {
                            if model.isDiagnosing {
                                ProgressView()
                            } else {
                                Image(systemName: "stethoscope")
                            }
                            Text("Test Connection & Workflows", bundle: .module)
                        }
                    }
                    .disabled(!model.isConfigured || model.isDiagnosing)
                    .accessibilityIdentifier("builder.diagnostics")

                    if let diag = model.diagnostics {
                        diagnosticRow(ok: diag.repositoryReachable && diag.branchReachable,
                                      label: String(localized: "Repository & Branch Access", bundle: .module))
                        diagnosticRow(ok: diag.hasQuickBuild,
                                      label: String(localized: "Build IPA Workflow", bundle: .module))
                        diagnosticRow(ok: diag.hasImport && diag.hasMigrate,
                                      label: String(localized: "Import & Migrate Workflows", bundle: .module))
                        diagnosticRow(ok: diag.hasLaunchCheck,
                                      label: String(localized: "Simulator Preview Workflow", bundle: .module))
                        diagnosticRow(ok: diag.hasSyncUpstream,
                                      label: String(localized: "Sync Upstream Workflow", bundle: .module))
                        if let error = diag.errorMessage {
                            Text(verbatim: error)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                    }
                } header: {
                    Text("Connection Diagnostics", bundle: .module)
                }

                Section {
                    Picker(
                        selection: Binding(
                            get: { model.installer },
                            set: { model.setInstaller($0) }
                        )
                    ) {
                        Text("SideStore", bundle: .module).tag(BuildInstaller.sideStore)
                        Text("BariStore", bundle: .module).tag(BuildInstaller.bariStore)
                    } label: {
                        Text("Installer", bundle: .module)
                    }
                    .accessibilityIdentifier("builder.installer")

                    switch model.installer {
                    case .sideStore:
                        Button { showingShortcutGuide = true } label: {
                            Label { Text("SideStore Shortcut Setup", bundle: .module) } icon: { Image(systemName: "square.stack.3d.up") }
                        }
                    case .bariStore:
                        Picker(
                            selection: Binding(
                                get: { model.bariStoreScheme },
                                set: { model.setBariStoreScheme($0) }
                            )
                        ) {
                            Text("Auto", bundle: .module).tag(BariStoreAppScheme.auto)
                            Text("a-Shell", bundle: .module).tag(BariStoreAppScheme.aShell)
                            Text("a-Shell mini", bundle: .module).tag(BariStoreAppScheme.aShellMini)
                        } label: {
                            Text("a-Shell App", bundle: .module)
                        }
                        .accessibilityIdentifier("builder.bariStoreScheme")

                        Button { showingBariStoreGuide = true } label: {
                            Label { Text("BariStore Setup", bundle: .module) } icon: { Image(systemName: "terminal") }
                        }
                    }
                } header: {
                    Text("Installer", bundle: .module)
                } footer: {
                    switch model.installer {
                    case .sideStore:
                        Text("Runs the Shortcuts workflow to pass the downloaded IPA to SideStore.", bundle: .module)
                    case .bariStore:
                        Text("Opens a-Shell with a temporary download link for BariStore. No Shortcut is needed, and your GitHub token is not shared.",
                             bundle: .module)
                    }
                }
                if let message = model.message, model.isError {
                    Section {
                        Text(message).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle(Text("Settings", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Close", bundle: .module) }
                }
            }
            .sheet(isPresented: $showingShortcutGuide) {
                ShortcutSetupSheet(errorMessage: nil)
            }
            .sheet(isPresented: $showingBariStoreGuide) {
                BariStoreSetupSheet()
            }
        }
    }

    private func diagnosticRow(ok: Bool, label: String) -> some View {
        HStack {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(ok ? .green : .orange)
            Text(verbatim: label)
                .font(.subheadline)
        }
    }
}

private struct BariStoreSetupSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                Section {
                    Text("1. Install a-Shell (or a-Shell mini) and a loopback VPN from the App Store.", bundle: .module)
                    Text("2. Connect the loopback VPN and install BariStore in a-Shell using the BariStore website.", bundle: .module)
                    Text("3. Tap Install with BariStore in Build to open the IPA directly in BariStore. You can also use Download the IPA and Share the IPA.",
                         bundle: .module)
                } header: {
                    Text("Steps", bundle: .module)
                }
                Section {
                    Link(destination: BuiltIPA.bariStoreWebsiteURL) {
                        Label { Text("Open BariStore Website", bundle: .module) } icon: { Image(systemName: "safari") }
                    }
                }
            }
            .navigationTitle(Text("BariStore Setup", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done", bundle: .module) }
                }
            }
        }
    }
}

private struct ShortcutSetupSheet: View {
    let errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            ShortcutSetupForm(errorMessage: errorMessage)
                .navigationTitle(Text("SideStore Shortcut Setup", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button { dismiss() } label: { Text("Done", bundle: .module) }
                    }
                }
        }
    }
}

private struct ShortcutSetupForm: View {
    let errorMessage: String?
    @State private var copied = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Form {
            if let errorMessage, !errorMessage.isEmpty {
                Section {
                    Text(verbatim: errorMessage).foregroundStyle(.secondary).font(.callout)
                }
            }
            Section {
                LabeledContent {
                    Button {
                        UIPasteboard.general.string = BuiltIPA.shortcutName
                        copied = true
                    } label: {
                        if copied {
                            Text("Copied", bundle: .module)
                        } else {
                            Text("Copy", bundle: .module)
                        }
                    }
                } label: {
                    Text(verbatim: BuiltIPA.shortcutName).font(.headline)
                }
                if let shortcutsURL = URL(string: "shortcuts://create-shortcut") {
                    Button {
                        openURL(shortcutsURL)
                    } label: {
                        Label { Text("Open Shortcuts App", bundle: .module) } icon: { Image(systemName: "arrow.up.forward.app") }
                    }
                }
            } header: {
                Text("Shortcut Name", bundle: .module)
            }
            Section {
                Text("1. Create a shortcut with the name above in the Shortcuts app.", bundle: .module)
                Text("2. Add JibunKit’s “Get the Built JibunKit IPA” action.", bundle: .module)
                Text("3. Add SideStore’s Install action, then long-press IPA File and select the previous action’s result.",
                     bundle: .module)
            } header: {
                Text("Steps", bundle: .module)
            }
        }
    }
}
#endif
