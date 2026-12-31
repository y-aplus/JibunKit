import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation

public enum BuilderNotificationConsent: Sendable {
    case notDetermined, allowed, denied
}

/// An optional local notification at the time a build is usually finished, so
/// the app need not stay open. It is a reminder to check, not a completion
/// signal.
public struct BuilderNotifications: Sendable {
    public var consent: @MainActor @Sendable () -> BuilderNotificationConsent
    public var setConsent: @MainActor @Sendable (Bool) -> Void
    public var schedule: @Sendable (Date) async throws -> Void
    public var cancel: @Sendable () async -> Void

    public init(consent: @escaping @MainActor @Sendable () -> BuilderNotificationConsent,
                setConsent: @escaping @MainActor @Sendable (Bool) -> Void,
                schedule: @escaping @Sendable (Date) async throws -> Void,
                cancel: @escaping @Sendable () async -> Void) {
        self.consent = consent
        self.setConsent = setConsent
        self.schedule = schedule
        self.cancel = cancel
    }
}

public struct BuilderEnvironment: Sendable {
    public var storage: any BuilderStorage
    public var transport: any BuildHTTPTransport
    /// Where downloaded IPAs are kept until the next build.
    public var ipaDirectory: URL
    public var notifications: BuilderNotifications?
    /// The build of the running app; nil when it was built outside GitHub.
    public var installedBuild: InstalledBuild?
    /// Last time the Shortcuts intent ran on this device, used to detect a
    /// missing shortcut when returning to Build.
    public var lastShortcutRun: (@Sendable () -> Date?)?

    public init(storage: any BuilderStorage, transport: any BuildHTTPTransport, ipaDirectory: URL,
                notifications: BuilderNotifications? = nil, installedBuild: InstalledBuild? = InstalledBuild.current,
                lastShortcutRun: (@Sendable () -> Date?)? = nil) {
        self.storage = storage
        self.transport = transport
        self.ipaDirectory = ipaDirectory
        self.notifications = notifications
        self.installedBuild = installedBuild
        self.lastShortcutRun = lastShortcutRun
    }
}

@MainActor
@Observable
final class BuilderModel {
    let environment: BuilderEnvironment
    var slug = ""
    var branch = "main"
    /// Empty means `BuildRepository.defaultUpstream`.
    var upstreamSlug = ""
    var upstreamStatus: UpstreamStatus?
    var upstreamError: String?
    /// A published build of the branch that is newer than this app.
    var newerBuild: BuildRun?
    /// The branch's builds that GitHub still keeps, read when their list opens.
    var publishedBuilds: [PublishedBuild] = []
    var isLoadingPublishedBuilds = false
    var tokenInput = ""
    var hasToken = false
    var state = BuilderState()
    /// The branch's JibunKitImports.json, read when the screen refreshes.
    var imported: [ImportedFeature] = []
    /// Connected Features under `Modules/` on the branch, read when the screen refreshes.
    var moduleFeatures: [BuildableFeature] = []
    /// Whether `moduleFeatures` has been loaded from the branch at least once.
    var hasLoadedModules = false
    /// The branch's draft Features, read when the screen refreshes.
    var drafts: [DraftFeature] = []
    /// The screenshots of the last Simulator check or migration, read once it has finished.
    var screenshots: [LaunchScreenshot] = []
    private var screenshotsRunID: Int?
    /// Fine-grained step progress of the active build or feature workflow run.
    var buildStepProgress: WorkflowStepProgress?
    var importStepProgress: WorkflowStepProgress?
    /// Connection and workflow readiness diagnostics for the configured repository.
    var diagnostics: RepositoryDiagnostics?
    var isDiagnosing = false
    /// Curated mini-app catalog and accessible GitHub repositories for GUI pickers.
    var catalog: [CatalogFeature] = []
    var isLoadingCatalog = false
    var userRepositories: [UserRepositorySummary] = []
    var isLoadingRepositories = false
    var ipaURL: URL?
    var message: String?
    var isError = false
    var isWorking = false
    var showingShortcutSetup = false
    var showingBariStoreSetup = false
    var shortcutSetupError: String?
    private var pendingShortcutAttemptAt: Date?
    private var leftAppForShortcut = false
    /// 画面全体のリフレッシュが重複実行されるのを防ぐ。
    private var isRefreshing = false

