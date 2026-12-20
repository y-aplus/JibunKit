#if os(iOS)
import Foundation
import SwiftUI
import UIKit

/// Manages which apps are included in builds, imported Features, drafts,
/// new feature scaffolding, and Simulator checks.
struct BuilderFeaturesView: View {
    @Bindable var model: BuilderModel
    @State private var showingAddApp = false
    @State private var showingNewFeature = false
    @State private var removing: ImportedFeature?
    @State private var removingDraft: DraftFeature?
    @State private var includeDarkMode = false
    @State private var includeJapaneseLocale = false

    private var selectedAppearances: [String] {
        includeDarkMode ? ["light", "dark"] : []
    }

    private var selectedLocales: [String] {
        includeJapaneseLocale ? ["en", "ja"] : []
    }

    var body: some View {
        Form {
            Section {
                Button { showingAddApp = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Add an App or Feature", bundle: .module)
                                .foregroundStyle(.primary)
                            Text("Browse catalog, pick from GitHub, or migrate an existing iOS app.", bundle: .module)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "plus.app.fill")
                            .foregroundStyle(.blue)
                    }
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.import")

                Button { showingNewFeature = true } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Create a New Mini App", bundle: .module)
                                .foregroundStyle(.primary)
                            Text("Generate a starter template on GitHub, ready for AI coding.", bundle: .module)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.purple)
                    }
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.newFeature")
            } header: {
                Text("Quick Actions", bundle: .module)
            }

            if let request = model.state.importRequest, !request.operation.isUpstreamSync {
                Section {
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
                } header: {
                    Text("Latest Activity", bundle: .module)
                }
            }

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

            if !model.imported.isEmpty || !model.drafts.isEmpty {
                Section {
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
                                        excludedFeatures: model.activeExcludedFeatureIDs,
                                        appearances: selectedAppearances,
                                        locales: selectedLocales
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
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: draft.name).foregroundStyle(.primary)
                                    Text("Draft, not connected", bundle: .module).font(.caption).foregroundStyle(.orange)
                                }
                                Spacer()
                                Image(systemName: "ellipsis.circle")
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .disabled(!model.canImport)
                    }
                } header: {
                    Text("Features from Other Repositories", bundle: .module)
                } footer: {
                    Text("Changes are committed to the branch. Build the IPA to apply them.", bundle: .module)
                }
            }

            Section {
                Toggle(isOn: $includeDarkMode) {
                    Text("Include Dark Mode", bundle: .module)
                }
                Toggle(isOn: $includeJapaneseLocale) {
                    Text("Include Japanese and English", bundle: .module)
                }
                Button {
                    Task {
                        await model.startImport(.launch(
                            draft: "",
                            excludedFeatures: model.activeExcludedFeatureIDs,
                            changedOnly: true,
                            appearances: selectedAppearances,
                            locales: selectedLocales
                        ))
                    }
                } label: {
                    Label {
                        Text("Open Changed Mini Apps in the Simulator", bundle: .module)
                    } icon: {
                        Image(systemName: "iphone.gen3")
                    }
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.launchChanged")

                Button {
                    Task {
                        await model.startImport(.launch(
                            draft: "",
                            excludedFeatures: model.activeExcludedFeatureIDs,
                            changedOnly: false,
                            appearances: selectedAppearances,
                            locales: selectedLocales
                        ))
                    }
                } label: {
                    Label {
                        Text("Open All Included Mini Apps in the Simulator", bundle: .module)
                    } icon: {
                        Image(systemName: "square.stack.3d.up")
                    }
                }
                .disabled(!model.canImport)
                .accessibilityIdentifier("builder.launch")
            } header: {
                Text("Simulator Preview", bundle: .module)
            } footer: {
                Text("Preview launches in the cloud Simulator before installing an IPA. Selecting fewer options saves GitHub Actions minutes.", bundle: .module)
            }
        }
        .navigationTitle(Text("Apps & Features", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refresh() }
        .sheet(isPresented: $showingAddApp) {
            AddAppSheet(model: model) { operation in
                Task { await model.startImport(operation) }
            }
        }
        .sheet(isPresented: $showingNewFeature) {
            NewFeatureSheet { name, template in
                Task { await model.startScaffold(name: name, template: template) }
            }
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

struct ImportStatusView: View {
    let request: ImportRequest
    let stepProgress: WorkflowStepProgress?
    let screenshots: [LaunchScreenshot]
    let repositorySlug: String
    let canConnectDraft: Bool
    let onConnectDraft: ((String) -> Void)?

    @State private var copiedForAI = false
    @State private var selectedScreenshotIndex: Int?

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
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressView()
                    Text("\(title): running", bundle: .module)
                    Spacer()
                    Text(run.createdAt, style: .timer)
                        .monospacedDigit()
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let stepProgress, stepProgress.totalSteps > 0 {
                    ProgressView(value: stepProgress.fractionCompleted)
                    if let step = stepProgress.currentStepName {
                        Text(verbatim: "\(stepProgress.completedSteps)/\(stepProgress.totalSteps) · \(step)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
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

            if let rawReport = request.report, !rawReport.isEmpty {
                let parsed = ParsedImportReport.parse(rawReport)
                VStack(alignment: .leading, spacing: 8) {
                    if !parsed.highlights.isEmpty {
                        ForEach(parsed.highlights.prefix(6)) { item in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: icon(for: item.severity))
                                    .font(.caption)
                                    .foregroundStyle(color(for: item.severity))
                                    .padding(.top, 2)
                                Text(verbatim: item.text)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            let prompt = ParsedImportReport.aiFixPrompt(
                                operationTitle: title,
                                repository: repositorySlug.isEmpty ? "derived-host" : repositorySlug,
                                rawReport: rawReport
                            )
                            UIPasteboard.general.string = prompt
                            copiedForAI = true
                        } label: {
                            Label {
                                if copiedForAI {
                                    Text("Copied for AI", bundle: .module)
                                } else {
                                    Text("Copy for AI", bundle: .module)
                                }
                            } icon: {
                                Image(systemName: copiedForAI ? "checkmark" : "sparkles.rectangle.stack")
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .accessibilityIdentifier("builder.copyForAI")

                        if run.succeeded,
                           let draftName = request.operation.draftNameForConnect,
                           let onConnectDraft {
                            Button {
                                onConnectDraft(draftName)
                            } label: {
                                Label { Text("Connect", bundle: .module) } icon: { Image(systemName: "link") }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!canConnectDraft)
                            .accessibilityIdentifier("builder.connectFromReport")
                        }
                    }
                    .padding(.top, 2)
                }

                DisclosureGroup {
                    Text(verbatim: rawReport).font(.caption.monospaced()).textSelection(.enabled)
                } label: {
                    Text("Full Log", bundle: .module)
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

    private func icon(for severity: ParsedImportReport.Severity) -> String {
        switch severity {
        case .success: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .error: "xmark.octagon.fill"
        case .info: "info.circle"
        }
    }

    private func color(for severity: ParsedImportReport.Severity) -> Color {
        switch severity {
        case .success: .green
        case .warning: .orange
        case .error: .red
        case .info: .secondary
        }
    }

    private var screenshotStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(alignment: .top, spacing: 12) {
                ForEach(Array(screenshots.enumerated()), id: \.element.id) { index, screenshot in
                    Button {
                        selectedScreenshotIndex = index
                    } label: {
                        VStack(spacing: 4) {
                            if let image = UIImage(data: screenshot.data) {
                                Image(uiImage: image)
                                    .resizable()
                                    .scaledToFit()
                                    .frame(height: 300)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10)
                                            .strokeBorder(.separator, lineWidth: 0.5)
                                    )
                            }
                            screenshotLabel(for: screenshot)
                                .foregroundStyle(.primary)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .accessibilityIdentifier("builder.screenshots")
        .sheet(isPresented: Binding(
            get: { selectedScreenshotIndex != nil },
            set: { if !$0 { selectedScreenshotIndex = nil } }
        )) {
            if let initial = selectedScreenshotIndex {
                ScreenshotGallerySheet(screenshots: screenshots, initialIndex: initial)
            }
        }
    }

    @ViewBuilder
    private func screenshotLabel(for screenshot: LaunchScreenshot) -> some View {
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
}

/// Fullscreen swipeable viewer for Simulator launch screenshots.
private struct ScreenshotGallerySheet: View {
    let screenshots: [LaunchScreenshot]
    @State private var selection: Int
    @Environment(\.dismiss) private var dismiss

    init(screenshots: [LaunchScreenshot], initialIndex: Int) {
        self.screenshots = screenshots
        _selection = State(initialValue: initialIndex)
    }

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            TabView(selection: $selection) {
                ForEach(Array(screenshots.enumerated()), id: \.element.id) { index, screenshot in
                    VStack(spacing: 12) {
                        if let image = UIImage(data: screenshot.data) {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                                .shadow(radius: 6)
                                .padding()
                        }
                        Text(verbatim: screenshot.name)
                            .font(.subheadline.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .automatic))
            .navigationTitle(Text("Simulator Preview", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button { dismiss() } label: { Text("Done", bundle: .module) }
                }
            }
        }
    }
}

/// Guided GUI flow for adding a Feature from the catalog, user's repositories,
/// or any Git URL, with automatic detection of JibunKit Feature vs. standard iOS app.
struct AddAppSheet: View {
    private enum SourceTab: String, CaseIterable {
        case catalog
        case myRepos
        case url
    }

    @Bindable var model: BuilderModel
    let onStart: (FeatureImportOperation) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var tab: SourceTab = .catalog
    @State private var repository = ""
    @State private var ref = ""
    @State private var path = ""
    @State private var name = ""
    @State private var showAdvanced = false
    @State private var isDetecting = false
    @State private var detection: RepositoryKindDetection?

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                Section {
                    Picker(selection: $tab) {
                        Text("Catalog", bundle: .module).tag(SourceTab.catalog)
                        Text("My Repos", bundle: .module).tag(SourceTab.myRepos)
                        Text("Git URL", bundle: .module).tag(SourceTab.url)
                    } label: {
                        Text("Source", bundle: .module)
                    }
                    .pickerStyle(.segmented)
                }

                switch tab {
                case .catalog:
                    catalogSection
                case .myRepos:
                    myReposSection
                case .url:
                    urlSection
                }
            }
            .navigationTitle(Text("Add an App or Feature", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                }
            }
            .task {
                async let loadCat: Void = model.loadCatalog()
                async let loadRepos: Void = model.loadUserRepositories()
                _ = await (loadCat, loadRepos)
            }
        }
    }

    @ViewBuilder
    private var catalogSection: some View {
        Section {
            if model.isLoadingCatalog {
                HStack {
                    ProgressView()
                    Text("Loading catalog…", bundle: .module)
                }
            } else if model.catalog.isEmpty {
                Text("No catalog entries found. Switch to My Repos or Git URL to import any repository.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.catalog) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(verbatim: entry.name).font(.headline)
                            Spacer()
                            Button {
                                onStart(.add(
                                    repository: entry.repository,
                                    ref: entry.ref,
                                    path: entry.path,
                                    name: entry.name
                                ))
                                dismiss()
                            } label: {
                                Text("Import", bundle: .module)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        Text(verbatim: entry.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(verbatim: entry.path.isEmpty ? entry.repository : "\(entry.repository) · \(entry.path)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        } header: {
            Text("Curated Mini Apps", bundle: .module)
        }
    }

    @ViewBuilder
    private var myReposSection: some View {
        Section {
            if model.isLoadingRepositories {
                HStack {
                    ProgressView()
                    Text("Loading repositories…", bundle: .module)
                }
            } else if model.userRepositories.isEmpty {
                Text("No other repositories were returned for this token. Use Git URL to enter any repository.", bundle: .module)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(model.userRepositories) { repo in
                    Button {
                        repository = repo.fullName
                        ref = ""
                        path = ""
                        name = RepositoryKindDetection.suggestFeatureName(from: repo.fullName)
                        detection = nil
                        tab = .url
                        Task { await runDetection() }
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(verbatim: repo.fullName)
                                    .foregroundStyle(.primary)
                                if repo.isPrivate {
                                    Image(systemName: "lock.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            if let summary = repo.summary, !summary.isEmpty {
                                Text(verbatim: summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }
                }
            }
        } header: {
            Text("Your GitHub Repositories", bundle: .module)
        }
    }

    @ViewBuilder
    private var urlSection: some View {
        Section {
            TextField(String(localized: "https://github.com/OWNER/REPO", bundle: .module), text: $repository)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("builder.import.repository")
                .onChange(of: repository) { _, newValue in
                    detection = nil
                    if name.isEmpty {
                        name = RepositoryKindDetection.suggestFeatureName(from: newValue)
                    }
                }
            Button {
                Task { await runDetection() }
            } label: {
                HStack {
                    if isDetecting {
                        ProgressView()
                    } else {
                        Image(systemName: "sparkle.magnifyingglass")
                    }
                    Text("Inspect Repository Type", bundle: .module)
                }
            }
            .disabled(repositoryURL.isEmpty || isDetecting)
            .accessibilityIdentifier("builder.detectKind")
        } header: {
            Text("Repository", bundle: .module)
        }

        if let detection {
            Section {
                switch detection {
                case let .jibunkitFeature(id, _):
                    Label {
                        Text("JibunKit Feature detected. Ready to import directly.", bundle: .module)
                    } icon: {
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                    if let id, !id.isEmpty {
                        LabeledContent { Text(verbatim: id).monospaced() } label: { Text("Feature ID", bundle: .module) }
                    }
                    Button {
                        onStart(.add(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: effectiveName))
                        dismiss()
                    } label: {
                        Text("Import", bundle: .module)
                    }
                    .buttonStyle(.borderedProminent)
                case .standardApp:
                    Label {
                        Text("Standard iOS app detected. Migrate imports it safely as a draft.", bundle: .module)
                    } icon: {
                        Image(systemName: "wand.and.stars").foregroundStyle(.blue)
                    }
                    Button {
                        onStart(.migrate(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: effectiveName))
                        dismiss()
                    } label: {
                        Text("Migrate the App", bundle: .module)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(effectiveName.isEmpty)
                    .accessibilityIdentifier("builder.migrate")
                    Button {
                        onStart(.inspect(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path)))
                        dismiss()
                    } label: {
                        Text("Check Compatibility", bundle: .module)
                    }
                    .accessibilityIdentifier("builder.inspect")
                case .unknown:
                    Label {
                        Text("Could not inspect directly (private or non-GitHub). Choose an action below.", bundle: .module)
                    } icon: {
                        Image(systemName: "questionmark.circle").foregroundStyle(.orange)
                    }
                }
            } header: {
                Text("Detected", bundle: .module)
            }
        }

        Section {
            DisclosureGroup(isExpanded: $showAdvanced) {
                TextField(String(localized: "Name under Modules", bundle: .module), text: $name)
                TextField(String(localized: "Branch, tag or commit", bundle: .module), text: $ref)
                TextField(String(localized: "Directory in the repository", bundle: .module), text: $path)
            } label: {
                Text("Advanced Options", bundle: .module)
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        }

        if detection == nil || { if case .unknown = detection { return true }; return false }() {
            Section {
                Button {
                    onStart(.add(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: trimmed(name)))
                    dismiss()
                } label: {
                    Text("Import", bundle: .module)
                }
                .disabled(repositoryURL.isEmpty)

                Button {
                    onStart(.inspect(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path)))
                    dismiss()
                } label: {
                    Text("Check Compatibility", bundle: .module)
                }
                .disabled(repositoryURL.isEmpty)
                .accessibilityIdentifier("builder.inspect")

                Button {
                    onStart(.migrate(repository: repositoryURL, ref: trimmed(ref), path: trimmed(path), name: effectiveName))
                    dismiss()
                } label: {
                    Text("Migrate the App", bundle: .module)
                }
                .disabled(repositoryURL.isEmpty || effectiveName.isEmpty)
                .accessibilityIdentifier("builder.migrate")
            } footer: {
                Text("Check Compatibility commits nothing. Migrate imports an iOS app as a draft (requires a name).",
                     bundle: .module)
            }
        }
    }

    private func runDetection() async {
        isDetecting = true
        defer { isDetecting = false }
        let result = await model.detectRepositoryKind(slug: repository, ref: trimmed(ref), path: trimmed(path))
        detection = result
        if trimmed(name).isEmpty && !result.suggestedName.isEmpty {
            name = result.suggestedName
        }
    }

    private var effectiveName: String {
        let explicit = trimmed(name)
        if !explicit.isEmpty { return explicit }
        return RepositoryKindDetection.suggestFeatureName(from: trimmed(path).isEmpty ? repository : path)
    }

    private var repositoryURL: String {
        BuildRepository(slug: repository, branch: "main").map { "https://github.com/\($0.slug)" } ?? trimmed(repository)
    }

    private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}

/// GUI sheet for creating a new Feature package on GitHub from a starter template.
struct NewFeatureSheet: View {
    let onCreate: (String, NewFeatureTemplate) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var template: NewFeatureTemplate = .blank

    private var normalizedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isValidSwiftName: Bool {
        guard let first = normalizedName.first, first.isUppercase, first.isASCII else { return false }
        return normalizedName.allSatisfy { ($0.isLetter || $0.isNumber) && $0.isASCII }
    }

    var body: some View {
        NavigationStack { // jibunkit: allow navigation-stack
            Form {
                Section {
                    TextField(String(localized: "Feature Name (e.g. Notes)", bundle: .module), text: $name)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("builder.newFeature.name")
                } header: {
                    Text("Name", bundle: .module)
                } footer: {
                    Text("Use an UpperCamelCase Swift name starting with A–Z (for example, Notes or HabitTracker).", bundle: .module)
                }

                Section {
                    ForEach(NewFeatureTemplate.allCases) { item in
                        Button {
                            template = item
                        } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: template == item ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(template == item ? .blue : .secondary)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 2) {
                                    templateTitle(for: item)
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                    templateSubtitle(for: item)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Starter Template", bundle: .module)
                }
            }
            .navigationTitle(Text("Create a New Mini App", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { dismiss() } label: { Text("Cancel", bundle: .module) }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        onCreate(normalizedName, template)
                        dismiss()
                    } label: {
                        Text("Create", bundle: .module)
                    }
                    .disabled(!isValidSwiftName)
                    .accessibilityIdentifier("builder.newFeature.create")
                }
            }
        }
    }

    @ViewBuilder
    private func templateTitle(for item: NewFeatureTemplate) -> some View {
        switch item {
        case .blank: Text("Blank Starter", bundle: .module)
        case .swiftdata: Text("SwiftData Storage", bundle: .module)
        case .api: Text("API Client", bundle: .module)
        }
    }

    @ViewBuilder
    private func templateSubtitle(for item: NewFeatureTemplate) -> some View {
        switch item {
        case .blank: Text("Minimal SwiftUI view and standalone example app.", bundle: .module)
        case .swiftdata: Text("List and editor backed by isolated MiniAppFiles storage.", bundle: .module)
        case .api: Text("Async networking screen using ephemeral URLSession.", bundle: .module)
        }
    }
}
#endif
