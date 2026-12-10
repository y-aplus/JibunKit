import Foundation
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

    public init(storage: any BuilderStorage, transport: any BuildHTTPTransport, ipaDirectory: URL,
                notifications: BuilderNotifications? = nil, installedBuild: InstalledBuild? = InstalledBuild.current) {
        self.storage = storage
        self.transport = transport
        self.ipaDirectory = ipaDirectory
        self.notifications = notifications
        self.installedBuild = installedBuild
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
    var tokenInput = ""
    var hasToken = false
    var state = BuilderState()
    /// The branch's JibunKitImports.json, read when the screen refreshes.
    var imported: [ImportedFeature] = []
    /// The branch's draft Features, read when the screen refreshes.
    var drafts: [DraftFeature] = []
    /// The screenshots of the last Simulator check or migration, read once it has finished.
    var screenshots: [LaunchScreenshot] = []
    private var screenshotsRunID: Int?
    var ipaURL: URL?
    var message: String?
    var isError = false
    var isWorking = false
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
        guard let newerBuild, newerBuild.id != state.request?.run?.id, !isWorking else { return false }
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
            state.repository = repository
            state.upstream = upstream == .defaultUpstream ? nil : upstream
            upstreamSlug = state.upstream?.slug ?? ""
            try environment.storage.saveState(state)
            upstreamStatus = nil
            newerBuild = nil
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
            try await client.requestBuild()
            removeDownloadedIPAs()
            state.request = BuildRequest(requestedAt: requestedAt)
            try environment.storage.saveState(state)
            if notify, let notifications = environment.notifications {
                await notifications.cancel()
                try? await notifications.schedule(requestedAt + BuildTiming.expectedDuration)
            }
            show(BuilderText.localized("Requested a build. You can close the app; it usually takes a few minutes."), isError: false)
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
        do {
            try environment.storage.saveState(state)
            message = nil
        } catch {
            show(error)
        }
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
            upstreamError = error.localizedDescription
        }
    }

    /// 他のボタン操作をブロックせずに、実行中のビルド状態を更新する。
    func refreshBuild() async {
        guard let client = client() else { return }
        await refreshBuild(using: client)
    }

    private func refreshBuild(using client: GitHubBuildClient) async {
        guard let request = state.request, !(request.run?.isFinished ?? false) else { return }
        do {
            let updated = try await client.refresh(request)
            state.request = updated
            try environment.storage.saveState(state)
            if updated.run != nil {
                message = nil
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
            case .inspect:
                show(BuilderText.localized("Requested. GitHub writes the report in about a minute."), isError: false)
            case .migrate:
                show(BuilderText.localized("Requested. GitHub writes the draft and compiles it; this takes about 10 minutes."), isError: false)
            case .connect:
                show(BuilderText.localized("Requested. GitHub compiles with the draft connected and connects it only if that passes; this takes about 10 minutes."), isError: false)
            case .launch:
                show(BuilderText.localized("Requested. GitHub builds the app for the iOS Simulator and opens each mini app; this takes about 15 minutes."), isError: false)
            case .add, .update, .remove:
                show(BuilderText.localized("Requested. GitHub commits the result to the branch in about a minute."), isError: false)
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
        guard let request = state.importRequest, !(request.run?.isFinished ?? false) || request.report == nil else { return }
        do {
            let updated = try await client.refresh(request)
            state.importRequest = updated
            try environment.storage.saveState(state)
            if updated.run?.isFinished == true, request.run?.isFinished != true {
                async let reloadImported: Void = loadImported(using: client)
                async let reloadScreenshots: Void = loadScreenshots(using: client)
                _ = await (reloadImported, reloadScreenshots)
            }
        } catch {
            show(error)
        }
    }

    func loadImported() async {
        guard let client = client() else {
            imported = []
            drafts = []
            return
        }
        await loadImported(using: client)
    }

    private func loadImported(using client: GitHubBuildClient) async {
        do {
            async let fetchedImported = client.importedFeatures()
            async let fetchedDrafts = client.drafts()
            let (importedList, draftList) = try await (fetchedImported, fetchedDrafts)
            imported = importedList
            drafts = draftList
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

    private func show(_ error: Error) {
        show(error.localizedDescription, isError: true)
    }

    private func show(_ text: String, isError: Bool) {
        message = text
        self.isError = isError
    }
}
