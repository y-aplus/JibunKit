import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import BuilderFeature

/// Answers requests from a table and records what was sent.
final class StubTransport: BuildHTTPTransport, @unchecked Sendable {
    struct Reply { var status: Int; var body: String = ""; var headers: [String: String] = [:] }
    private let lock = NSLock()
    private var replies: [(match: String, reply: Reply)]
    private(set) var requests: [(request: URLRequest, followRedirects: Bool)] = []

    init(_ replies: [(String, Reply)]) { self.replies = replies.map { (match: $0.0, reply: $0.1) } }

    func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        try lock.withLock {
            requests.append((request, followRedirects))
            let url = request.url!.absoluteString
            guard let index = replies.firstIndex(where: { url.contains($0.match) }) else {
                XCTFail("Unexpected request \(url)")
                throw URLError(.badURL)
            }
            let reply = replies.remove(at: index).reply
            let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil,
                                           headerFields: reply.headers)!
            return (Data(reply.body.utf8), response)
        }
    }
}

final class GitHubBuildClientTests: XCTestCase {
    let repository = BuildRepository(owner: "owner", name: "host", branch: "main")

    func client(_ transport: any BuildHTTPTransport) -> GitHubBuildClient {
        GitHubBuildClient(repository: repository, token: "secret", transport: transport)
    }

    func runJSON(id: Int, status: String, conclusion: String?, created: String) -> String {
        let conclusion = conclusion.map { "\"\($0)\"" } ?? "null"
        return """
        {"id": \(id), "status": "\(status)", "conclusion": \(conclusion), "created_at": "\(created)",
         "html_url": "https://github.com/owner/host/actions/runs/\(id)"}
        """
    }

    func testRepositoryParsing() {
        XCTAssertEqual(BuildRepository(slug: "owner/host", branch: ""), BuildRepository(owner: "owner", name: "host", branch: "main"))
        XCTAssertEqual(BuildRepository(slug: " https://github.com/owner/host.git ", branch: "dev")?.slug, "owner/host")
        XCTAssertNil(BuildRepository(slug: "owner", branch: "main"))
        XCTAssertNil(BuildRepository(slug: "owner/host/extra", branch: "main"))
        XCTAssertNil(BuildRepository(slug: "own er/host", branch: "main"))
        XCTAssertNil(BuildRepository(slug: "owner/host", branch: "a..b"))
    }