    init(environment: BuilderEnvironment) {
        self.environment = environment
        do {
            state = try environment.storage.loadState()
            hasToken = try environment.storage.token() != nil
        } catch {
            show(error)
        }
        slug = state.repository?.slug ?? ""
        branch = state.repository?.branch ?? "main"
        upstreamSlug = state.upstream?.slug ?? ""
        if case .finished(let run) = progress, run.succeeded,
           FileManager.default.fileExists(atPath: ipaFile(for: run).path) {
            ipaURL = ipaFile(for: run)
        }
    }

    var progress: BuildProgress { BuildProgress(state.request) }

    var isBuilding: Bool {
        switch progress {
        case .waiting, .running: true
        case .none, .finished: false
        }
    }

    var isConfigured: Bool { state.repository != nil && hasToken }

    var upstream: BuildRepository { state.upstream ?? .defaultUpstream }

    /// Upstream JibunKit's own repository has no upstream to compare with.
    var comparesWithUpstream: Bool { isConfigured && state.repository?.slug != upstream.slug }

    /// Whether the newer build can replace the last build, which the
    /// download, share and SideStore buttons and the shortcut use.
    var canUseNewerBuild: Bool {
        guard let newerBuild, newerBuild.id != state.request?.run?.id, !isWorking,
              newerBuild.id > (state.skippedNewerRunID ?? 0) else { return false }
        switch progress {
        case .waiting, .running: return false
        case .none, .finished: return true
        }
    }

    var canBuild: Bool {
        guard isConfigured, !isWorking else { return false }
        switch progress {
        case .waiting, .running: return false
        case .none, .finished: return true
        }
    }

    /// Whether the last build is an earlier one chosen from the published builds.
    var isEarlierBuildChosen: Bool {
        guard let skipped = state.skippedNewerRunID, let run = state.request?.run else { return false }
        return run.id < skipped
    }

    /// The succeeded build ready to install or download, preferring a newer
    /// build discovered on the branch.
    var installableRun: BuildRun? {
        if canUseNewerBuild, let newerBuild { return newerBuild }
        if case .finished(let run) = progress, run.succeeded { return run }
        return nil
    }

    /// Whether the currently downloaded IPA matches `installableRun`.
    var readyIPAURL: URL? {
        guard !canUseNewerBuild else { return nil }
        return ipaURL
    }

    /// Bundled sample Features plus connected Features under `Modules/`.
    var buildableFeatures: [BuildableFeature] {
        var seen = Set<String>()
        return (BuildableFeature.bundledSamples + moduleFeatures).filter { seen.insert($0.id).inserted }
    }

    var excludedFeatureIDSet: Set<String> {
        Set(state.excludedFeatureIDs.filter { $0 != "builder" })
    }

    /// Excluded Features currently present on the branch (or bundled).
    var excludedFeatures: [BuildableFeature] {
        let excluded = excludedFeatureIDSet
        return buildableFeatures.filter { !$0.isRequired && excluded.contains($0.id) }
    }

    var includedFeatureCount: Int {
        buildableFeatures.count - excludedFeatures.count
    }

    var activeExcludedFeatureIDs: [String] {
        if hasLoadedModules {
            return excludedFeatures.map(\.id).sorted()
        }
        return excludedFeatureIDSet.sorted()
    }

    func isIncluded(_ feature: BuildableFeature) -> Bool {
        feature.isRequired || !excludedFeatureIDSet.contains(feature.id)
    }

    func setIncluded(_ included: Bool, for feature: BuildableFeature) {
        guard !feature.isRequired else { return }
        var updated = excludedFeatureIDSet
        if included {
            updated.remove(feature.id)
        } else {
            updated.insert(feature.id)
        }
        state.excludedFeatureIDs = updated.sorted()
        do {
            try environment.storage.saveState(state)
        } catch {
            show(error)
        }
    }

    var installer: BuildInstaller { state.installer }
    var bariStoreScheme: BariStoreAppScheme { state.bariStoreScheme }

    func setInstaller(_ installer: BuildInstaller) {
        guard state.installer != installer else { return }
        state.installer = installer
        do {
            try environment.storage.saveState(state)
        } catch {
            show(error)
        }
    }

    func setBariStoreScheme(_ scheme: BariStoreAppScheme) {
        guard state.bariStoreScheme != scheme else { return }
        state.bariStoreScheme = scheme
        do {
            try environment.storage.saveState(state)
        } catch {
            show(error)
        }
    }

