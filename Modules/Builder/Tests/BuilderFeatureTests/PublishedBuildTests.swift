import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import BuilderFeature

final class PublishedBuildTests: XCTestCase {
    private let repository = BuildRepository(owner: "owner", name: "host", branch: "main")
    private let created = ISO8601DateFormatter().date(from: "2026-12-20T07:10:03Z")!
    private var directory: URL!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("builder-published-\(UUID())", isDirectory: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func run(_ id: Int) -> BuildRun {
        BuildRun(id: id, status: "completed", conclusion: "success", createdAt: created,
                 htmlURL: URL(string: "https://github.com/owner/host/actions/runs/\(id)")!)
    }

    private func build(_ id: Int) -> PublishedBuild { PublishedBuild(run: run(id), commit: "abcdef0123", summary: "Change") }

    private func runReply(_ id: Int, branch: String = "main", conclusion: String = "success",
                          commit: String = #"{"message": "Add notes\n\nDetails"}"#) -> StubTransport.Reply {
        .init(status: 200, body: """
        {"id": \(id), "status": "completed", "conclusion": "\(conclusion)", "created_at": "2026-12-20T07:10:03Z",
         "html_url": "https://github.com/owner/host/actions/runs/\(id)", "head_branch": "\(branch)",
         "head_sha": "abcdef0123", "head_commit": \(commit)}
        """)
    }

    private func releases(_ ids: [Int]) -> StubTransport.Reply {
        .init(status: 200, body: "[" + ids.map {
            #"{"tag_name": "build-\#($0)", "prerelease": true, "assets": [{"name": "JibunKit.ipa"}]}"#
        }.joined(separator: ",") + "]")
    }

    private func download(_ id: Int) -> [(String, StubTransport.Reply)] {
        [("/releases/tags/build-\(id)", .init(status: 200, body: """
            {"assets": [{"name": "JibunKit.ipa", "url": "https://api.github.com/repos/owner/host/releases/assets/\(id)"}]}
            """)),
         ("/releases/assets/\(id)", .init(status: 200, body: "IPA\(id)"))]
    }

    /// A model whose last build is `selected`, downloaded, in an app built by run `installed`.
    @MainActor
    private func makeModel(selected: Int, installed: Int, _ replies: [(String, StubTransport.Reply)]) throws
        -> (BuilderModel, MemoryStorage, StubTransport) {
        let file = BuiltIPA.file(for: run(selected), in: directory)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("IPA\(selected)".utf8).write(to: file)
        let storage = MemoryStorage(state: BuilderState(
            repository: repository, request: BuildRequest(requestedAt: created, run: run(selected))), token: "secret")
        let transport = StubTransport(replies)
        let model = BuilderModel(environment: BuilderEnvironment(
            storage: storage, transport: transport, ipaDirectory: directory,
            installedBuild: InstalledBuild(runID: installed, commit: "")))
        return (model, storage, transport)
    }

    func testListsTheBranchsSuccessfulBuildsNewestFirst() async throws {
        let transport = StubTransport([
            ("/releases?per_page=30", releases([10, 50, 40, 30, 20])),
            ("/actions/runs/50", runReply(50)),
            ("/actions/runs/40", runReply(40, branch: "feature")),
            ("/actions/runs/30", .init(status: 404)),
            ("/actions/runs/20", runReply(20, conclusion: "failure")),
            ("/actions/runs/10", runReply(10, commit: "null")),
        ])
        let builds = try await GitHubBuildClient(repository: repository, token: "secret", transport: transport).publishedBuilds()
        XCTAssertEqual(builds.map(\.id), [50, 10])
        XCTAssertEqual(builds[0].summary, "Add notes")
        XCTAssertEqual(builds[0].shortCommit, "abcdef0")
        XCTAssertEqual(builds[1].summary, "")
    }

    @MainActor
    func testAnEarlierBuildStaysChosenWhileNoLaterBuildAppears() async throws {
        let (model, storage, _) = try makeModel(selected: 50, installed: 50, download(30))
        model.publishedBuilds = [build(50), build(40), build(30)]

        let chosen = await model.choose(build(30))
        XCTAssertTrue(chosen)
        XCTAssertEqual(storage.state.request?.run?.id, 30)
        XCTAssertEqual(storage.state.skippedNewerRunID, 50)
        XCTAssertTrue(model.isEarlierBuildChosen)
        XCTAssertFalse(FileManager.default.fileExists(atPath: BuiltIPA.file(for: run(50), in: directory).path))

        // After installing it, the app is build 30 and finds build 50 again.
        let reopened = BuilderModel(environment: BuilderEnvironment(
            storage: storage, transport: StubTransport([]), ipaDirectory: directory,
            installedBuild: InstalledBuild(runID: 30, commit: "")))
        reopened.newerBuild = run(50)
        XCTAssertFalse(reopened.canUseNewerBuild)
        XCTAssertEqual(reopened.installableRun?.id, 30)
        let url = await reopened.prepareAndBeginShortcutInstall()
        XCTAssertNotNil(url)
        XCTAssertEqual(storage.state.request?.run?.id, 30, "Installing must not switch to the skipped build")
        let file = try await BuiltIPA.latest(storage: storage, transport: StubTransport([]), ipaDirectory: directory)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "IPA30", "The shortcut gets the chosen build")

        // A build made after the choice is offered as before.
        reopened.newerBuild = run(60)
        XCTAssertTrue(reopened.canUseNewerBuild)
        reopened.useNewerBuild()
        XCTAssertNil(storage.state.skippedNewerRunID)
        XCTAssertFalse(reopened.isEarlierBuildChosen)
    }