    func testTokenCreationURLNamesTheRepositoryOwnerAndPermissions() throws {
        let url = BuildRepository(owner: "someone", name: "my-host", branch: "main").tokenCreationURL
        let components = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "github.com")
        XCTAssertEqual(components.path, "/settings/personal-access-tokens/new")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items["target_name"], "someone")
        XCTAssertEqual(items["actions"], "write")
        XCTAssertEqual(items["contents"], "read")
        XCTAssertTrue(items["description"]?.contains("someone/my-host") ?? false)
    }

    func testRequestBuildDispatchesThePublishingWorkflow() async throws {
        let transport = StubTransport([("/dispatches", .init(status: 204))])
        try await client(transport).requestBuild()
        let request = try XCTUnwrap(transport.requests.first?.request)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/repos/owner/host/actions/workflows/quick-ipa.yml/dispatches")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["ref"] as? String, "main")
        XCTAssertEqual(body["inputs"] as? [String: String], ["publish": "true"])

        let filtered = StubTransport([("/dispatches", .init(status: 204))])
        try await client(filtered).requestBuild(excluding: ["reminder", "builder", "counter", "counter"])
        let filteredBody = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(filtered.requests.first?.request.httpBody)) as? [String: Any])
        XCTAssertEqual(filteredBody["inputs"] as? [String: String], [
            "publish": "true",
            "exclude_features": "counter,reminder",
        ])
    }

    func testHTTPErrorsAreNamed() async {
        let cases: [(Int, BuildClientError)] = [
            (401, .invalidToken), (403, .forbidden("Resource not accessible")), (404, .notFound),
            (422, .rejected("Resource not accessible")), (500, .server(500)),
        ]
        for (status, expected) in cases {
            let transport = StubTransport([("/dispatches", .init(status: status, body: #"{"message": "Resource not accessible"}"#))])
            do {
                try await client(transport).requestBuild()
                XCTFail("HTTP \(status) succeeded")
            } catch {
                XCTAssertEqual(error as? BuildClientError, expected)
            }
        }
    }

    func testRefreshFindsTheRunRequestedFromThisDevice() async throws {
        let requestedAt = ISO8601DateFormatter().date(from: "2026-10-11T07:10:00Z")!
        let list = """
        {"workflow_runs": [\(runJSON(id: 1, status: "completed", conclusion: "success", created: "2026-10-11T06:00:00Z")),
                           \(runJSON(id: 2, status: "in_progress", conclusion: nil, created: "2026-10-11T07:10:03Z"))]}
        """
        let transport = StubTransport([("/runs?", .init(status: 200, body: list))])
        let request = try await client(transport).refresh(BuildRequest(requestedAt: requestedAt), now: requestedAt + 10)
        XCTAssertEqual(request.run?.id, 2)
        XCTAssertEqual(BuildProgress(request), .running(request.run!))
        let query = transport.requests[0].request.url!.query!
        XCTAssertTrue(query.contains("branch=main") && query.contains("event=workflow_dispatch"), query)
    }

    func testRefreshFollowsAKnownRunUntilItFinishes() async throws {
        let created = ISO8601DateFormatter().date(from: "2026-10-11T07:10:03Z")!
        let running = BuildRun(id: 2, status: "in_progress", conclusion: nil, created: created)
        let transport = StubTransport([("/actions/runs/2", .init(status: 200, body: runJSON(
            id: 2, status: "completed", conclusion: "success", created: "2026-10-11T07:10:03Z")))])
        let request = try await client(transport).refresh(BuildRequest(requestedAt: created, run: running))
        XCTAssertEqual(request.run?.succeeded, true)

        // A finished run is not asked for again.
        let idle = StubTransport([])
        _ = try await client(idle).refresh(request)
        XCTAssertTrue(idle.requests.isEmpty)
    }

    func testARequestGitHubNeverListsIsReportedAfterTheTimeout() async throws {
        let requestedAt = Date(timeIntervalSince1970: 1_000_000)
        let empty = #"{"workflow_runs": []}"#
        let waiting = try await client(StubTransport([("/runs?", .init(status: 200, body: empty))]))
            .refresh(BuildRequest(requestedAt: requestedAt), now: requestedAt + 60)
        XCTAssertEqual(BuildProgress(waiting), .waiting(since: requestedAt))
        do {
            _ = try await client(StubTransport([("/runs?", .init(status: 200, body: empty))]))
                .refresh(BuildRequest(requestedAt: requestedAt), now: requestedAt + BuildTiming.startTimeout + 1)
            XCTFail("A lost request was not reported")
        } catch {
            XCTAssertEqual(error as? BuildTrackingError, .didNotStart)
        }
    }

    func testDownloadDoesNotSendTheTokenToTheRedirectTarget() async throws {
        let release = #"{"assets": [{"name": "other.txt", "url": "https://api.github.com/repos/owner/host/releases/assets/1"},"#
            + #" {"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/2"}]}"#
        let transport = StubTransport([
            ("/releases/tags/build-42", .init(status: 200, body: release)),
            ("/releases/assets/2", .init(status: 302, headers: ["Location": "https://objects.example/ipa?signature=x"])),
            ("objects.example", .init(status: 200, body: "IPA")),
        ])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("builder-test-\(UUID()).ipa")
        defer { try? FileManager.default.removeItem(at: file) }
        try await client(transport).downloadIPA(runID: 42, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "IPA")

        let asset = transport.requests[1]
        XCTAssertFalse(asset.followRedirects)
        XCTAssertEqual(asset.request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")
        let storage = transport.requests[2].request
        XCTAssertNil(storage.value(forHTTPHeaderField: "Authorization"))
    }

    func testDownloadIPAUsesStreamingTransportAndRejectsEmptyResponse() async throws {
        final class StreamingStubTransport: BuildHTTPTransport, @unchecked Sendable {
            private let lock = NSLock()
            private let base: StubTransport
            private let payload: Data
            private(set) var downloadRequests: [(request: URLRequest, followRedirects: Bool)] = []

            init(replies: [(String, StubTransport.Reply)], payload: Data) {
                base = StubTransport(replies)
                self.payload = payload
            }

            func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
                try await base.data(for: request, followRedirects: followRedirects)
            }

            func download(for request: URLRequest, followRedirects: Bool, to destination: URL) async throws -> HTTPURLResponse {
                try lock.withLock {
                    downloadRequests.append((request, followRedirects))
                    if !payload.isEmpty {
                        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try payload.write(to: destination, options: .atomic)
                    }
                    return HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                }
            }
        }

        let release = #"{"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/2"}]}"#
        let streaming = StreamingStubTransport(replies: [
            ("/releases/tags/build-42", .init(status: 200, body: release)),
            ("/releases/assets/2", .init(status: 302, headers: ["Location": "https://objects.example/ipa?signature=x"])),
        ], payload: Data("STREAMED-IPA".utf8))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("builder-stream-\(UUID()).ipa")
        defer { try? FileManager.default.removeItem(at: file) }
        try await client(streaming).downloadIPA(runID: 42, to: file)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "STREAMED-IPA")
        XCTAssertEqual(streaming.downloadRequests.count, 1)
        XCTAssertTrue(streaming.downloadRequests[0].followRedirects)
        XCTAssertNil(streaming.downloadRequests[0].request.value(forHTTPHeaderField: "Authorization"))

        // 空のレスポンスが返された場合は既存ファイルを残さず missingIPA とする。
        let empty = StreamingStubTransport(replies: [
            ("/releases/tags/build-42", .init(status: 200, body: release)),
            ("/releases/assets/2", .init(status: 302, headers: ["Location": "https://objects.example/empty"])),
        ], payload: Data())
        do {
            try await client(empty).downloadIPA(runID: 42, to: file)
            XCTFail("Empty streamed IPA succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingIPA)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        }
    }

    func testPollIntervalAdaptsToProgressAndOperationSpeed() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let running = BuildRun(id: 1, status: "in_progress", conclusion: nil, created: now)
        XCTAssertEqual(BuildTiming.pollInterval(for: .waiting(since: now)), 5)
        XCTAssertEqual(BuildTiming.pollInterval(for: .running(running)), 15)
        XCTAssertEqual(BuildTiming.pollInterval(for: .running(running), isQuickOperation: true), 5)
        XCTAssertTrue(FeatureImportOperation.add(repository: "r", ref: "", path: "", name: "").isQuickOperation)
        XCTAssertTrue(FeatureImportOperation.inspect(repository: "r", ref: "", path: "").isQuickOperation)
        XCTAssertFalse(FeatureImportOperation.migrate(repository: "r", ref: "", path: "", name: "Notes").isQuickOperation)
        XCTAssertFalse(FeatureImportOperation.connect(name: "Notes").isQuickOperation)
        XCTAssertFalse(FeatureImportOperation.launch(draft: "").isQuickOperation)
    }

    func testAMissingReleaseIsAMissingIPA() async {
        let transport = StubTransport([("/releases/tags/build-42", .init(status: 404))])
        do {
            try await client(transport).downloadIPA(runID: 42, to: FileManager.default.temporaryDirectory.appendingPathComponent("unused.ipa"))
            XCTFail("A missing release succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingIPA)
        }
    }

    func testRequestImportDispatchesTheImportWorkflow() async throws {
        let transport = StubTransport([("/import-feature.yml/dispatches", .init(status: 204))])
        try await client(transport).requestImport(.add(repository: "https://github.com/someone/notes", ref: "",
                                                       path: "Modules/Notes", name: ""))
        let request = try XCTUnwrap(transport.requests.first?.request)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["ref"] as? String, "main")
        XCTAssertEqual(body["inputs"] as? [String: String], [
            "operation": "add", "repository": "https://github.com/someone/notes", "ref": "", "path": "Modules/Notes", "name": "",
        ])
        XCTAssertEqual(FeatureImportOperation.update(name: "Notes", ref: "").inputs, ["operation": "update", "name": "Notes", "ref": ""])
        XCTAssertEqual(FeatureImportOperation.remove(name: "Notes").inputs, ["operation": "remove", "name": "Notes"])

        // A host made before the workflow existed.
        let missing = StubTransport([("/import-feature.yml/dispatches", .init(status: 404))])
        do {
            try await client(missing).requestImport(.remove(name: "Notes"))
            XCTFail("A missing workflow succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingWorkflow("Import Feature"))
        }
    }

    func testACompatibilityCheckDispatchesItsOwnWorkflowAndFollowsIt() async throws {
        let operation = FeatureImportOperation.inspect(repository: "https://github.com/someone/app", ref: "v2", path: "")
        let transport = StubTransport([("/check-compatibility.yml/dispatches", .init(status: 204))])
        try await client(transport).requestImport(operation)
        let request = try XCTUnwrap(transport.requests.first?.request)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["inputs"] as? [String: String], ["repository": "https://github.com/someone/app", "ref": "v2", "path": ""])

        let requestedAt = ISO8601DateFormatter().date(from: "2026-10-12T07:00:00Z")!
        let list = #"{"workflow_runs": [\#(runJSON(id: 8, status: "queued", conclusion: nil, created: "2026-10-12T07:00:02Z"))]}"#
        let started = try await client(StubTransport([("/check-compatibility.yml/runs?", .init(status: 200, body: list))]))
            .refresh(ImportRequest(operation: operation, requestedAt: requestedAt), now: requestedAt + 5)
        XCTAssertEqual(started.run?.id, 8)

        let missing = StubTransport([("/check-compatibility.yml/dispatches", .init(status: 404))])
        do {
            try await client(missing).requestImport(operation)
            XCTFail("A missing workflow succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingWorkflow("Check Compatibility"))
        }
    }

    func testMigrationAndConnectionUseTheirOwnWorkflows() async throws {
        let migrate = FeatureImportOperation.migrate(repository: "https://github.com/someone/app", ref: "", path: "App",
                                                     name: "Notes")
        XCTAssertEqual(migrate.workflow, "migrate-app.yml")
        XCTAssertEqual(migrate.inputs, ["repository": "https://github.com/someone/app", "ref": "", "path": "App", "name": "Notes"])
        XCTAssertEqual(FeatureImportOperation.connect(name: "Notes").workflow, "connect-draft.yml")
        XCTAssertEqual(FeatureImportOperation.connect(name: "Notes").inputs, ["name": "Notes"])
        let missing = StubTransport([("/migrate-app.yml/dispatches", .init(status: 404))])
        do {
            try await client(missing).requestImport(migrate)
            XCTFail("A missing workflow succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingWorkflow("Migrate App"))
        }
    }

    func testTheSimulatorCheckUsesTheLaunchWorkflowAndOpensADraftDespiteFindings() {
        XCTAssertEqual(FeatureImportOperation.launch(draft: "").workflow, "smoke-test.yml")
        XCTAssertEqual(FeatureImportOperation.launch(draft: "").inputs, [:])
        XCTAssertEqual(FeatureImportOperation.launch(draft: "Notes").inputs, ["draft": "Notes", "ignore_check": "true"])
        XCTAssertEqual(
            FeatureImportOperation.launch(draft: "", excludedFeatures: ["reminder", "builder", "counter", "counter"], changedOnly: true).inputs,
            ["changed_only": "true", "exclude_features": "counter,reminder"]
        )
        XCTAssertEqual(
            FeatureImportOperation.launch(draft: "", excludedFeatures: ["counter"], changedOnly: false).inputs,
            ["exclude_features": "counter"]
        )
        XCTAssertEqual(
            FeatureImportOperation.launch(draft: "Notes", excludedFeatures: ["counter"], changedOnly: true).inputs,
            ["draft": "Notes", "ignore_check": "true", "exclude_features": "counter"]
        )
        XCTAssertTrue(FeatureImportOperation.launch(draft: "").takesScreenshots)
        XCTAssertTrue(FeatureImportOperation.migrate(repository: "r", ref: "", path: "", name: "Notes").takesScreenshots)
        XCTAssertFalse(FeatureImportOperation.connect(name: "Notes").takesScreenshots)
    }

    func testLegacyLaunchOperationJSONStillDecodesAndNewFieldsRoundTrip() throws {
        // Legacy BuilderState JSON saved before `excludedFeatures` and `changedOnly` were added.
        let legacyEmptyLaunch = Data(#"{"launch": {"draft": ""}}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(FeatureImportOperation.self, from: legacyEmptyLaunch),
            .launch(draft: "", excludedFeatures: [], changedOnly: false)
        )

        let legacyDraftLaunch = Data(#"{"launch": {"draft": "Notes"}}"#.utf8)
        XCTAssertEqual(
            try JSONDecoder().decode(FeatureImportOperation.self, from: legacyDraftLaunch),
            .launch(draft: "Notes", excludedFeatures: [], changedOnly: false)
        )

        let legacyStateJSON = #"""
        {
          "repository": {"owner": "owner", "name": "host", "branch": "main"},
          "importRequest": {
            "operation": {"launch": {"draft": ""}},
            "requestedAt": 1000000
          }
        }
        """#
        let decodedState = try JSONDecoder().decode(BuilderState.self, from: Data(legacyStateJSON.utf8))
        XCTAssertEqual(
            decodedState.importRequest?.operation,
            .launch(draft: "", excludedFeatures: [], changedOnly: false)
        )

        let allCases: [FeatureImportOperation] = [
            .add(repository: "r", ref: "main", path: "p", name: "n"),
            .update(name: "n", ref: "v2"),
            .remove(name: "n"),
            .inspect(repository: "r", ref: "", path: ""),
            .migrate(repository: "r", ref: "", path: "App", name: "Notes"),
            .connect(name: "Notes"),
            .launch(draft: "", excludedFeatures: ["counter", "reminder"], changedOnly: true),
            .launch(draft: "Notes", excludedFeatures: ["counter"], changedOnly: false),
            .syncUpstream(upstream: "y-aplus/JibunKit", ref: "main", verifyMode: "launch"),
        ]
        for operation in allCases {
            let data = try JSONEncoder().encode(operation)
            XCTAssertEqual(try JSONDecoder().decode(FeatureImportOperation.self, from: data), operation)
        }
    }

    func testSyncUpstreamDispatchesItsWorkflowWithInputsAndReportsMissingWorkflow() async throws {
        let operation = FeatureImportOperation.syncUpstream(
            upstream: "y-aplus/JibunKit", ref: "main", verifyMode: "launch"
        )
        XCTAssertEqual(operation.workflow, "sync-upstream.yml")
        XCTAssertTrue(operation.isUpstreamSync)
        XCTAssertFalse(operation.takesScreenshots)
        XCTAssertFalse(operation.isQuickOperation)
        XCTAssertTrue(FeatureImportOperation.syncUpstream(
            upstream: "y-aplus/JibunKit", ref: "main", verifyMode: "fast"
        ).isQuickOperation)

        let transport = StubTransport([("/sync-upstream.yml/dispatches", .init(status: 204))])
        try await client(transport).requestImport(operation)
        let request = try XCTUnwrap(transport.requests.first?.request)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/repos/owner/host/actions/workflows/sync-upstream.yml/dispatches")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["ref"] as? String, "main")
        XCTAssertEqual(body["inputs"] as? [String: String], [
            "upstream": "y-aplus/JibunKit",
            "upstream_ref": "main",
            "verify_mode": "launch",
        ])

        let state = BuilderState(repository: repository, importRequest: ImportRequest(
            operation: operation, requestedAt: Date(timeIntervalSince1970: 1_000_000), report: "Merged 2 upstream commit(s)"
        ))
        XCTAssertEqual(try JSONDecoder().decode(BuilderState.self, from: JSONEncoder().encode(state)), state)

        let missing = StubTransport([("/sync-upstream.yml/dispatches", .init(status: 404))])
        do {
            try await client(missing).requestImport(operation)
            XCTFail("A missing sync-upstream workflow succeeded")
        } catch {
            XCTAssertEqual(error as? BuildClientError, .missingWorkflow("Sync Upstream"))
        }
    }

    func testLaunchScreenshotsComeFromTheRunsPrereleaseWithTheListFirst() async throws {
        let release = #"{"assets": [{"name": "notes.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/1"},"#
            + #" {"name": "home.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/2"},"#
            + #" {"name": "counter.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/3"},"#
            + #" {"name": "notes.txt", "url": "https://api.github.com/repos/owner/host/releases/assets/4"}]}"#
        let transport = StubTransport([
            ("/releases/tags/launch-7", .init(status: 200, body: release)),
            ("/releases/assets/1", .init(status: 302, headers: ["Location": "https://objects.example/1"])),
            ("objects.example/1", .init(status: 200, body: "N")),
            ("/releases/assets/2", .init(status: 302, headers: ["Location": "https://objects.example/2"])),
            ("objects.example/2", .init(status: 200, body: "H")),
            ("/releases/assets/3", .init(status: 302, headers: ["Location": "https://objects.example/3"])),
            ("objects.example/3", .init(status: 200, body: "C")),
        ])
        let screenshots = try await client(transport).launchScreenshots(runID: 7)
        XCTAssertEqual(screenshots, [LaunchScreenshot(name: "home", data: Data("H".utf8)),
                                     LaunchScreenshot(name: "counter", data: Data("C".utf8)),
                                     LaunchScreenshot(name: "notes", data: Data("N".utf8))])
        XCTAssertTrue(transport.requests.filter { $0.request.url!.host == "objects.example" }
            .allSatisfy { $0.request.value(forHTTPHeaderField: "Authorization") == nil })
        let none = try await client(StubTransport([("/releases/tags/launch-7", .init(status: 404))])).launchScreenshots(runID: 7)
        XCTAssertEqual(none, [])

        // Multi-variant screenshots (`home-dark-ja`, `home-light-en`, etc.) also keep `home*` first.
        let matrixRelease = #"{"assets": [{"name": "builder-light-en.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/10"},"#
            + #" {"name": "home-light-en.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/11"},"#
            + #" {"name": "home-dark-ja.jpg", "url": "https://api.github.com/repos/owner/host/releases/assets/12"}]}"#
        let matrixTransport = StubTransport([
            ("/releases/tags/launch-8", .init(status: 200, body: matrixRelease)),
            ("/releases/assets/10", .init(status: 302, headers: ["Location": "https://objects.example/10"])),
            ("objects.example/10", .init(status: 200, body: "B")),
            ("/releases/assets/11", .init(status: 302, headers: ["Location": "https://objects.example/11"])),
            ("objects.example/11", .init(status: 200, body: "HL")),
            ("/releases/assets/12", .init(status: 302, headers: ["Location": "https://objects.example/12"])),
            ("objects.example/12", .init(status: 200, body: "HD")),
        ])
        let matrixShots = try await client(matrixTransport).launchScreenshots(runID: 8)
        XCTAssertEqual(matrixShots.map(\.name), ["home-dark-ja", "home-light-en", "builder-light-en"])
    }

    func testDraftsAreTheModulesWhoseManifestSaysDraft() async throws {
        let transport = StubTransport([
            ("/contents/Modules/Notes/JibunKitFeature.json", .init(status: 200, body: #"{"schema": 1, "id": "notes", "draft": true}"#)),
            ("/contents/Modules/Builder/JibunKitFeature.json", .init(status: 200, body: #"{"schema": 1, "id": "builder"}"#)),
            ("/contents/Modules/Records/JibunKitFeature.json", .init(status: 404)),
            ("/contents/Modules?ref=main", .init(status: 200, body: #"""
                [{"name": "Builder", "type": "dir"}, {"name": "Notes", "type": "dir"},
                 {"name": "Records", "type": "dir"}, {"name": "README.md", "type": "file"}]
                """#)),
        ])
        let modules = try await client(transport).branchModules()
        XCTAssertEqual(modules.drafts, [DraftFeature(name: "Notes")])
        XCTAssertEqual(modules.features, [BuildableFeature(id: "builder", name: "Builder")])
        XCTAssertEqual(transport.requests.count, 4)
        let none = try await client(StubTransport([("/contents/Modules?ref=main", .init(status: 404))])).drafts()
        XCTAssertEqual(none, [])
    }

    func testAReportJoinsTheReportsOfEveryJobThatRan() async throws {
        let log = { (text: String) in
            "2026-10-12T07:00:21.0000000Z === JibunKit import report ===\n2026-10-12T07:00:21.0000001Z \(text)\n"
                + "2026-10-12T07:00:21.0000002Z === end of report ===\n"
        }
        let transport = StubTransport([
            ("/actions/runs/9/jobs", .init(status: 200, body: #"""
                {"jobs": [{"id": 1, "conclusion": "success"}, {"id": 2, "conclusion": "skipped"},
                          {"id": 3, "conclusion": "success"}]}
                """#)),
            ("/actions/jobs/1/logs", .init(status: 200, body: log("Wrote Modules/Notes as a draft"))),
            ("/actions/jobs/3/logs", .init(status: 200, body: log("Compile errors (1):"))),
        ])
        let report = try await client(transport).importReport(runID: 9)
        XCTAssertEqual(report, "Wrote Modules/Notes as a draft\n\nCompile errors (1):")
    }

    func testImportedFeaturesReadTheBranchRecord() async throws {
        let record = """
        {"schema": 1, "features": {
          "Notes": {"repository": "https://github.com/someone/notes", "ref": "HEAD", "commit": "\(String(repeating: "a", count: 40))", "path": ""},
          "Atlas": {"repository": "https://github.com/someone/apps", "ref": "v1", "commit": "\(String(repeating: "b", count: 40))", "path": "Modules/Atlas"}
        }}
        """
        let transport = StubTransport([("/contents/JibunKitImports.json", .init(status: 200, body: record))])
        let features = try await client(transport).importedFeatures()
        XCTAssertEqual(features.map(\.name), ["Atlas", "Notes"])
        XCTAssertEqual(features[0].path, "Modules/Atlas")
        let request = transport.requests[0].request
        XCTAssertEqual(request.url?.query, "ref=main")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/vnd.github.raw+json")

        let none = StubTransport([("/contents/JibunKitImports.json", .init(status: 404))])
        let empty = try await client(none).importedFeatures()
        XCTAssertEqual(empty, [])
    }

    func testImportRefreshFollowsTheRunAndReadsTheReportFromItsLog() async throws {
        let requestedAt = ISO8601DateFormatter().date(from: "2026-10-12T07:00:00Z")!
        let operation = FeatureImportOperation.add(repository: "https://github.com/someone/notes", ref: "", path: "", name: "Notes")
        let list = #"{"workflow_runs": [\#(runJSON(id: 7, status: "queued", conclusion: nil, created: "2026-10-12T07:00:02Z"))]}"#
        let started = try await client(StubTransport([("/import-feature.yml/runs?", .init(status: 200, body: list))]))
            .refresh(ImportRequest(operation: operation, requestedAt: requestedAt), now: requestedAt + 5)
        XCTAssertEqual(started.progress, .running(started.run!))
        XCTAssertNil(started.report)

        let log = [
            "2026-10-12T07:00:20.1000000Z ##[group]Run set -uo pipefail",
            "2026-10-12T07:00:20.1000001Z \u{1B}[36;1mecho \"=== JibunKit import report ===\"\u{1B}[0m",
            "2026-10-12T07:00:21.0000000Z === JibunKit import report ===",
            "2026-10-12T07:00:21.0000001Z Copied https://github.com/someone/notes (root) at abc into Modules/Notes: 7 files, 12 KB",
            "2026-10-12T07:00:21.0000002Z ",
            "2026-10-12T07:00:21.0000003Z Updated Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift.",
            "2026-10-12T07:00:21.0000004Z === end of report ===",
            "2026-10-12T07:00:22.0000000Z Committed abc",
        ].joined(separator: "\r\n")
        let transport = StubTransport([
            ("/actions/runs/7/jobs", .init(status: 200, body: #"{"jobs": [{"id": 70}]}"#)),
            ("/actions/runs/7", .init(status: 200, body: runJSON(id: 7, status: "completed", conclusion: "success",
                                                                 created: "2026-10-12T07:00:02Z"))),
            ("/actions/jobs/70/logs", .init(status: 302, headers: ["Location": "https://logs.example/70?sig=x"])),
            ("logs.example", .init(status: 200, body: log)),
        ])
        let finished = try await client(transport).refresh(started)
        XCTAssertEqual(finished.run?.succeeded, true)
        XCTAssertEqual(finished.report, """
            Copied https://github.com/someone/notes (root) at abc into Modules/Notes: 7 files, 12 KB

            Updated Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift.
            """)
        XCTAssertNil(transport.requests.last?.request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertFalse(transport.requests[2].followRedirects)
    }

    func testAReportWithoutMarkersIsNil() {
        XCTAssertNil(GitHubBuildClient.report(fromLog: "2026-10-12T07:00:21.0000000Z Checking out\n"))
        XCTAssertEqual(GitHubBuildClient.report(fromLog: "=== JibunKit import report ===\nerror: stopped"), "error: stopped")
    }

    func testStateFromAnEarlierVersionStillDecodes() throws {
        let earlier = #"{"repository": {"owner": "owner", "name": "host", "branch": "main"}}"#
        let state = try JSONDecoder().decode(BuilderState.self, from: Data(earlier.utf8))
        XCTAssertEqual(state.repository, repository)
        XCTAssertNil(state.importRequest)
        XCTAssertEqual(state.excludedFeatureIDs, [])

        let withImport = BuilderState(repository: repository, importRequest: ImportRequest(
            operation: .update(name: "Notes", ref: "v2"), requestedAt: Date(timeIntervalSince1970: 1_000_000), report: "done"),
            excludedFeatureIDs: ["counter", "reminder"])
        XCTAssertEqual(try JSONDecoder().decode(BuilderState.self, from: JSONEncoder().encode(withImport)), withImport)
    }

    func testStateRoundTrips() throws {
        let created = Date(timeIntervalSince1970: 1_000_000)
        let state = BuilderState(repository: repository, request: BuildRequest(
            requestedAt: created, run: BuildRun(id: 2, status: "completed", conclusion: "failure", created: created)))
        let decoded = try JSONDecoder().decode(BuilderState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded, state)
        XCTAssertEqual(BuildProgress(decoded.request), .finished(state.request!.run!))
        XCTAssertFalse(decoded.request!.run!.succeeded)
    }

    func testIPADownloadURLReturnsHTTPSRedirectWithoutFollowingIt() async throws {
        let release = #"{"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/2"}]}"#
        let storageURL = "https://release-assets.githubusercontent.com/assets/2?sig=xyz"
        let transport = StubTransport([
            ("/releases/tags/build-42", .init(status: 200, body: release)),
            ("/releases/assets/2", .init(status: 302, headers: ["Location": storageURL])),
        ])
        let resolved = try await client(transport).ipaDownloadURL(runID: 42)
        XCTAssertEqual(resolved.absoluteString, storageURL)
        XCTAssertEqual(transport.requests.count, 2)
        XCTAssertFalse(transport.requests[1].followRedirects)
        XCTAssertEqual(transport.requests[1].request.value(forHTTPHeaderField: "Accept"), "application/octet-stream")

        // Rejects non-HTTPS redirect, credentials in redirect, or missing redirect.
        for badReply in [
            StubTransport.Reply(status: 302, headers: ["Location": "http://insecure.example/app.ipa"]),
            StubTransport.Reply(status: 302, headers: ["Location": "https://user:pass@example.com/app.ipa"]),
            StubTransport.Reply(status: 200, body: "DIRECT"),
        ] {
            let badTransport = StubTransport([
                ("/releases/tags/build-42", .init(status: 200, body: release)),
                ("/releases/assets/2", badReply),
            ])
            do {
                _ = try await client(badTransport).ipaDownloadURL(runID: 42)
                XCTFail("Expected invalidResponse for \(badReply)")
            } catch {
                XCTAssertEqual(error as? BuildClientError, .invalidResponse)
            }
        }
    }
}

extension BuildRun {
    init(id: Int, status: String, conclusion: String?, created: Date) {
        self.init(id: id, status: status, conclusion: conclusion, createdAt: created,
                  htmlURL: URL(string: "https://github.com/owner/host/actions/runs/\(id)")!)
    }
}