    func saveSettings() {
        guard let repository = BuildRepository(slug: slug, branch: branch) else {
            show(BuilderText.localized("Enter the repository as OWNER/REPO."), isError: true)
            return
        }
        let upstreamText = upstreamSlug.trimmingCharacters(in: .whitespacesAndNewlines)
        let upstream = BuildRepository(slug: upstreamText, branch: "main")
        guard upstreamText.isEmpty || upstream != nil else {
            show(BuilderText.localized("Enter the upstream as OWNER/REPO, or leave it empty."), isError: true)
            return
        }
        do {
            let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty {
                try environment.storage.setToken(token)
                tokenInput = ""
                hasToken = true
            }
            if state.repository != repository {
                state.skippedNewerRunID = nil
                publishedBuilds = []
            }
            state.repository = repository
            state.upstream = upstream == .defaultUpstream ? nil : upstream
            upstreamSlug = state.upstream?.slug ?? ""
            try environment.storage.saveState(state)
            upstreamStatus = nil
            newerBuild = nil
            diagnostics = nil
            show(BuilderText.localized("Saved"), isError: false)
        } catch {
            show(error)
        }
    }

    func removeToken() {
        do {
            try environment.storage.setToken(nil)
            hasToken = false
            show(BuilderText.localized("Removed the token"), isError: false)
        } catch {
            show(error)
        }
    }

    func startBuild(notify: Bool) async {
        guard let client = client() else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let requestedAt = Date()
            try await client.requestBuild(excluding: activeExcludedFeatureIDs)
            removeDownloadedIPAs()
            state.request = BuildRequest(requestedAt: requestedAt)
            try environment.storage.saveState(state)
            if notify, let notifications = environment.notifications {
                await notifications.cancel()
                try? await notifications.schedule(requestedAt + BuildTiming.expectedDuration)
            }
            show(BuilderText.localized("Build requested."), isError: false)
        } catch {
            show(error)
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        guard let client = client() else {
            imported = []
            moduleFeatures = []
            hasLoadedModules = false
            drafts = []
            upstreamStatus = nil
            newerBuild = nil
            return
        }
        // 各セクションのネットワーク取得を並列実行して画面の更新を高速化する。
        async let buildTask: Void = refreshBuild(using: client)
        async let importTask: Void = refreshImportAndScreenshots(using: client)
        async let importedTask: Void = loadImported(using: client)
        async let upstreamTask: Void = loadUpstream(using: client)
        async let newerBuildTask: Void = loadNewerBuild(using: client)
        _ = await (buildTask, importTask, importedTask, upstreamTask, newerBuildTask)
    }

    func loadNewerBuild() async {
        guard let client = client() else {
            newerBuild = nil
            return
        }
        await loadNewerBuild(using: client)
    }

    private func loadNewerBuild(using client: GitHubBuildClient) async {
        guard let installed = environment.installedBuild else {
            newerBuild = nil
            return
        }
        do {
            newerBuild = try await client.newerBuild(than: installed)
        } catch {
            show(error)
        }
    }

    func useNewerBuild() {
        guard canUseNewerBuild, let run = newerBuild else { return }
        removeDownloadedIPAs()
        state.request = BuildRequest(requestedAt: run.createdAt, run: run)
        state.skippedNewerRunID = nil
        do {
            try environment.storage.saveState(state)
            message = nil
        } catch {
            show(error)
        }
    }

    func loadPublishedBuilds() async {
        guard !isLoadingPublishedBuilds, let client = client() else { return }
        isLoadingPublishedBuilds = true
        defer { isLoadingPublishedBuilds = false }
        do {
            publishedBuilds = try await client.publishedBuilds()
        } catch {
            show(error)
        }
    }

