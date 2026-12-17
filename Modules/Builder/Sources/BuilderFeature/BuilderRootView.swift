#if os(iOS)
import Foundation
import SwiftUI
import UIKit

/// Builds this JibunKit's IPA in GitHub Actions and hands it to SideStore
/// through a shortcut, or to another app through the share sheet.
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
            buildSection
            if model.isConfigured {
                featuresSection
                if model.comparesWithUpstream {
                    upstreamSection
                }
            } else {
                RepositorySettingsFields(model: model) {
                    Task { await model.refresh() }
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
        .alert(Text("Notify When the Build Is Likely Done?", bundle: .module), isPresented: $askingNotificationConsent) {
            Button { answerNotificationConsent(true) } label: { Text("Allow", bundle: .module) }
            Button(role: .cancel) { answerNotificationConsent(false) } label: { Text("Don’t Allow", bundle: .module) }
        } message: {
            Text("Sends one reminder a few minutes after each build starts.", bundle: .module)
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
                Button {
                    Task {
                        if let url = await model.prepareAndBeginShortcutInstall() {
                            openURL(url) { accepted in
                                model.handleShortcutOpenResult(accepted: accepted)
                            }
                        }
                    }
                } label: {
                    Label { Text("Install with SideStore", bundle: .module) } icon: { Image(systemName: "arrow.down.app") }
                }
                .disabled(model.isWorking)
                .accessibilityIdentifier("builder.installWithSideStore")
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
            Button { requestBuild() } label: { Text("Build the IPA", bundle: .module) }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canBuild)
                .accessibilityIdentifier("builder.build")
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
            HStack {
                ProgressView()
                Text("Building", bundle: .module)
                Spacer()
                Text(run.createdAt, style: .timer)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Link(destination: run.htmlURL) { Text("Open on GitHub", bundle: .module) }
        case .finished(let run):
            if run.succeeded {
                if !(model.newerBuild != nil && model.canUseNewerBuild) {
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
                ImportStatusView(request: request, screenshots: model.screenshots)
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
                if let request = model.state.importRequest, request.operation.isUpstreamSync {
                    ImportStatusView(request: request, screenshots: [])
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
                if let request = model.state.importRequest, request.operation.isUpstreamSync {
                    ImportStatusView(request: request, screenshots: [])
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
        case let .launch(draft, _, _):
            return draft.isEmpty ? String(localized: "Simulator check", bundle: .module)
                                 : String(localized: "Simulator check of \(draft)", bundle: .module)
        case .syncUpstream:
            return String(localized: "Sync upstream", bundle: .module)
        }
    }
}

/// Manages which apps are included in builds, imported Features, drafts and Simulator checks.
private struct BuilderFeaturesView: View {
    @Bindable var model: BuilderModel
    @State private var showingImportForm = false
    @State private var removing: ImportedFeature?
    @State private var removingDraft: DraftFeature?

    var body: some View {
        Form {
            Section {
                ForEach(model.buildableFeatures) { feature in
                    if feature.isRequired {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: feature.name)
                                Text(verbatim: feature.id).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "lock.fill")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityIdentifier("builder.feature.\(feature.id)")
                    } else {
                        Toggle(isOn: Binding(
                            get: { model.isIncluded(feature) },
                            set: { model.setIncluded($0, for: feature) }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: feature.name)
                                HStack(spacing: 4) {
                                    Text(verbatim: feature.id)
                                    if feature.isBundled {
                                        Text(verbatim: "·")
                                        Text("Bundled", bundle: .module)
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityIdentifier("builder.feature.\(feature.id)")
                    }
                }
            } header: {
                Text("Included in Build", bundle: .module)
            } footer: {
                Text("Unselected apps are omitted from the next IPA build.", bundle: .module)
            }

            Section {
                if let request = model.state.importRequest, !request.operation.isUpstreamSync {
                    ImportStatusView(request: request, screenshots: model.screenshots)
                }
                ForEach(model.imported) { feature in
                    Menu {
                        Button { Task { await model.startImport(.update(name: feature.name, ref: "")) } } label: {
                            Label { Text("Update", bundle: .module) } icon: { Image(systemName: "arrow.triangle.2.circlepath") }
                        }
                        Button(role: .destructive) { removing = feature } label: {
                            Label { Text("Remove", bundle: .module) } icon: { Image(systemName: "trash") }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: feature.name).foregroundStyle(.primary)
                            Text(verbatim: feature.path.isEmpty ? feature.repository : "\(feature.repository) · \(feature.path)")
                                .font(.caption).foregroundStyle(.secondary)
                            Text(verbatim: "\(BuilderRootView.refLabel(feature.ref)) · \(feature.commit.prefix(7))")
                                .font(.caption.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!model.canImport)
                }
                ForEach(model.drafts) { draft in
                    Menu {
                        Button { Task { await model.startImport(.connect(name: draft.name)) } } label: {
                            Label { Text("Connect", bundle: .module) } icon: { Image(systemName: "link") }
                        }
                        Button {
                            Task {
                                await model.startImport(.launch(
                                    draft: draft.name,
                                    excludedFeatures: model.activeExcludedFeatureIDs
                                ))
                            }
                        } label: {
                            Label { Text("Open in the Simulator", bundle: .module) } icon: { Image(systemName: "iphone") }
                        }
                        if let repository = model.state.repository,
                           let report = URL(string: "https://github.com/\(repository.slug)/blob/\(repository.branch)/Modules/\(draft.name)/MIGRATION.md") {
                            Link(destination: report) {
                                Label { Text("Open the Report on GitHub", bundle: .module) } icon: { Image(systemName: "doc.text") }
                            }
                        }
                        Button(role: .destructive) { removingDraft = draft } label: {
                            Label { Text("Remove", bundle: .module) } icon: { Image(systemName: "trash") }
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: draft.name).foregroundStyle(.primary)
                            Text("Draft, not connected", bundle: .module).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .disabled(!model.canImport)
                }
                Button { showingImportForm = true } label: { Text("Import a Feature", bundle: .module) }
                    .disabled(!model.canImport)
                    .accessibilityIdentifier("builder.import")
            } header: {
                Text("Features from Other Repositories", bundle: .module)
            } footer: {
                Text("Changes are committed to the branch. Build the IPA to apply them.", bundle: .module)
            }

            Section {
                Button {
                    Task {
                        await model.startImport(.launch(
                            draft: "",
                            excludedFeatures: model.activeExcludedFeatureIDs,
                            changedOnly: true
                        ))
                    }
                } label: {
                    Text("Open Changed Mini Apps in the Simulator", bundle: .module)
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.launchChanged")

                Button {
                    Task {
                        await model.startImport(.launch(
                            draft: "",
                            excludedFeatures: model.activeExcludedFeatureIDs,
                            changedOnly: false
                        ))
                    }
                } label: {
                    Text("Open All Included Mini Apps in the Simulator", bundle: .module)
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.launch")
            }
        }
        .navigationTitle(Text("Apps & Features", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .sheet(isPresented: $showingImportForm) {
            ImportFeatureForm { operation in Task { await model.startImport(operation) } }
        }
        .confirmationDialog(Text("Remove the Imported Feature?", bundle: .module),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { feature in
            Button(role: .destructive) {
                Task { await model.startImport(.remove(name: feature.name)) }
            } label: { Text("Remove", bundle: .module) }
        } message: { feature in
            Text("Deletes Modules/\(feature.name) on GitHub. Delete its local data in Manage Mini Apps first if needed.",
                 bundle: .module)
        }
        .confirmationDialog(Text("Remove the Draft?", bundle: .module),
                            isPresented: Binding(get: { removingDraft != nil }, set: { if !$0 { removingDraft = nil } }),
                            titleVisibility: .visible, presenting: removingDraft) { draft in
            Button(role: .destructive) {
                Task { await model.startImport(.remove(name: draft.name)) }
            } label: { Text("Remove", bundle: .module) }
        } message: { draft in
            Text("Deletes Modules/\(draft.name) on GitHub.", bundle: .module)
        }
    }
}

private struct ImportStatusView: View {
    let request: ImportRequest
    let screenshots: [LaunchScreenshot]

    var body: some View {
        let title = BuilderRootView.title(of: request.operation)
        switch request.progress {
        case .none:
            EmptyView()
        case .waiting:
            HStack {
                ProgressView()
                Text("\(title): waiting", bundle: .module)
            }
        case .running(let run):
            HStack {
                ProgressView()
                Text("\(title): running", bundle: .module)
            }
            Link(destination: run.htmlURL) { Text("Open on GitHub", bundle: .module) }
        case .finished(let run):
            if run.succeeded {
                Label { Text("\(title): done", bundle: .module) } icon: {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                }
            } else {
                Label { Text("\(title): failed", bundle: .module) } icon: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
                }
                Link(destination: run.htmlURL) { Text("Open on GitHub", bundle: .module) }
            }
            if let report = request.report, !report.isEmpty {
                DisclosureGroup {
                    Text(verbatim: report).font(.caption.monospaced()).textSelection(.enabled)
                } label: {
                    Text("Report", bundle: .module)
                }
            } else if request.report == nil {
                Text("Report not ready. Pull to refresh.", bundle: .module)
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !screenshots.isEmpty {
                screenshotStrip
            }
        }
    }

    private var screenshotStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(screenshots) { screenshot in
                    VStack(spacing: 4) {
                        if let image = UIImage(data: screenshot.data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .frame(height: 320)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        if screenshot.name == "home" {
                            Text("Mini app list", bundle: .module).font(.caption)
                        } else if screenshot.name.hasPrefix("home-") {
                            let variant = screenshot.name.dropFirst("home-".count)
                            HStack(spacing: 4) {
                                Text("Mini app list", bundle: .module)
                                Text(verbatim: "(\(variant))")
                            }
                            .font(.caption)
                        } else {
                            Text(verbatim: screenshot.name).font(.caption)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityIdentifier("builder.screenshots")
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

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                RepositorySettingsFields(model: model) {
                    Task { await model.refresh() }
                    dismiss()
                }
                Section {
                    Button { showingShortcutGuide = true } label: {
                        Label { Text("SideStore Shortcut Setup", bundle: .module) } icon: { Image(systemName: "square.stack.3d.up") }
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

/// Asks for a repository to copy a Feature from, or to check. `OWNER/REPO` means GitHub.
private struct ImportFeatureForm: View {
    let onImport: (FeatureImportOperation) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var repository = ""
    @State private var ref = ""
    @State private var path = ""
    @State private var name = ""

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                Section {
                    TextField(String(localized: "https://github.com/OWNER/REPO", bundle: .module), text: $repository)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("builder.import.repository")
                } header: {
                    Text("Repository", bundle: .module)
                }
                Section {
                    TextField(String(localized: "Branch, tag or commit", bundle: .module), text: $ref)
                    TextField(String(localized: "Directory in the repository", bundle: .module), text: $path)
                    TextField(String(localized: "Name under Modules", bundle: .module), text: $name)
                } header: {
                    Text("Optional", bundle: .module)
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                Section {
                    Button {
                        onImport(.inspect(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path)))
                        dismiss()
                    } label: { Text("Check Compatibility", bundle: .module) }
                        .disabled(repositoryURL.isEmpty)
                        .accessibilityIdentifier("builder.inspect")
                    Button {
                        onImport(.migrate(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: trimmed(name)))
                        dismiss()
                    } label: { Text("Migrate the App", bundle: .module) }
                        .disabled(repositoryURL.isEmpty || trimmed(name).isEmpty)
                        .accessibilityIdentifier("builder.migrate")
                } footer: {
                    Text("Check Compatibility commits nothing. Migrate imports an iOS app as a draft (requires a name).",
                         bundle: .module)
                }
            }
            .navigationTitle(Text("Import a Feature", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onImport(.add(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: trimmed(name)))
                        dismiss()
                    } label: { Text("Import", bundle: .module) }
                        .disabled(repositoryURL.isEmpty)
                }
            }
        }
    }

    private var repositoryURL: String {
        BuildRepository(slug: repository, branch: "main").map { "https://github.com/\($0.slug)" } ?? trimmed(repository)
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
#endif