    @MainActor
    func testChoosingTheNewestBuildSkipsNothing() async throws {
        let (model, storage, _) = try makeModel(selected: 30, installed: 30, download(50))
        model.state.skippedNewerRunID = 50
        model.newerBuild = run(50)
        model.publishedBuilds = [build(50), build(30)]
        let chosen = await model.choose(build(50))
        XCTAssertTrue(chosen)
        XCTAssertNil(storage.state.skippedNewerRunID)
        XCTAssertFalse(model.isEarlierBuildChosen)
    }

    @MainActor
    func testADeletedBuildKeepsThePreviousChoiceAndItsIPA() async throws {
        let (model, storage, _) = try makeModel(selected: 50, installed: 50, [("/releases/tags/build-30", .init(status: 404))])
        model.publishedBuilds = [build(50), build(30)]
        let before = storage.state
        let chosen = await model.choose(build(30))
        XCTAssertFalse(chosen)
        XCTAssertTrue(model.isError)
        XCTAssertFalse(model.isWorking)
        XCTAssertEqual(storage.state, before)
        XCTAssertEqual(model.state, before)
        XCTAssertEqual(model.readyIPAURL, BuiltIPA.file(for: run(50), in: directory))
        XCTAssertTrue(FileManager.default.fileExists(atPath: BuiltIPA.file(for: run(50), in: directory).path))
        XCTAssertEqual(model.publishedBuilds.map(\.id), [50])
    }

    @MainActor
    func testNoBuildCanBeChosenWhileOneIsRunning() async throws {
        let (model, _, transport) = try makeModel(selected: 50, installed: 50, [])
        model.state.request = BuildRequest(requestedAt: created)
        let chosen = await model.choose(build(30))
        XCTAssertFalse(chosen)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    @MainActor
    func testAnotherBranchForgetsTheSkippedBuild() throws {
        let (model, storage, _) = try makeModel(selected: 30, installed: 30, [])
        model.state.skippedNewerRunID = 50
        model.publishedBuilds = [build(50)]
        model.saveSettings()
        XCTAssertEqual(storage.state.skippedNewerRunID, 50, "Saving the same repository keeps the choice")
        model.branch = "dev"
        model.saveSettings()
        XCTAssertNil(storage.state.skippedNewerRunID)
        XCTAssertTrue(model.publishedBuilds.isEmpty)
    }

    func testStateSavedByAnOlderBuilderStillLoads() throws {
        let old = try JSONDecoder().decode(BuilderState.self, from: Data(#"{"excludedFeatureIDs": ["counter"]}"#.utf8))
        XCTAssertNil(old.skippedNewerRunID)
        let state = BuilderState(skippedNewerRunID: 50)
        XCTAssertEqual(try JSONDecoder().decode(BuilderState.self, from: JSONEncoder().encode(state)), state)
    }
}