    /// Downloads `build` and makes it the build that the install, download and
    /// share buttons and the shortcut use. The previous choice and its IPA stay
    /// when this fails, for example because GitHub no longer keeps the build.
    func choose(_ build: PublishedBuild) async -> Bool {
        guard canBuild, let client = client() else { return false }
        isWorking = true
        defer { isWorking = false }
        message = nil
        let file = ipaFile(for: build.run)
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try await client.downloadIPA(runID: build.id, to: file)
            }
            let newest = (publishedBuilds.map(\.id) + [newerBuild?.id, environment.installedBuild?.runID].compactMap { $0 }).max()
            var updated = state
            updated.request = BuildRequest(requestedAt: build.run.createdAt, run: build.run)
            updated.skippedNewerRunID = newest.flatMap { $0 > build.id ? $0 : nil }
            try environment.storage.saveState(updated)
            state = updated
        } catch {
            if state.request?.run?.id != build.id {
                try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            }
            show(error)
            if let error = error as? BuildClientError, error == .missingIPA {
                publishedBuilds.removeAll { $0.id == build.id }
            }
            return false
        }
        removeDownloadedIPAs(except: file)
        ipaURL = file
        return true
    }

    func loadUpstream() async {
        guard let client = client() else {
            upstreamStatus = nil
            return
        }
        await loadUpstream(using: client)
    }

    private func loadUpstream(using client: GitHubBuildClient) async {
        guard comparesWithUpstream else {
            upstreamStatus = nil
            return
        }
        do {
            upstreamStatus = try await client.upstreamStatus(of: upstream)
            upstreamError = nil
        } catch {
            guard !Self.isCancellation(error) else { return }
            upstreamError = error.localizedDescription
        }
    }

    /// 他のボタン操作をブロックせずに、実行中のビルド状態を更新する。
    func refreshBuild() async {
        guard let client = client() else { return }
        await refreshBuild(using: client)
    }

    private func refreshBuild(using client: GitHubBuildClient) async {
        guard let request = state.request, !(request.run?.isFinished ?? false) else {
            buildStepProgress = nil
            return
        }
        do {
            let updated = try await client.refresh(request)
            state.request = updated
            try environment.storage.saveState(state)
            if let run = updated.run, !run.isFinished {
                buildStepProgress = try? await client.runProgress(runID: run.id)
            } else {
                buildStepProgress = nil
            }
            if updated.run != nil {
                message = nil
                isError = false
            }
        } catch {
            show(error)
        }
    }

    var importProgress: BuildProgress { state.importRequest?.progress ?? .none }

    var isImporting: Bool {
        switch importProgress {
        case .waiting, .running: true
        case .none, .finished: false
        }
    }

    var canImport: Bool { isConfigured && !isWorking && !isImporting }

    func startUpstreamSync(verifyMode: String = "launch") async {
        guard comparesWithUpstream else { return }
        await startImport(.syncUpstream(upstream: upstream.slug, ref: upstream.branch, verifyMode: verifyMode))
    }

    func startImport(_ operation: FeatureImportOperation) async {
        guard let client = client() else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let requestedAt = Date()
            try await client.requestImport(operation)
            state.importRequest = ImportRequest(operation: operation, requestedAt: requestedAt)
            try environment.storage.saveState(state)
            screenshots = []
            screenshotsRunID = nil
            switch operation {
            case .inspect, .add, .update, .remove, .scaffold:
                show(BuilderText.localized("Requested (~1 min)."), isError: false)
            case .migrate, .connect:
                show(BuilderText.localized("Requested (~10 min)."), isError: false)
            case let .launch(draft, _, changedOnly, _, _):
                if !draft.isEmpty || changedOnly {
                    show(BuilderText.localized("Requested (~5 min)."), isError: false)
                } else {
                    show(BuilderText.localized("Requested (~10 min)."), isError: false)
                }
            case let .syncUpstream(_, _, verifyMode):
                switch verifyMode {
                case "fast":
                    show(BuilderText.localized("Requested (~1 min)."), isError: false)
                case "compile":
                    show(BuilderText.localized("Requested (~10 min)."), isError: false)
                default:
                    show(BuilderText.localized("Requested (~15 min)."), isError: false)
                }
            }
        } catch {
            show(error)
        }
    }

    /// Follows the last import without blocking the other buttons, so the
    /// screen can poll it while it runs.
    func refreshImport() async {
        guard let client = client() else { return }
        await refreshImport(using: client)
    }

    private func refreshImportAndScreenshots(using client: GitHubBuildClient) async {
        await refreshImport(using: client)
        await loadScreenshots(using: client)
    }

    private func refreshImport(using client: GitHubBuildClient) async {
        guard let request = state.importRequest, !(request.run?.isFinished ?? false) || request.report == nil else {
            importStepProgress = nil
            return
        }
        do {
            let updated = try await client.refresh(request)
            state.importRequest = updated
            try environment.storage.saveState(state)
            if let run = updated.run, !run.isFinished {
                importStepProgress = try? await client.runProgress(runID: run.id)
            } else {
                importStepProgress = nil
            }
            if updated.run != nil {
                message = nil
                isError = false
            }
            if updated.run?.isFinished == true, request.run?.isFinished != true {
                // Updating `state.importRequest` flips `isImporting` to false, which
                // cancels SwiftUI's `.task(id: model.isImporting)` polling task. Run
                // the post-completion reloads in an unstructured Task so they do not
                // inherit that cancellation, while awaiting `.value` for callers/tests.
                let reloadTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    if updated.operation.isUpstreamSync {
                        async let reloadImported: Void = self.loadImported(using: client)
                        async let reloadUpstream: Void = self.loadUpstream(using: client)
                        _ = await (reloadImported, reloadUpstream)
                    } else {
                        async let reloadImported: Void = self.loadImported(using: client)
                        async let reloadScreenshots: Void = self.loadScreenshots(using: client)
                        _ = await (reloadImported, reloadScreenshots)
                    }
                }
                await reloadTask.value
            }
        } catch {
            show(error)
        }
    }

    func loadImported() async {
        guard let client = client() else {
            imported = []
            moduleFeatures = []
            hasLoadedModules = false
            drafts = []
            return
        }
        await loadImported(using: client)
    }

    private func loadImported(using client: GitHubBuildClient) async {
        do {
            async let fetchedImported = client.importedFeatures()
            async let fetchedModules = client.branchModules()
            let (importedList, branchModules) = try await (fetchedImported, fetchedModules)
            imported = importedList
            moduleFeatures = branchModules.features
            hasLoadedModules = true
            drafts = branchModules.drafts
        } catch {
            show(error)
        }
    }

    func loadScreenshots() async {
        guard let client = client() else { return }
        await loadScreenshots(using: client)
    }

    private func loadScreenshots(using client: GitHubBuildClient) async {
        guard let request = state.importRequest, request.operation.takesScreenshots,
              let run = request.run, run.isFinished, run.id != screenshotsRunID else { return }
        do {
            screenshots = try await client.launchScreenshots(runID: run.id)
            screenshotsRunID = run.id
        } catch {
            show(error)
        }
    }

    func downloadIPA() async {
        if canUseNewerBuild { useNewerBuild() }
        guard case .finished(let run) = progress, run.succeeded, let client = client() else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let file = ipaFile(for: run)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await client.downloadIPA(runID: run.id, to: file)
            ipaURL = file
            message = nil
        } catch {
            show(error)
        }
    }

    /// Downloads the installable build's IPA in the foreground when not already
    /// cached on disk, then records the shortcut attempt and returns the
    /// Shortcuts URL to open. Returns `nil` when no succeeded build is ready or
    /// when downloading fails, leaving the error visible in Builder.
    func prepareAndBeginShortcutInstall(now: Date? = nil) async -> URL? {
        if canUseNewerBuild { useNewerBuild() }
        guard case .finished(let run) = progress, run.succeeded else { return nil }
        let file = ipaFile(for: run)
        if FileManager.default.fileExists(atPath: file.path) {
            ipaURL = file
        } else {
            await downloadIPA()
        }
        guard ipaURL == file, FileManager.default.fileExists(atPath: file.path) else {
            return nil
        }
        return beginShortcutInstall(now: now ?? Date())
    }

    /// Selects a newer build if present, records the launch attempt and returns
    /// the Shortcuts URL to run without `x-error`, so Shortcuts displays native
    /// error dialogs (such as SideStore VPN errors) instead of redirecting away.
    func beginShortcutInstall(now: Date = Date()) -> URL {
        if canUseNewerBuild { useNewerBuild() }
        pendingShortcutAttemptAt = now
        leftAppForShortcut = false
        shortcutSetupError = nil
        return BuiltIPA.shortcutURL(named: BuiltIPA.shortcutName)
    }

    /// Resolves a fresh, token-free HTTPS storage URL for the installable build
    /// and wraps it in a BariStore link (`ashell://baristore%20open%20ipa.…`).
    func prepareBariStoreInstall() async -> URL? {
        if canUseNewerBuild { useNewerBuild() }
        guard case .finished(let run) = progress, run.succeeded, let client = client() else { return nil }
        isWorking = true
        defer { isWorking = false }
        do {
            let downloadURL = try await client.ipaDownloadURL(runID: run.id)
            guard let link = BuiltIPA.bariStoreURL(for: downloadURL, scheme: state.bariStoreScheme) else {
                throw BuildClientError.invalidResponse
            }
            message = nil
            isError = false
            return link
        } catch {
            show(error)
            return nil
        }
    }

    func handleBariStoreOpenResult(accepted: Bool) {
        if !accepted {
            showingBariStoreSetup = true
        }
    }

    func handleShortcutOpenResult(accepted: Bool) {
        if !accepted {
            pendingShortcutAttemptAt = nil
            leftAppForShortcut = false
            showingShortcutSetup = true
        }
    }

    func cancelPendingShortcutAttempt() {
        pendingShortcutAttemptAt = nil
        leftAppForShortcut = false
    }

    func handleIncomingURL(_ url: URL) {
        guard let error = BuiltIPA.shortcutError(from: url) else { return }
        cancelPendingShortcutAttempt()
        shortcutSetupError = error.isEmpty ? nil : error
        showingShortcutSetup = true
    }

    func handleScenePhaseChange(isActive: Bool) {
        if !isActive {
            if pendingShortcutAttemptAt != nil { leftAppForShortcut = true }
            return
        }
        guard leftAppForShortcut, let attempt = pendingShortcutAttemptAt else { return }
        pendingShortcutAttemptAt = nil
        leftAppForShortcut = false
        guard let lastRunProvider = environment.lastShortcutRun else { return }
        if let lastRun = lastRunProvider(), lastRun >= attempt {
            return
        }
        showingShortcutSetup = true
    }

    func runDiagnostics() async {
        guard let client = client() else {
            diagnostics = nil
            return
        }
        isDiagnosing = true
        defer { isDiagnosing = false }
        diagnostics = await client.diagnoseRepository()
    }

    func loadCatalog() async {
        guard let client = client() else { return }
        isLoadingCatalog = true
        defer { isLoadingCatalog = false }
        do {
            let local = try await client.fetchCatalog(from: client.repository)
            if !local.isEmpty {
                catalog = local
                return
            }
            if comparesWithUpstream {
                catalog = try await client.fetchCatalog(from: upstream)
            } else {
                catalog = []
            }
        } catch {
            guard !Self.isCancellation(error) else { return }
            catalog = []
        }
    }

    func loadUserRepositories() async {
        guard let client = client() else { return }
        isLoadingRepositories = true
        defer { isLoadingRepositories = false }
        do {
            userRepositories = try await client.accessibleRepositories()
        } catch {
            guard !Self.isCancellation(error) else { return }
            userRepositories = []
        }
    }

    func detectRepositoryKind(slug: String, ref: String = "", path: String = "") async -> RepositoryKindDetection {
        guard let target = BuildRepository(slug: slug, branch: ref.isEmpty ? "main" : ref),
              let client = client() else {
            let fallback = RepositoryKindDetection.suggestFeatureName(from: path.isEmpty ? slug : path)
            return .unknown(suggestedName: fallback)
        }
        return await client.detectRepositoryKind(target, path: path)
    }

    func startScaffold(name: String, template: NewFeatureTemplate) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        await startImport(.scaffold(name: trimmed, template: template.rawValue))
    }

    private func client() -> GitHubBuildClient? {
        do {
            guard let repository = state.repository, let token = try environment.storage.token() else { return nil }
            return GitHubBuildClient(repository: repository, token: token, transport: environment.transport)
        } catch {
            show(error)
            return nil
        }
    }

    private func ipaFile(for run: BuildRun) -> URL {
        BuiltIPA.file(for: run, in: environment.ipaDirectory)
    }

    private func removeDownloadedIPAs() {
        try? FileManager.default.removeItem(at: environment.ipaDirectory)
        ipaURL = nil
    }

    private func removeDownloadedIPAs(except kept: URL) {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: environment.ipaDirectory, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent != kept.deletingLastPathComponent().lastPathComponent {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let urlError = error as? URLError, urlError.code == .cancelled { return true }
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled
    }

    private func show(_ error: Error) {
        guard !Self.isCancellation(error) else { return }
        show(error.localizedDescription, isError: true)
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        self.isError = isError
    }
}
