import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import BuilderFeature

final class BuilderDiagnosticsTests: XCTestCase {
    private let repository = BuildRepository(owner: "me", name: "my-jibunkit", branch: "main")

    func testSuggestFeatureNameNormalizesSlugsAndPaths() {
        XCTAssertEqual(RepositoryKindDetection.suggestFeatureName(from: "someone/habit-tracker"), "HabitTracker")
        XCTAssertEqual(RepositoryKindDetection.suggestFeatureName(from: "https://github.com/someone/my_notes.git"), "MyNotes")
        XCTAssertEqual(RepositoryKindDetection.suggestFeatureName(from: "Modules/QuickMemo"), "QuickMemo")
        XCTAssertEqual(RepositoryKindDetection.suggestFeatureName(from: "123app"), "App123app")
    }

    func testParsedImportReportExtractsSeverityAndHighlightsAndBuildsAIPrompt() {
        let raw = """
        Verdict: manual changes needed
        OK home
        warning: SwiftData container uses default store
        error: Cannot find type 'Foo' in scope
        """
        let parsed = ParsedImportReport.parse(raw)
        XCTAssertEqual(parsed.severity, .error)
        XCTAssertEqual(parsed.headline, "Verdict: manual changes needed")
        XCTAssertTrue(parsed.highlights.contains { $0.severity == .error && $0.text.contains("Cannot find type") })
        XCTAssertTrue(parsed.highlights.contains { $0.severity == .warning && $0.text.contains("SwiftData") })

        let prompt = ParsedImportReport.aiFixPrompt(
            operationTitle: "Migrate Notes",
            repository: "me/my-jibunkit",
            rawReport: raw
        )
        XCTAssertTrue(prompt.contains("Migrate Notes"))
        XCTAssertTrue(prompt.contains("me/my-jibunkit"))
        XCTAssertTrue(prompt.contains("AGENTS.md"))
        XCTAssertTrue(prompt.contains("Cannot find type 'Foo'"))
    }

    func testRunProgressParsesInProgressJobSteps() async throws {
        let transport = MockTransport { request, _ in
            XCTAssertEqual(request.url?.path, "/repos/me/my-jibunkit/actions/runs/55/jobs")
            let body = """
            {"jobs":[{"name":"Xcode 26.6 (Release IPA)","status":"in_progress","steps":[
              {"name":"Check out source","status":"completed"},
              {"name":"Setup build tools","status":"completed"},
              {"name":"Generate and build","status":"in_progress"},
              {"name":"Package IPA","status":"queued"}
            ]}]}
            """
            return (Data(body.utf8), self.http(request, status: 200))
        }
        let client = GitHubBuildClient(repository: repository, token: "tok", transport: transport)
        let progress = try await client.runProgress(runID: 55)
        XCTAssertEqual(progress?.jobName, "Xcode 26.6 (Release IPA)")
        XCTAssertEqual(progress?.currentStepName, "Generate and build")
        XCTAssertEqual(progress?.completedSteps, 2)
        XCTAssertEqual(progress?.totalSteps, 4)
        XCTAssertEqual(progress?.fractionCompleted ?? 0, 0.5, accuracy: 0.001)
    }

    func testDiagnoseRepositoryChecksBranchAndWorkflows() async {
        let transport = MockTransport { request, _ in
            switch request.url?.path {
            case "/repos/me/my-jibunkit/branches/main":
                return (Data("{}".utf8), self.http(request, status: 200))
            case "/repos/me/my-jibunkit/contents/.github/workflows":
                let body = """
                [{"name":"quick-ipa.yml","type":"file"},{"name":"import-feature.yml","type":"file"},{"name":"migrate-app.yml","type":"file"},{"name":"smoke-test.yml","type":"file"},{"name":"sync-upstream.yml","type":"file"},{"name":"new-feature.yml","type":"file"}]
                """
                return (Data(body.utf8), self.http(request, status: 200))
            default:
                return (Data(), self.http(request, status: 404))
            }
        }
        let client = GitHubBuildClient(repository: repository, token: "tok", transport: transport)
        let diag = await client.diagnoseRepository()
        XCTAssertTrue(diag.isReadyForBuilds)
        XCTAssertTrue(diag.hasImport)
        XCTAssertTrue(diag.hasMigrate)
        XCTAssertTrue(diag.hasLaunchCheck)
        XCTAssertTrue(diag.hasSyncUpstream)
        XCTAssertTrue(diag.hasNewFeature)
    }

