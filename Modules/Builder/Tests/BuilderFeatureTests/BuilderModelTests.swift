import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import XCTest
@testable import BuilderFeature

private final class CancellationAwareTransport: BuildHTTPTransport, @unchecked Sendable {
    private let base: StubTransport

    init(_ replies: [(String, StubTransport.Reply)]) {
        self.base = StubTransport(replies)
    }

    func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        if Task.isCancelled {
            throw URLError(.cancelled)
        }
        return try await base.data(for: request, followRedirects: followRedirects)
    }
}

private final class FailingTransport: BuildHTTPTransport, @unchecked Sendable {
    private let error: any Error

    init(_ error: any Error) { self.error = error }

    func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        throw error
    }
}

private final class NotificationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    var scheduledDates: [Date] = []
    var cancelCount = 0

    func recordCancel() { lock.withLock { cancelCount += 1 } }
    func recordSchedule(_ date: Date) { lock.withLock { scheduledDates.append(date) } }
}

final class BuilderModelTests: XCTestCase {
    private let created = ISO8601DateFormatter().date(from: "2026-10-20T07:10:03Z")!
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("builder-model-\(UUID())", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    @MainActor
    private func makeModel(
        state: BuilderState = BuilderState(),
        token: String? = "secret",
        transport: any BuildHTTPTransport = StubTransport([]),
        notifications: BuilderNotifications? = nil,
        installedBuild: InstalledBuild? = nil,
        lastShortcutRun: (@Sendable () -> Date?)? = nil
    ) -> (BuilderModel, MemoryStorage) {
        let storage = MemoryStorage(state: state, token: token)
        let environment = BuilderEnvironment(
            storage: storage,
            transport: transport,
            ipaDirectory: directory,
            notifications: notifications,
            installedBuild: installedBuild,
            lastShortcutRun: lastShortcutRun
        )
        return (BuilderModel(environment: environment), storage)
    }

    private func runJSON(id: Int, status: String, conclusion: String?, branch: String = "main", createdAt: Date? = nil) -> String {
        let conclusion = conclusion.map { "\"\($0)\"" } ?? "null"
        let createdString = createdAt.map { ISO8601DateFormatter().string(from: $0) } ?? "2026-10-20T07:10:03Z"
        return """
        {"id": \(id), "status": "\(status)", "conclusion": \(conclusion), \
        "created_at": "\(createdString)", "head_branch": "\(branch)", \
        "html_url": "https://github.com/owner/host/actions/runs/\(id)"}
        """
    }

    @MainActor
    func testSettingsValidationPersistenceAndTokenLifecycle() throws {
        let (model, storage) = makeModel(token: nil)
        XCTAssertFalse(model.isConfigured)

        // Invalid repository slug leaves stored state unchanged.
        model.slug = "not-a-slug"
        model.saveSettings()
        XCTAssertTrue(model.isError)
        XCTAssertNil(storage.state.repository)

        // Invalid upstream slug leaves stored state unchanged.
        model.slug = "owner/host"
        model.upstreamSlug = "bad/upstream/extra"
        model.saveSettings()
        XCTAssertTrue(model.isError)
        XCTAssertNil(storage.state.repository)

        // Default upstream normalizes to nil and token whitespace is trimmed.
        model.upstreamSlug = BuildRepository.defaultUpstream.slug
        model.branch = "dev"
        model.tokenInput = "  ghp_testtoken  "
        model.upstreamStatus = UpstreamStatus(
            upstream: .defaultUpstream, newCommits: 2, mergedCommit: "abc", latestRelease: "1.2.0")
        model.newerBuild = BuildRun(id: 99, status: "completed", conclusion: "success", created: created)
        model.saveSettings()

        XCTAssertFalse(model.isError)
        XCTAssertTrue(model.hasToken)
        XCTAssertTrue(model.isConfigured)
        XCTAssertEqual(model.tokenInput, "")
        XCTAssertEqual(storage.savedToken, "ghp_testtoken")
        XCTAssertEqual(storage.state.repository, BuildRepository(owner: "owner", name: "host", branch: "dev"))
        XCTAssertNil(storage.state.upstream)
        XCTAssertEqual(model.upstreamSlug, "")
        XCTAssertNil(model.upstreamStatus)
        XCTAssertNil(model.newerBuild)

        model.removeToken()
        XCTAssertFalse(model.isError)
        XCTAssertFalse(model.hasToken)
        XCTAssertFalse(model.isConfigured)
        XCTAssertNil(storage.savedToken)
    }

    @MainActor
    func testStartBuildClearsDownloadedIPAsAndSchedulesNotification() async throws {
        let priorRun = BuildRun(id: 5, status: "completed", conclusion: "success", created: created)
        let priorFile = BuiltIPA.file(for: priorRun, in: directory)
        try FileManager.default.createDirectory(at: priorFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("OLD_IPA".utf8).write(to: priorFile)

        let recorder = NotificationRecorder()
        let notifications = BuilderNotifications(
            consent: { .allowed },
            setConsent: { _ in },
            schedule: { recorder.recordSchedule($0) },
            cancel: { recorder.recordCancel() }
        )
        let state = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            request: BuildRequest(requestedAt: created, run: priorRun)
        )
        let transport = StubTransport([("/quick-ipa.yml/dispatches", .init(status: 204))])
        let (model, storage) = makeModel(state: state, transport: transport, notifications: notifications)
        XCTAssertEqual(model.ipaURL, priorFile)

        await model.startBuild(notify: true)

        XCTAssertFalse(model.isError)
        XCTAssertFalse(model.isWorking)
        XCTAssertNil(model.ipaURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        XCTAssertEqual(recorder.cancelCount, 1)
        XCTAssertEqual(recorder.scheduledDates.count, 1)
        let requestedAt = try XCTUnwrap(storage.state.request?.requestedAt)
        XCTAssertNil(storage.state.request?.run)
        XCTAssertEqual(model.progress, .waiting(since: requestedAt))
        XCTAssertEqual(recorder.scheduledDates[0].timeIntervalSince(requestedAt), BuildTiming.expectedDuration, accuracy: 0.01)
    }

    @MainActor
    func testRefreshPopulatesSectionsInParallelAndUseNewerBuildReplacesRequest() async throws {
        let running = BuildRun(id: 20, status: "in_progress", conclusion: nil, created: created)
        let state = BuilderState(
            repository: .defaultUpstream,
            request: BuildRequest(requestedAt: created, run: running)
        )
        let importsJSON = """
        {"schema": 1, "features": {
          "Notes": {"repository": "https://github.com/someone/notes", "ref": "HEAD", "commit": "1234567890", "path": ""}
        }}
        """
        let releasesJSON = """
        [{"tag_name": "build-25", "prerelease": true, "assets": [{"name": "JibunKit.ipa"}]}]
        """
        let transport = StubTransport([
            ("/actions/runs/20", .init(status: 200, body: runJSON(id: 20, status: "completed", conclusion: "success"))),
            ("/contents/JibunKitImports.json", .init(status: 200, body: importsJSON)),
            ("/contents/Modules?ref=main", .init(status: 200, body: #"[{"name": "DraftApp", "type": "dir"}]"#)),
            ("/contents/Modules/DraftApp/JibunKitFeature.json", .init(status: 200, body: #"{"schema": 1, "id": "draftapp", "draft": true}"#)),
            ("/releases?per_page=30", .init(status: 200, body: releasesJSON)),
            ("/actions/runs/25", .init(status: 200, body: runJSON(id: 25, status: "completed", conclusion: "success"))),
        ])
        let (model, storage) = makeModel(
            state: state,
            transport: transport,
            installedBuild: InstalledBuild(runID: 10, commit: "old")
        )
        XCTAssertFalse(model.comparesWithUpstream)

        await model.refresh()

        XCTAssertFalse(model.isError)
        XCTAssertEqual(model.progress, .finished(BuildRun(
            id: 20, status: "completed", conclusion: "success", createdAt: created,
            htmlURL: URL(string: "https://github.com/owner/host/actions/runs/20")!)))
        XCTAssertEqual(model.imported.map(\.name), ["Notes"])
        XCTAssertEqual(model.drafts, [DraftFeature(name: "DraftApp")])
        XCTAssertEqual(model.newerBuild?.id, 25)
        XCTAssertTrue(model.canUseNewerBuild)

        model.useNewerBuild()
        XCTAssertEqual(storage.state.request?.run?.id, 25)
        XCTAssertFalse(model.canUseNewerBuild)
        XCTAssertNil(model.message)
    }

    @MainActor
    func testImportLifecycleReloadsOnCompletionAndDownloadIPASavesFile() async throws {
        let state = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            request: BuildRequest(
                requestedAt: created,
                run: BuildRun(id: 30, status: "completed", conclusion: "success", created: created)
            )
        )
        let log = [
            "2026-10-20T07:11:00.0000000Z === JibunKit import report ===",
            "2026-10-20T07:11:00.0000001Z All mini apps launched",
            "2026-10-20T07:11:00.0000002Z === end of report ===",
        ].joined(separator: "\n")
        let now = Date()
        let transport = StubTransport([
            ("/smoke-test.yml/dispatches", .init(status: 204)),
            ("/smoke-test.yml/runs?", .init(status: 200, body: """
                {"workflow_runs": [\(runJSON(id: 77, status: "completed", conclusion: "success", createdAt: now))]}
                """)),
            ("/actions/runs/77/jobs", .init(status: 200, body: #"{"jobs": [{"id": 701, "conclusion": "success"}]}"#)),
            ("/actions/jobs/701/logs", .init(status: 200, body: log)),
            ("/contents/JibunKitImports.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 404)),
            ("/releases/tags/launch-77", .init(status: 200, body: """
                {"assets": [{"name": "home.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/9"}]}
                """)),
            ("/releases/assets/9", .init(status: 200, body: "IMG")),
            ("/releases/tags/build-30", .init(status: 200, body: """
                {"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/10"}]}
                """)),
            ("/releases/assets/10", .init(status: 200, body: "NEW_IPA")),
        ])
        let (model, _) = makeModel(state: state, transport: transport)
        model.screenshots = [LaunchScreenshot(name: "stale", data: Data("OLD".utf8))]

        await model.startImport(.launch(draft: ""))
        XCTAssertTrue(model.screenshots.isEmpty)
        XCTAssertEqual(model.importProgress, .waiting(since: model.state.importRequest!.requestedAt))
        XCTAssertTrue(model.isImporting)
        XCTAssertFalse(model.canImport)

        await model.refreshImport()
        XCTAssertFalse(model.isImporting)
        XCTAssertEqual(model.state.importRequest?.run?.id, 77)
        XCTAssertEqual(model.state.importRequest?.report, "All mini apps launched")
        XCTAssertEqual(model.screenshots, [LaunchScreenshot(name: "home", data: Data("IMG".utf8))])

        await model.downloadIPA()
        let file = try XCTUnwrap(model.ipaURL)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "NEW_IPA")
        XCTAssertNil(model.message)
    }

    @MainActor
    func testFeatureSelectionPersistsExclusionsAndDispatchesThemOnBuild() async throws {
        let state = BuilderState(repository: BuildRepository(owner: "owner", name: "host", branch: "main"))
        let transport = StubTransport([
            ("/contents/JibunKitImports.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 200, body: #"[{"name": "Builder", "type": "dir"}, {"name": "Notes", "type": "dir"}]"#)),
            ("/contents/Modules/Builder/JibunKitFeature.json", .init(status: 200, body: #"{"schema": 1, "id": "builder"}"#)),
            ("/contents/Modules/Notes/JibunKitFeature.json", .init(status: 200, body: #"{"schema": 1, "id": "notes"}"#)),
            ("/quick-ipa.yml/dispatches", .init(status: 204)),
        ])
        let (model, storage) = makeModel(state: state, transport: transport)
        await model.loadImported()

        XCTAssertEqual(model.buildableFeatures.map(\.id), ["counter", "reminder", "builder", "notes"])
        XCTAssertEqual(model.includedFeatureCount, 4)

        let builderFeature = try XCTUnwrap(model.buildableFeatures.first { $0.id == "builder" })
        let counterFeature = try XCTUnwrap(model.buildableFeatures.first { $0.id == "counter" })
        let notesFeature = try XCTUnwrap(model.buildableFeatures.first { $0.id == "notes" })

        // Builder cannot be excluded.
        model.setIncluded(false, for: builderFeature)
        XCTAssertTrue(model.isIncluded(builderFeature))

        model.setIncluded(false, for: counterFeature)
        model.setIncluded(false, for: notesFeature)
        XCTAssertEqual(storage.state.excludedFeatureIDs, ["counter", "notes"])
        XCTAssertEqual(model.includedFeatureCount, 2)

        await model.startBuild(notify: false)
        let dispatchRequest = try XCTUnwrap(transport.requests.last?.request)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(dispatchRequest.httpBody)) as? [String: Any])
        XCTAssertEqual(body["inputs"] as? [String: String], [
            "publish": "true",
            "exclude_features": "counter,notes",
        ])
    }

    @MainActor
    func testShortcutInstallSelectsNewerBuildAndShowsSetupOnlyOnFailure() throws {
        final class RunClock: @unchecked Sendable {
            private let lock = NSLock()
            var lastRun: Date?
            func get() -> Date? { lock.withLock { lastRun } }
            func set(_ date: Date?) { lock.withLock { lastRun = date } }
        }
        let clock = RunClock()
        let older = BuildRun(id: 10, status: "completed", conclusion: "success", created: created)
        let newer = BuildRun(id: 20, status: "completed", conclusion: "success", created: created + 60)
        let state = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            request: BuildRequest(requestedAt: created, run: older)
        )
        let (model, storage) = makeModel(state: state, lastShortcutRun: { clock.get() })
        model.newerBuild = newer
        XCTAssertEqual(model.installableRun?.id, 20)

        // Starting the shortcut promotes newerBuild automatically and uses
        // `shortcuts://run-shortcut?name=...` without `x-error` so native
        // Shortcuts/SideStore error dialogs remain visible.
        let t0 = created + 120
        let url = model.beginShortcutInstall(now: t0)
        XCTAssertEqual(storage.state.request?.run?.id, 20)
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "shortcuts")
        XCTAssertEqual(components.host, "run-shortcut")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "name", value: BuiltIPA.shortcutName)])
        XCTAssertFalse(components.queryItems?.contains(where: { $0.name == "x-error" }) ?? false)

        // Callback error still opens setup sheet with the error message when invoked directly.
        let callback = try XCTUnwrap(URL(string: "jibunkit://mini-app/builder?destination=shortcut-setup&errorMessage=Not%20Found"))
        model.handleIncomingURL(callback)
        XCTAssertTrue(model.showingShortcutSetup)
        XCTAssertEqual(model.shortcutSetupError, "Not Found")

        // Returning without intent execution triggers fallback setup sheet.
        model.showingShortcutSetup = false
        _ = model.beginShortcutInstall(now: t0 + 10)
        model.handleScenePhaseChange(isActive: false)
        model.handleScenePhaseChange(isActive: true)
        XCTAssertTrue(model.showingShortcutSetup)

        // Returning after the intent ran does NOT show setup sheet.
        model.showingShortcutSetup = false
        _ = model.beginShortcutInstall(now: t0 + 20)
        model.handleScenePhaseChange(isActive: false)
        clock.set(t0 + 21)
        model.handleScenePhaseChange(isActive: true)
        XCTAssertFalse(model.showingShortcutSetup)

        // Failed openURL immediately shows setup sheet.
        _ = model.beginShortcutInstall(now: t0 + 30)
        model.handleShortcutOpenResult(accepted: false)
        XCTAssertTrue(model.showingShortcutSetup)
    }

    @MainActor
    func testPrepareAndBeginShortcutInstallDownloadsWhenMissingCachesAndAbortsOnFailure() async throws {
        let older = BuildRun(id: 10, status: "completed", conclusion: "success", created: created)
        let newer = BuildRun(id: 25, status: "completed", conclusion: "success", created: created + 60)
        let releaseJSON = """
        {"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/25"}]}
        """

        // 1. Missing IPA downloads in foreground (promoting newerBuild first) and returns shortcuts://run-shortcut.
        let downloadTransport = StubTransport([
            ("/releases/tags/build-25", .init(status: 200, body: releaseJSON)),
            ("/releases/assets/25", .init(status: 302, headers: ["Location": "https://objects.example/25.ipa"])),
            ("objects.example/25.ipa", .init(status: 200, body: "FRESH_IPA")),
        ])
        let (model, storage) = makeModel(
            state: BuilderState(
                repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
                request: BuildRequest(requestedAt: created, run: older)
            ),
            transport: downloadTransport
        )
        model.newerBuild = newer

        let firstURL = await model.prepareAndBeginShortcutInstall(now: created + 120)
        let unwrappedURL = try XCTUnwrap(firstURL)
        let components = try XCTUnwrap(URLComponents(url: unwrappedURL, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.scheme, "shortcuts")
        XCTAssertEqual(components.host, "run-shortcut")
        XCTAssertEqual(components.queryItems, [URLQueryItem(name: "name", value: BuiltIPA.shortcutName)])
        XCTAssertEqual(storage.state.request?.run?.id, 25)
        let cachedFile = try XCTUnwrap(model.ipaURL)
        XCTAssertEqual(try String(contentsOf: cachedFile, encoding: .utf8), "FRESH_IPA")
        XCTAssertFalse(model.isWorking)
        XCTAssertFalse(model.isError)
        XCTAssertEqual(downloadTransport.requests.count, 3)

        // 2. When IPA is already on disk, prepareAndBeginShortcutInstall skips re-downloading.
        let idleTransport = StubTransport([])
        let (cachedModel, _) = makeModel(
            state: storage.state,
            transport: idleTransport
        )
        // Even if ipaURL starts nil, existing file on disk is detected without network I/O.
        cachedModel.ipaURL = nil
        let secondURL = await cachedModel.prepareAndBeginShortcutInstall(now: created + 180)
        XCTAssertEqual(secondURL, unwrappedURL)
        XCTAssertEqual(cachedModel.ipaURL, cachedFile)
        XCTAssertTrue(idleTransport.requests.isEmpty)

        // 3. Download failure aborts shortcut launch and leaves red error visible in Builder.
        let failingRun = BuildRun(id: 99, status: "completed", conclusion: "success", created: created + 200)
        let failingTransport = StubTransport([
            ("/releases/tags/build-99", .init(status: 404)),
        ])
        let (failingModel, _) = makeModel(
            state: BuilderState(
                repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
                request: BuildRequest(requestedAt: created + 200, run: failingRun)
            ),
            transport: failingTransport,
            lastShortcutRun: { nil }
        )
        let abortedURL = await failingModel.prepareAndBeginShortcutInstall(now: created + 210)
        XCTAssertNil(abortedURL)
        XCTAssertTrue(failingModel.isError)
        XCTAssertNotNil(failingModel.message)
        XCTAssertNil(failingModel.ipaURL)
        XCTAssertFalse(failingModel.isWorking)
        // Scene phase bounce after an aborted attempt must not show shortcut setup.
        failingModel.handleScenePhaseChange(isActive: false)
        failingModel.handleScenePhaseChange(isActive: true)
        XCTAssertFalse(failingModel.showingShortcutSetup)

        // 4. Non-succeeded build returns nil without requesting network.
        let (noBuildModel, _) = makeModel(
            state: BuilderState(repository: BuildRepository(owner: "owner", name: "host", branch: "main")),
            transport: StubTransport([])
        )
        let noneURL = await noBuildModel.prepareAndBeginShortcutInstall()
        XCTAssertNil(noneURL)
    }

    @MainActor
    func testStartUpstreamSyncDispatchesConfiguredUpstreamAndRefreshesStatusOnCompletion() async throws {
        let customUpstream = BuildRepository(owner: "custom", name: "JibunKit", branch: "main")
        let state = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            upstream: customUpstream
        )
        let log = [
            "2026-10-20T07:12:00.0000000Z === JibunKit import report ===",
            "2026-10-20T07:12:00.0000001Z Merged 3 upstream commit(s) into main; build the IPA to install the update.",
            "2026-10-20T07:12:00.0000002Z === end of report ===",
        ].joined(separator: "\n")
        let now = Date()
        let transport = StubTransport([
            ("/sync-upstream.yml/dispatches", .init(status: 204)),
            ("/sync-upstream.yml/runs?", .init(status: 200, body: """
                {"workflow_runs": [\(runJSON(id: 88, status: "completed", conclusion: "success", createdAt: now))]}
                """)),
            ("/actions/runs/88/jobs", .init(status: 200, body: #"{"jobs": [{"id": 801, "conclusion": "success"}]}"#)),
            ("/actions/jobs/801/logs", .init(status: 200, body: log)),
            ("/contents/JibunKitImports.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 404)),
            ("/repos/custom/JibunKit/commits?", .init(status: 200, body: #"[{"sha": "newest123"}]"#)),
            ("/repos/custom/JibunKit/releases/latest", .init(status: 200, body: #"{"tag_name": "v1.4.0"}"#)),
            ("/repos/owner/host/commits/newest123", .init(status: 200, body: "newest123")),
        ])
        let (model, _) = makeModel(state: state, transport: transport)
        model.upstreamStatus = UpstreamStatus(
            upstream: customUpstream, newCommits: 3, mergedCommit: "older123", latestRelease: "v1.4.0"
        )

        await model.startUpstreamSync()
        XCTAssertTrue(model.isImporting)
        XCTAssertFalse(model.canImport)
        XCTAssertEqual(
            model.state.importRequest?.operation,
            .syncUpstream(upstream: "custom/JibunKit", ref: "main", verifyMode: "launch")
        )
        let dispatchRequest = try XCTUnwrap(transport.requests.first?.request)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(dispatchRequest.httpBody)) as? [String: Any])
        XCTAssertEqual(body["inputs"] as? [String: String], [
            "upstream": "custom/JibunKit",
            "upstream_ref": "main",
            "verify_mode": "launch",
        ])

        await model.refreshImport()
        XCTAssertFalse(model.isImporting)
        XCTAssertEqual(model.state.importRequest?.run?.id, 88)
        XCTAssertEqual(
            model.state.importRequest?.report,
            "Merged 3 upstream commit(s) into main; build the IPA to install the update."
        )
        XCTAssertEqual(model.upstreamStatus?.newCommits, 0)
        XCTAssertEqual(model.upstreamStatus?.hasUnmergedChanges, false)

        // Upstream repository itself never dispatches sync-upstream.
        let sameRepoTransport = StubTransport([])
        let (sameModel, _) = makeModel(
            state: BuilderState(repository: .defaultUpstream),
            transport: sameRepoTransport
        )
        await sameModel.startUpstreamSync()
        XCTAssertTrue(sameRepoTransport.requests.isEmpty)
        XCTAssertNil(sameModel.state.importRequest)
    }

    @MainActor
    func testRefreshImportCompletesReloadWhenPollingTaskCancelsOnFinish() async throws {
        let now = Date()
        let log = [
            "2026-10-20T07:12:00.0000000Z === JibunKit import report ===",
            "2026-10-20T07:12:00.0000001Z Merged 1 upstream commit(s) into main.",
            "2026-10-20T07:12:00.0000002Z === end of report ===",
        ].joined(separator: "\n")

        // 1. Upstream sync completion: flipping `isImporting` to false cancels the
        //    enclosing polling Task, mimicking SwiftUI's `.task(id: model.isImporting)`.
        let upstream = BuildRepository(owner: "custom", name: "JibunKit", branch: "main")
        let syncState = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            importRequest: ImportRequest(
                operation: .syncUpstream(upstream: "custom/JibunKit", ref: "main", verifyMode: "launch"),
                requestedAt: now,
                run: BuildRun(id: 91, status: "in_progress", conclusion: nil, created: now)
            ),
            upstream: upstream
        )
        let syncTransport = CancellationAwareTransport([
            ("/actions/runs/91", .init(status: 200, body: runJSON(id: 91, status: "completed", conclusion: "success", createdAt: now))),
            ("/actions/runs/91/jobs", .init(status: 200, body: #"{"jobs": [{"id": 911, "conclusion": "success"}]}"#)),
            ("/actions/jobs/911/logs", .init(status: 200, body: log)),
            ("/contents/JibunKitImports.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 404)),
            ("/repos/custom/JibunKit/commits?", .init(status: 200, body: #"[{"sha": "synced123"}]"#)),
            ("/repos/custom/JibunKit/releases/latest", .init(status: 200, body: #"{"tag_name": "1.4.0"}"#)),
            ("/repos/owner/host/commits/synced123", .init(status: 200, body: "synced123")),
        ])
        let (syncModel, _) = makeModel(state: syncState, transport: syncTransport)
        syncModel.upstreamStatus = UpstreamStatus(
            upstream: upstream, newCommits: 1, mergedCommit: "older123", latestRelease: "1.4.0"
        )
        XCTAssertTrue(syncModel.isImporting)

        final class TaskBox: @unchecked Sendable {
            private let lock = NSLock()
            var task: Task<Void, Never>?
            func cancel() { lock.withLock { task }?.cancel() }
            func set(_ task: Task<Void, Never>) { lock.withLock { self.task = task } }
        }
        let syncBox = TaskBox()
        withObservationTracking {
            _ = syncModel.isImporting
        } onChange: {
            syncBox.cancel()
        }
        let syncPollTask = Task { @MainActor in
            await syncModel.refreshImport()
        }
        syncBox.set(syncPollTask)
        await syncPollTask.value

        XCTAssertTrue(syncPollTask.isCancelled)
        XCTAssertFalse(syncModel.isImporting)
        XCTAssertNil(syncModel.message)
        XCTAssertFalse(syncModel.isError)
        XCTAssertNil(syncModel.upstreamError)
        XCTAssertEqual(syncModel.upstreamStatus?.newCommits, 0)
        XCTAssertEqual(syncModel.upstreamStatus?.hasUnmergedChanges, false)

        // 2. Launch check completion under the same `.task(id: model.isImporting)` cancellation
        //    still finishes downloading screenshots with no bogus cancellation error.
        let launchState = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            importRequest: ImportRequest(
                operation: .launch(draft: ""),
                requestedAt: now,
                run: BuildRun(id: 92, status: "in_progress", conclusion: nil, created: now)
            )
        )
        let launchTransport = CancellationAwareTransport([
            ("/actions/runs/92", .init(status: 200, body: runJSON(id: 92, status: "completed", conclusion: "success", createdAt: now))),
            ("/actions/runs/92/jobs", .init(status: 200, body: #"{"jobs": [{"id": 921, "conclusion": "success"}]}"#)),
            ("/actions/jobs/921/logs", .init(status: 200, body: log)),
            ("/contents/JibunKitImports.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 404)),
            ("/releases/tags/launch-92", .init(status: 200, body: """
                {"assets": [{"name": "home.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/92"}]}
                """)),
            ("/releases/assets/92", .init(status: 200, body: "SHOT")),
        ])
        let (launchModel, _) = makeModel(state: launchState, transport: launchTransport)
        let launchBox = TaskBox()
        withObservationTracking {
            _ = launchModel.isImporting
        } onChange: {
            launchBox.cancel()
        }
        let launchPollTask = Task { @MainActor in
            await launchModel.refreshImport()
        }
        launchBox.set(launchPollTask)
        await launchPollTask.value

        XCTAssertTrue(launchPollTask.isCancelled)
        XCTAssertFalse(launchModel.isImporting)
        XCTAssertNil(launchModel.message)
        XCTAssertFalse(launchModel.isError)
        XCTAssertEqual(launchModel.screenshots, [LaunchScreenshot(name: "home", data: Data("SHOT".utf8))])
    }

    @MainActor
    func testCancellationErrorsAreIgnoredInMessageAndUpstreamError() async {
        XCTAssertTrue(BuilderModel.isCancellation(CancellationError()))
        XCTAssertTrue(BuilderModel.isCancellation(URLError(.cancelled)))
        XCTAssertTrue(BuilderModel.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        XCTAssertFalse(BuilderModel.isCancellation(URLError(.timedOut)))

        let state = BuilderState(
            repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
            request: BuildRequest(requestedAt: created, run: BuildRun(id: 50, status: "in_progress", conclusion: nil, created: created))
        )
        for error in [CancellationError() as any Error, URLError(.cancelled), NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)] {
            let (model, _) = makeModel(state: state, transport: FailingTransport(error))
            await model.refreshBuild()
            await model.loadImported()
            await model.loadUpstream()
            XCTAssertNil(model.message)
            XCTAssertFalse(model.isError)
            XCTAssertNil(model.upstreamError)
        }
    }

    @MainActor
    func testBariStoreInstallerPersistsAndBuildsLinkWithoutDownloadingIPA() async throws {
        // Older persisted state without installer fields defaults to SideStore / auto.
        let legacyData = Data(#"{"repository":{"owner":"owner","name":"host","branch":"main"}}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(BuilderState.self, from: legacyData)
        XCTAssertEqual(decodedLegacy.installer, .sideStore)
        XCTAssertEqual(decodedLegacy.bariStoreScheme, .auto)

        let older = BuildRun(id: 10, status: "completed", conclusion: "success", created: created)
        let newer = BuildRun(id: 25, status: "completed", conclusion: "success", created: created + 60)
        let releaseJSON = """
        {"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/25"}]}
        """
        let transport = StubTransport([
            ("/releases/tags/build-25", .init(status: 200, body: releaseJSON)),
            ("/releases/assets/25", .init(status: 302, headers: ["Location": "https://release-assets.githubusercontent.com/25.ipa?sig=abc"])),
        ])
        let (model, storage) = makeModel(
            state: BuilderState(
                repository: BuildRepository(owner: "owner", name: "host", branch: "main"),
                request: BuildRequest(requestedAt: created, run: older)
            ),
            transport: transport
        )
        model.newerBuild = newer
        model.setInstaller(.bariStore)
        model.setBariStoreScheme(.aShell)
        XCTAssertEqual(storage.state.installer, .bariStore)
        XCTAssertEqual(storage.state.bariStoreScheme, .aShell)

        let preparedLink = await model.prepareBariStoreInstall()
        let link = try XCTUnwrap(preparedLink)
        XCTAssertTrue(link.absoluteString.hasPrefix("ashellplus://baristore%20open%20ipa."))
        XCTAssertEqual(storage.state.request?.run?.id, 25)
        XCTAssertFalse(model.isWorking)
        XCTAssertFalse(model.isError)
        XCTAssertNil(model.message)
        // Does not download the IPA binary locally; stops at the 302 redirect.
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertFalse(transport.requests[1].followRedirects)

        // Failed openURL presents BariStore setup sheet.
        model.handleBariStoreOpenResult(accepted: true)
        XCTAssertFalse(model.showingBariStoreSetup)
        model.handleBariStoreOpenResult(accepted: false)
        XCTAssertTrue(model.showingBariStoreSetup)

        // Missing IPA surfaces an error and returns nil.
        let failingTransport = StubTransport([("/releases/tags/build-25", .init(status: 404))])
        let (failingModel, _) = makeModel(state: storage.state, transport: failingTransport)
        let failedLink = await failingModel.prepareBariStoreInstall()
        XCTAssertNil(failedLink)
        XCTAssertTrue(failingModel.isError)
        XCTAssertNotNil(failingModel.message)
        XCTAssertFalse(failingModel.isWorking)
    }
}