    func testDetectRepositoryKindIdentifiesJibunKitFeatureAndStandardApp() async {
        let transport = MockTransport { request, _ in
            switch request.url?.path {
            case "/repos/alice/notes/contents/JibunKitFeature.json":
                return (Data(#"{"id":"notes"}"#.utf8), self.http(request, status: 200))
            case "/repos/bob/plain-app/contents/JibunKitFeature.json":
                return (Data(), self.http(request, status: 404))
            case "/repos/bob/plain-app/contents":
                return (Data("[]".utf8), self.http(request, status: 200))
            default:
                return (Data(), self.http(request, status: 404))
            }
        }
        let client = GitHubBuildClient(repository: repository, token: "tok", transport: transport)

        let featureKind = await client.detectRepositoryKind(BuildRepository(owner: "alice", name: "notes", branch: "main"))
        XCTAssertEqual(featureKind, .jibunkitFeature(id: "notes", suggestedName: "Notes"))

        let appKind = await client.detectRepositoryKind(BuildRepository(owner: "bob", name: "plain-app", branch: "main"))
        XCTAssertEqual(appKind, .standardApp(suggestedName: "PlainApp"))
    }

    func testFetchCatalogAndScaffoldOperationRoundTrip() async throws {
        let transport = MockTransport { request, _ in
            switch request.url?.path {
            case "/repos/y-aplus/JibunKit/contents/docs/catalog.json":
                let body = """
                {"features":[{"id":"records","name":"Records","summary":"Files and notes reference","repository":"https://github.com/y-aplus/JibunKit","path":"Modules/Records","ref":"main","tags":["reference"]}]}
                """
                return (Data(body.utf8), self.http(request, status: 200))
            default:
                return (Data(), self.http(request, status: 404))
            }
        }
        let client = GitHubBuildClient(repository: repository, token: "tok", transport: transport)
        let entries = try await client.fetchCatalog(from: .defaultUpstream)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(entries.first?.name, "Records")

        let op = FeatureImportOperation.scaffold(name: "HabitTracker", template: "swiftdata")
        XCTAssertEqual(op.workflow, "new-feature.yml")
        XCTAssertEqual(op.inputs, ["name": "HabitTracker", "template": "swiftdata"])
        let encoded = try JSONEncoder().encode(op)
        let decoded = try JSONDecoder().decode(FeatureImportOperation.self, from: encoded)
        XCTAssertEqual(decoded, op)

        let launchOp = FeatureImportOperation.launch(
            draft: "",
            excludedFeatures: ["counter"],
            changedOnly: true,
            appearances: ["light", "dark"],
            locales: ["en", "ja"]
        )
        XCTAssertEqual(launchOp.inputs["appearances"], "light,dark")
        XCTAssertEqual(launchOp.inputs["locales"], "en,ja")
        XCTAssertEqual(launchOp.inputs["changed_only"], "true")
    }

    private func http(_ request: URLRequest, status: Int) -> HTTPURLResponse {
        HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
    }
}

private final class MockTransport: BuildHTTPTransport, @unchecked Sendable {
    let handler: (URLRequest, Bool) throws -> (Data, HTTPURLResponse)
    init(_ handler: @escaping (URLRequest, Bool) throws -> (Data, HTTPURLResponse)) {
        self.handler = handler
    }
    func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        try handler(request, followRedirects)
    }
}
