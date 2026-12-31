import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The GitHub repository and branch whose "Build IPA (quick)" workflow builds
/// this JibunKit.
public struct BuildRepository: Codable, Equatable, Sendable {
    public var owner: String
    public var name: String
    public var branch: String

    public init(owner: String, name: String, branch: String) {
        self.owner = owner
        self.name = name
        self.branch = branch
    }

    /// Accepts `OWNER/REPO`, optionally as a github.com URL.
    public init?(slug: String, branch: String) {
        var text = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://github.com/", "http://github.com/", "github.com/"] where text.hasPrefix(prefix) {
            text.removeFirst(prefix.count)
        }
        if text.hasSuffix(".git") { text.removeLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        let branch = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard parts.count == 2 else { return nil }
        self.init(owner: String(parts[0]), name: String(parts[1]), branch: branch.isEmpty ? "main" : branch)
        guard isValid else { return nil }
    }

    public var slug: String { "\(owner)/\(name)" }

    /// GitHub's form for a new fine-grained token with this owner, the name and
    /// the permissions Builder needs filled in. GitHub cannot pre-select the
    /// repository; the user chooses it under Repository access.
    /// https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens
    public var tokenCreationURL: URL {
        var components = URLComponents(string: "https://github.com/settings/personal-access-tokens/new")!
        components.queryItems = [
            URLQueryItem(name: "name", value: "JibunKit Build"),
            URLQueryItem(name: "description", value: "Starts the Build IPA (quick) workflow of \(slug) from JibunKit"),
            URLQueryItem(name: "target_name", value: owner),
            URLQueryItem(name: "expires_in", value: "90"),
            URLQueryItem(name: "actions", value: "write"),
            URLQueryItem(name: "contents", value: "read"),
        ]
        return components.url!
    }

    public var isValid: Bool {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        return [owner, name].allSatisfy { !$0.isEmpty && $0.unicodeScalars.allSatisfy(allowed.contains) }
            && !branch.isEmpty && !branch.contains("..") && !branch.hasPrefix("/")
    }
}

/// One run of the quick build workflow.
public struct BuildRun: Codable, Equatable, Sendable {
    public let id: Int
    public let status: String
    public let conclusion: String?
    public let createdAt: Date
    public let htmlURL: URL

    public init(id: Int, status: String, conclusion: String?, createdAt: Date, htmlURL: URL) {
        self.id = id
        self.status = status
        self.conclusion = conclusion
        self.createdAt = createdAt
        self.htmlURL = htmlURL
    }

    public var isFinished: Bool { status == "completed" }
    public var succeeded: Bool { isFinished && conclusion == "success" }

    enum CodingKeys: String, CodingKey {
        case id, status, conclusion
        case createdAt = "created_at"
        case htmlURL = "html_url"
    }
}

/// A Feature copied from another repository, as recorded in the host's
/// JibunKitImports.json by `Tools/jibunkit-feature.py add`.
public struct ImportedFeature: Codable, Equatable, Identifiable, Sendable {
    public var name: String
    public var repository: String
    public var ref: String
    public var commit: String
    public var path: String

    public init(name: String, repository: String, ref: String, commit: String, path: String) {
        self.name = name
        self.repository = repository
        self.ref = ref
        self.commit = commit
        self.path = path
    }

    public var id: String { name }
}

/// A Feature under Modules/ whose JibunKitFeature.json says `"draft": true`:
/// moved in by Migrate App and not connected to builds yet.
public struct DraftFeature: Codable, Equatable, Identifiable, Sendable {
    public var name: String

    public init(name: String) {
        self.name = name
    }

    public var id: String { name }
}

/// A Feature that can be included in or omitted from a build.
public struct BuildableFeature: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var isBundled: Bool

    public init(id: String, name: String, isBundled: Bool = false) {
        self.id = id
        self.name = name
        self.isBundled = isBundled
    }

    /// Builder stays included so this device can still request the next build.
    public var isRequired: Bool { id == "builder" }

    /// Sample Features bundled with the host repository.
    public static let bundledSamples: [BuildableFeature] = [
        BuildableFeature(id: "counter", name: "Counter", isBundled: true),
        BuildableFeature(id: "reminder", name: "Reminder", isBundled: true),
    ]
}

/// Connected Features and drafts discovered under `Modules/` on a branch.
public struct BranchModules: Equatable, Sendable {
    public var features: [BuildableFeature]
    public var drafts: [DraftFeature]

    public init(features: [BuildableFeature] = [], drafts: [DraftFeature] = []) {
        self.features = features
        self.drafts = drafts
    }
}

/// One screenshot of the Launch check: `home` for the mini app list, otherwise a mini app ID.
public struct LaunchScreenshot: Equatable, Identifiable, Sendable {
    public var name: String
    public var data: Data

    public init(name: String, data: Data) {
        self.name = name
        self.data = data
    }

    public var id: String { name }
}

/// One run of a workflow that changes the Features of the branch or reports on
/// another repository: Import Feature, Check Compatibility, Migrate App or
/// Connect Draft.
public enum FeatureImportOperation: Codable, Equatable, Sendable {
    /// Empty strings leave the choice to the tool: the default branch, the
    /// repository root and a name derived from the path or URL.
    case add(repository: String, ref: String, path: String, name: String)
    /// An empty ref keeps the recorded one.
    case update(name: String, ref: String)
    case remove(name: String)
    /// Reports how far a repository is from a JibunKit Feature; commits nothing.
    case inspect(repository: String, ref: String, path: String)
    /// Moves an ordinary app in as a draft Feature, then reports what still fails to compile.
    case migrate(repository: String, ref: String, path: String, name: String)
    /// Connects a draft once it compiles and `check` reports nothing for it.
    case connect(name: String)
    /// Opens mini apps in the iOS Simulator and takes screenshots; with a draft
    /// name, connects that draft for the check only. Commits nothing.
    case launch(
        draft: String,
        excludedFeatures: [String] = [],
        changedOnly: Bool = false,
        appearances: [String] = [],
        locales: [String] = []
    )
    /// Fetches and merges upstream JibunKit changes into the branch after
    /// verification (`launch`, `compile` or `fast`).
    case syncUpstream(upstream: String, ref: String, verifyMode: String)
    /// Scaffolds a new Feature under `Modules/<Name>` from a starter template.
    case scaffold(name: String, template: String)

    private enum CaseKey: String, CodingKey {
        case add, update, remove, inspect, migrate, connect, launch, syncUpstream, scaffold
    }

    private enum AddKeys: String, CodingKey { case repository, ref, path, name }
    private enum UpdateKeys: String, CodingKey { case name, ref }
    private enum RemoveKeys: String, CodingKey { case name }
    private enum InspectKeys: String, CodingKey { case repository, ref, path }
    private enum MigrateKeys: String, CodingKey { case repository, ref, path, name }
    private enum ConnectKeys: String, CodingKey { case name }
    private enum LaunchKeys: String, CodingKey { case draft, excludedFeatures, changedOnly, appearances, locales }
    private enum SyncUpstreamKeys: String, CodingKey { case upstream, ref, verifyMode }
    private enum ScaffoldKeys: String, CodingKey { case name, template }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CaseKey.self)
        guard let key = container.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Empty FeatureImportOperation"))
        }
        switch key {
        case .add:
            let nested = try container.nestedContainer(keyedBy: AddKeys.self, forKey: .add)
            self = .add(
                repository: try nested.decode(String.self, forKey: .repository),
                ref: try nested.decode(String.self, forKey: .ref),
                path: try nested.decode(String.self, forKey: .path),
                name: try nested.decode(String.self, forKey: .name)
            )
        case .update:
            let nested = try container.nestedContainer(keyedBy: UpdateKeys.self, forKey: .update)
            self = .update(
                name: try nested.decode(String.self, forKey: .name),
                ref: try nested.decode(String.self, forKey: .ref)
            )
        case .remove:
            let nested = try container.nestedContainer(keyedBy: RemoveKeys.self, forKey: .remove)
            self = .remove(name: try nested.decode(String.self, forKey: .name))
        case .inspect:
            let nested = try container.nestedContainer(keyedBy: InspectKeys.self, forKey: .inspect)
            self = .inspect(
                repository: try nested.decode(String.self, forKey: .repository),
                ref: try nested.decode(String.self, forKey: .ref),
                path: try nested.decode(String.self, forKey: .path)
            )
        case .migrate:
            let nested = try container.nestedContainer(keyedBy: MigrateKeys.self, forKey: .migrate)
            self = .migrate(
                repository: try nested.decode(String.self, forKey: .repository),
                ref: try nested.decode(String.self, forKey: .ref),
                path: try nested.decode(String.self, forKey: .path),
                name: try nested.decode(String.self, forKey: .name)
            )
        case .connect:
            let nested = try container.nestedContainer(keyedBy: ConnectKeys.self, forKey: .connect)
            self = .connect(name: try nested.decode(String.self, forKey: .name))
        case .launch:
            let nested = try container.nestedContainer(keyedBy: LaunchKeys.self, forKey: .launch)
            self = .launch(
                draft: try nested.decodeIfPresent(String.self, forKey: .draft) ?? "",
                excludedFeatures: try nested.decodeIfPresent([String].self, forKey: .excludedFeatures) ?? [],
                changedOnly: try nested.decodeIfPresent(Bool.self, forKey: .changedOnly) ?? false,
                appearances: try nested.decodeIfPresent([String].self, forKey: .appearances) ?? [],
                locales: try nested.decodeIfPresent([String].self, forKey: .locales) ?? []
            )
        case .syncUpstream:
            let nested = try container.nestedContainer(keyedBy: SyncUpstreamKeys.self, forKey: .syncUpstream)
            self = .syncUpstream(
                upstream: try nested.decode(String.self, forKey: .upstream),
                ref: try nested.decode(String.self, forKey: .ref),
                verifyMode: try nested.decode(String.self, forKey: .verifyMode)
            )
        case .scaffold:
            let nested = try container.nestedContainer(keyedBy: ScaffoldKeys.self, forKey: .scaffold)
            self = .scaffold(
                name: try nested.decode(String.self, forKey: .name),
                template: try nested.decodeIfPresent(String.self, forKey: .template) ?? "blank"
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CaseKey.self)
        switch self {
        case let .add(repository, ref, path, name):
            var nested = container.nestedContainer(keyedBy: AddKeys.self, forKey: .add)
            try nested.encode(repository, forKey: .repository)
            try nested.encode(ref, forKey: .ref)
            try nested.encode(path, forKey: .path)
            try nested.encode(name, forKey: .name)
        case let .update(name, ref):
            var nested = container.nestedContainer(keyedBy: UpdateKeys.self, forKey: .update)
            try nested.encode(name, forKey: .name)
            try nested.encode(ref, forKey: .ref)
        case let .remove(name):
            var nested = container.nestedContainer(keyedBy: RemoveKeys.self, forKey: .remove)
            try nested.encode(name, forKey: .name)
        case let .inspect(repository, ref, path):
            var nested = container.nestedContainer(keyedBy: InspectKeys.self, forKey: .inspect)
            try nested.encode(repository, forKey: .repository)
            try nested.encode(ref, forKey: .ref)
            try nested.encode(path, forKey: .path)
        case let .migrate(repository, ref, path, name):
            var nested = container.nestedContainer(keyedBy: MigrateKeys.self, forKey: .migrate)
            try nested.encode(repository, forKey: .repository)
            try nested.encode(ref, forKey: .ref)
            try nested.encode(path, forKey: .path)
            try nested.encode(name, forKey: .name)
        case let .connect(name):
            var nested = container.nestedContainer(keyedBy: ConnectKeys.self, forKey: .connect)
            try nested.encode(name, forKey: .name)
        case let .launch(draft, excludedFeatures, changedOnly, appearances, locales):
            var nested = container.nestedContainer(keyedBy: LaunchKeys.self, forKey: .launch)
            try nested.encode(draft, forKey: .draft)
            if !excludedFeatures.isEmpty {
                try nested.encode(excludedFeatures, forKey: .excludedFeatures)
            }
            if changedOnly {
                try nested.encode(changedOnly, forKey: .changedOnly)
            }
            if !appearances.isEmpty {
                try nested.encode(appearances, forKey: .appearances)
            }
            if !locales.isEmpty {
                try nested.encode(locales, forKey: .locales)
            }
        case let .syncUpstream(upstream, ref, verifyMode):
            var nested = container.nestedContainer(keyedBy: SyncUpstreamKeys.self, forKey: .syncUpstream)
            try nested.encode(upstream, forKey: .upstream)
            try nested.encode(ref, forKey: .ref)
            try nested.encode(verifyMode, forKey: .verifyMode)
        case let .scaffold(name, template):
            var nested = container.nestedContainer(keyedBy: ScaffoldKeys.self, forKey: .scaffold)
            try nested.encode(name, forKey: .name)
            try nested.encode(template, forKey: .template)
        }
    }

    public var workflow: String {
        switch self {
        case .add, .update, .remove: GitHubBuildClient.importWorkflow
        case .inspect: GitHubBuildClient.checkWorkflow
        case .migrate: GitHubBuildClient.migrateWorkflow
        case .connect: GitHubBuildClient.connectWorkflow
        case .launch: GitHubBuildClient.launchWorkflow
        case .syncUpstream: GitHubBuildClient.syncUpstreamWorkflow
        case .scaffold: GitHubBuildClient.newFeatureWorkflow
        }
    }

    /// Whether this operation syncs upstream JibunKit into the host branch.
    var isUpstreamSync: Bool {
        if case .syncUpstream = self { return true }
        return false
    }

    /// Whether the run may attach screenshots to a `launch-RUN_ID` prerelease.
    var takesScreenshots: Bool {
        switch self {
        case .migrate, .launch: true
        case .add, .update, .remove, .inspect, .connect, .syncUpstream, .scaffold: false
        }
    }

    /// The draft name if this operation migrated or launch-checked a draft.
    var draftNameForConnect: String? {
        switch self {
        case let .migrate(_, _, _, name) where !name.isEmpty: return name
        case let .launch(draft, _, _, _, _) where !draft.isEmpty: return draft
        default: return nil
        }
    }

    /// The workflow's name in the repository's Actions page.
    var workflowTitle: String {
        switch self {
        case .add, .update, .remove: "Import Feature"
        case .inspect: "Check Compatibility"
        case .migrate: "Migrate App"
        case .connect: "Connect Draft"
        case .launch: "Launch check"
        case .syncUpstream: "Sync Upstream"
        case .scaffold: "New Feature"
        }
    }

    public var inputs: [String: String] {
        switch self {
        case let .add(repository, ref, path, name):
            return ["operation": "add", "repository": repository, "ref": ref, "path": path, "name": name]
        case let .update(name, ref):
            return ["operation": "update", "name": name, "ref": ref]
        case let .remove(name):
            return ["operation": "remove", "name": name]
        case let .inspect(repository, ref, path):
            return ["repository": repository, "ref": ref, "path": path]
        case let .migrate(repository, ref, path, name):
            return ["repository": repository, "ref": ref, "path": path, "name": name]
        case let .connect(name):
            return ["name": name]
        case let .launch(draft, excludedFeatures, changedOnly, appearances, locales):
            var result: [String: String] = [:]
            if !draft.isEmpty {
                // A draft is opened even while `check` still reports findings; the report lists them.
                result["draft"] = draft
                result["ignore_check"] = "true"
            } else if changedOnly {
                result["changed_only"] = "true"
            }
            let excluded = Set(excludedFeatures
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty && $0 != "builder" })
                .sorted()
            if !excluded.isEmpty {
                result["exclude_features"] = excluded.joined(separator: ",")
            }
            if !appearances.isEmpty {
                result["appearances"] = appearances.joined(separator: ",")
            }
            if !locales.isEmpty {
                result["locales"] = locales.joined(separator: ",")
            }
            return result
        case let .syncUpstream(upstream, ref, verifyMode):
            return ["upstream": upstream, "upstream_ref": ref, "verify_mode": verifyMode]
        case let .scaffold(name, template):
            return ["name": name, "template": template]
        }
    }
}

public enum BuildClientError: Error, Equatable, LocalizedError {
    case invalidToken
    case forbidden(String)
    case notFound
    case rejected(String)
    case server(Int)
    case missingIPA
    case invalidResponse
    /// The repository predates the workflow, named as in its Actions page.
    case missingWorkflow(String)

    public var errorDescription: String? {
        switch self {
        case .invalidToken:
            BuilderText.localized("GitHub did not accept the token. Enter a new one.")
        case .forbidden(let message):
            BuilderText.localized("The token lacks a permission: %@", message)
        case .notFound:
            BuilderText.localized("The repository or its quick build workflow was not found, or the token cannot see it.")
        case .rejected(let message):
            BuilderText.localized("GitHub rejected the request: %@", message)
        case .server(let status):
            BuilderText.localized("GitHub returned HTTP %lld. Try again later.", status)
        case .missingIPA:
            BuilderText.localized("The build finished, but its IPA was not found.")
        case .invalidResponse:
            BuilderText.localized("GitHub returned an unexpected response.")
        case .missingWorkflow(let name):
            BuilderText.localized("The repository has no %@ workflow. Update it from JibunKit first.", name)
        }
    }
}

/// Sends one HTTP request. `followRedirects: false` returns a redirect itself.
public protocol BuildHTTPTransport: Sendable {
    func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse)
    /// レスポンス本文を直接ファイルへ保存する（既定実装は `data(for:followRedirects:)` にフォールバックする）。
    func download(for request: URLRequest, followRedirects: Bool, to destination: URL) async throws -> HTTPURLResponse
}

public extension BuildHTTPTransport {
    func download(for request: URLRequest, followRedirects: Bool, to destination: URL) async throws -> HTTPURLResponse {
        let (data, response) = try await data(for: request, followRedirects: followRedirects)
        if (200..<300).contains(response.statusCode), !data.isEmpty {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
        }
        return response
    }
}

/// Starts the repository's quick build, follows it and fetches its IPA through
/// the GitHub REST API.
public struct GitHubBuildClient: Sendable {
    public static let workflow = "quick-ipa.yml"
    public static let importWorkflow = "import-feature.yml"
    public static let checkWorkflow = "check-compatibility.yml"
    public static let migrateWorkflow = "migrate-app.yml"
    public static let connectWorkflow = "connect-draft.yml"
    public static let launchWorkflow = "smoke-test.yml"
    public static let syncUpstreamWorkflow = "sync-upstream.yml"
    public static let newFeatureWorkflow = "new-feature.yml"
    public static let catalogFile = "docs/catalog.json"
    public static let ipaName = "JibunKit.ipa"
    public static let importsFile = "JibunKitImports.json"
    /// The Feature workflows print the tool's output between these lines.
    static let reportStart = "=== JibunKit import report ==="
    static let reportEnd = "=== end of report ==="

    public let repository: BuildRepository
    private let token: String
    private let transport: any BuildHTTPTransport

    public init(repository: BuildRepository, token: String, transport: any BuildHTTPTransport) {
        self.repository = repository
        self.token = token
        self.transport = transport
    }

    /// Asks GitHub to run the workflow with `publish`, which attaches the IPA
    /// to the `build-RUN_ID` prerelease. Non-empty `excluding` omits those
    /// Feature IDs from the build.
    public func requestBuild(excluding excludedFeatureIDs: [String] = []) async throws {
        var inputs = ["publish": "true"]
        let excluded = Set(excludedFeatureIDs
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0 != "builder" })
            .sorted()
        if !excluded.isEmpty {
            inputs["exclude_features"] = excluded.joined(separator: ",")
        }
        try await dispatch(workflow: Self.workflow, inputs: inputs)
    }

    /// Asks GitHub to run the operation's workflow.
    public func requestImport(_ operation: FeatureImportOperation) async throws {
        do {
            try await dispatch(workflow: operation.workflow, inputs: operation.inputs)
        } catch BuildClientError.notFound {
            throw BuildClientError.missingWorkflow(operation.workflowTitle)
        }
    }

    private func dispatch(workflow: String, inputs: [String: String]) async throws {
        let body = try JSONSerialization.data(withJSONObject: ["ref": repository.branch, "inputs": inputs] as [String: Any])
        _ = try await send(path: "actions/workflows/\(workflow)/dispatches", method: "POST", body: body)
    }

    /// The newest run of the workflow on the branch created at or after `since`.
    public func latestRun(workflow: String = Self.workflow, since: Date) async throws -> BuildRun? {
        let query = [URLQueryItem(name: "branch", value: repository.branch),
                     URLQueryItem(name: "event", value: "workflow_dispatch"),
                     URLQueryItem(name: "per_page", value: "10")]
        let data = try await send(path: "actions/workflows/\(workflow)/runs", query: query)
        struct Runs: Decodable { let workflow_runs: [BuildRun] }
        return try decode(Runs.self, from: data).workflow_runs
            .filter { $0.createdAt >= since }
            .max { $0.createdAt < $1.createdAt }
    }

    public func run(id: Int) async throws -> BuildRun {
        try decode(BuildRun.self, from: try await send(path: "actions/runs/\(id)"))
    }

    /// Reads the active job's step progress so Builder can show a progress bar
    /// and the current step name instead of an opaque spinner.
    public func runProgress(runID: Int) async throws -> WorkflowStepProgress? {
        struct JobsResponse: Decodable {
            struct Step: Decodable {
                let name: String
                let status: String
            }
            struct Job: Decodable {
                let name: String
                let status: String
                let steps: [Step]?
            }
            let jobs: [Job]
        }
        let response = try decode(JobsResponse.self, from: try await send(path: "actions/runs/\(runID)/jobs"))
        let activeJob = response.jobs.first(where: { $0.status == "in_progress" })
            ?? response.jobs.last(where: { $0.status == "completed" })
            ?? response.jobs.first
        guard let job = activeJob else { return nil }
        let steps = job.steps ?? []
        let completed = steps.filter { $0.status == "completed" }.count
        let current = steps.first(where: { $0.status == "in_progress" })?.name
        return WorkflowStepProgress(
            jobName: job.name,
            currentStepName: current,
            completedSteps: completed,
            totalSteps: steps.count
        )
    }

    /// Checks repository reachability, branch existence, and available JibunKit
    /// workflows so setup issues are diagnosed visually inside Builder.
    public func diagnoseRepository() async -> RepositoryDiagnostics {
        do {
            _ = try await send(path: "branches/\(repository.branch)")
        } catch BuildClientError.invalidToken {
            return RepositoryDiagnostics(
                repositoryReachable: false,
                branchReachable: false,
                availableWorkflows: [],
                errorMessage: BuildClientError.invalidToken.localizedDescription
            )
        } catch let error as BuildClientError {
            return RepositoryDiagnostics(
                repositoryReachable: false,
                branchReachable: false,
                availableWorkflows: [],
                errorMessage: error.localizedDescription
            )
        } catch {
            return RepositoryDiagnostics(
                repositoryReachable: false,
                branchReachable: false,
                availableWorkflows: [],
                errorMessage: error.localizedDescription
            )
        }

        struct ContentEntry: Decodable { let name: String; let type: String }
        do {
            let data = try await send(
                path: "contents/.github/workflows",
                query: [URLQueryItem(name: "ref", value: repository.branch)]
            )
            let files = try decode([ContentEntry].self, from: data)
                .filter { $0.type == "file" }
                .map(\.name)
            return RepositoryDiagnostics(
                repositoryReachable: true,
                branchReachable: true,
                availableWorkflows: Set(files)
            )
        } catch {
            return RepositoryDiagnostics(
                repositoryReachable: true,
                branchReachable: true,
                availableWorkflows: [],
                errorMessage: error.localizedDescription
            )
        }
    }

    /// Lists GitHub repositories the current token can access so users can pick
    /// a repository instead of typing `OWNER/REPO` by hand.
    public func accessibleRepositories() async throws -> [UserRepositorySummary] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/user/repos"
        components.queryItems = [
            URLQueryItem(name: "sort", value: "updated"),
            URLQueryItem(name: "per_page", value: "30"),
        ]
        guard let url = components.url else { throw BuildClientError.invalidResponse }
        let request = authorized(URLRequest(url: url))
        let (data, response) = try await transport.data(for: request, followRedirects: true)
        try check(response, data: data)
        return try decode([UserRepositorySummary].self, from: data)
    }

    /// Checks whether a target GitHub repository already contains a
    /// `JibunKitFeature.json` manifest at the given subdirectory path.
    public func detectRepositoryKind(_ target: BuildRepository, path: String = "") async -> RepositoryKindDetection {
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let suggested = RepositoryKindDetection.suggestFeatureName(
            from: trimmedPath.isEmpty ? target.name : trimmedPath
        )
        let manifestPath = trimmedPath.isEmpty ? "JibunKitFeature.json" : "\(trimmedPath)/JibunKitFeature.json"
        var query: [URLQueryItem] = []
        if !target.branch.isEmpty {
            query.append(URLQueryItem(name: "ref", value: target.branch))
        }
        struct Manifest: Decodable { let id: String? }
        do {
            let data = try await send(
                path: "contents/\(manifestPath)",
                query: query,
                accept: "application/vnd.github.raw+json",
                in: target
            )
            let manifest = try? decode(Manifest.self, from: data)
            return .jibunkitFeature(id: manifest?.id, suggestedName: suggested)
        } catch BuildClientError.notFound {
            // Confirm whether the repository itself is readable; if so, treat it as a standard app repo.
            let dirPath = trimmedPath.isEmpty ? "contents" : "contents/\(trimmedPath)"
            do {
                _ = try await send(path: dirPath, query: query, in: target)
                return .standardApp(suggestedName: suggested)
            } catch {
                return .unknown(suggestedName: suggested)
            }
        } catch {
            return .unknown(suggestedName: suggested)
        }
    }

    /// Fetches curated Features from `docs/catalog.json` on the given repository
    /// (typically upstream JibunKit or the derived host itself).
    public func fetchCatalog(from source: BuildRepository) async throws -> [CatalogFeature] {
        struct CatalogDocument: Decodable { let features: [CatalogFeature] }
        let data: Data
        do {
            data = try await send(
                path: "contents/\(Self.catalogFile)",
                query: [URLQueryItem(name: "ref", value: source.branch)],
                accept: "application/vnd.github.raw+json",
                in: source
            )
        } catch BuildClientError.notFound {
            return []
        }
        return try decode(CatalogDocument.self, from: data).features
    }

    /// Writes the run's IPA to `destination`.
    public func downloadIPA(runID: Int, to destination: URL) async throws {
        let assetURL = try await ipaAssetURL(runID: runID)
        try await downloadFromStorageToFile(authorized(URLRequest(url: assetURL), accept: "application/octet-stream"),
                                            to: destination)
    }

    /// Resolves a short-lived, token-free HTTPS URL for the run's IPA from
    /// GitHub's release asset redirect, suitable for handing to BariStore.
    public func ipaDownloadURL(runID: Int) async throws -> URL {
        let assetURL = try await ipaAssetURL(runID: runID)
        let request = authorized(URLRequest(url: assetURL), accept: "application/octet-stream")
        let (data, response) = try await transport.data(for: request, followRedirects: false)
        if (300..<400).contains(response.statusCode) {
            guard let location = response.value(forHTTPHeaderField: "Location"),
                  let url = URL(string: location),
                  url.scheme?.lowercased() == "https",
                  url.host != nil,
                  url.user == nil, url.password == nil else {
                throw BuildClientError.invalidResponse
            }
            return url
        }
        try check(response, data: data)
        throw BuildClientError.invalidResponse
    }

    private func ipaAssetURL(runID: Int) async throws -> URL {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String; let url: URL }
            let assets: [Asset]
        }
        let release: Release
        do {
            release = try decode(Release.self, from: try await send(path: "releases/tags/build-\(runID)"))
        } catch BuildClientError.notFound {
            throw BuildClientError.missingIPA
        }
        guard let asset = release.assets.first(where: { $0.name == Self.ipaName }) else {
            throw BuildClientError.missingIPA
        }
        return asset.url
    }

    /// The screenshots that the Launch check attached to the run's `launch-RUN_ID`
    /// prerelease, in the order of the report; none when it has no such prerelease.
    public func launchScreenshots(runID: Int) async throws -> [LaunchScreenshot] {
        struct Release: Decodable {
            struct Asset: Decodable, Sendable { let name: String; let url: URL }
            let assets: [Asset]
        }
        let release: Release
        do {
            release = try decode(Release.self, from: try await send(path: "releases/tags/launch-\(runID)"))
        } catch BuildClientError.notFound {
            return []
        }
        let assets = release.assets.filter { $0.name.hasSuffix(".jpg") }
        // スクリーンショットを並列ダウンロードして待機時間を短縮する。
        let screenshots = try await withThrowingTaskGroup(of: LaunchScreenshot.self) { group in
            for asset in assets {
                group.addTask {
                    let data = try await self.downloadFromStorage(self.authorized(URLRequest(url: asset.url), accept: "application/octet-stream"))
                    return LaunchScreenshot(name: String(asset.name.dropLast(4)), data: data)
                }
            }
            var collected: [LaunchScreenshot] = []
            collected.reserveCapacity(assets.count)
            for try await screenshot in group {
                collected.append(screenshot)
            }
            return collected
        }
        // The mini app list first (including appearance/locale variants like `home-dark-ja`), then the mini apps by ID.
        return screenshots.sorted { a, b in
            let aIsHome = a.name == "home" || a.name.hasPrefix("home-")
            let bIsHome = b.name == "home" || b.name.hasPrefix("home-")
            return aIsHome != bIsHome ? aIsHome : a.name < b.name
        }
    }

    /// The Features recorded in the branch's JibunKitImports.json; none when it has no such file.
    public func importedFeatures() async throws -> [ImportedFeature] {
        struct Imports: Decodable {
            struct Entry: Decodable { let repository, ref, commit, path: String }
            let features: [String: Entry]
        }
        let data: Data
        do {
            data = try await send(path: "contents/\(Self.importsFile)", query: [URLQueryItem(name: "ref", value: repository.branch)],
                                  accept: "application/vnd.github.raw+json")
        } catch BuildClientError.notFound {
            return []
        }
        return try decode(Imports.self, from: data).features
            .map { ImportedFeature(name: $0.key, repository: $0.value.repository, ref: $0.value.ref,
                                   commit: $0.value.commit, path: $0.value.path) }
            .sorted { $0.name < $1.name }
    }

    /// What the tool printed in a finished run, read from the logs of its jobs
    /// in order (Migrate App adds the compile check's report). Nil until every
    /// job that ran has a log.
    public func importReport(runID: Int) async throws -> String? {
        struct Jobs: Decodable {
            struct Job: Decodable, Sendable { let id: Int; let conclusion: String? }
            let jobs: [Job]
        }
        let jobs = try decode(Jobs.self, from: try await send(path: "actions/runs/\(runID)/jobs")).jobs
            .filter { $0.conclusion != "skipped" }
        // 複数ジョブのログを並列取得し、元のジョブ順で結合する。
        let indexed = try await withThrowingTaskGroup(of: (Int, String?).self) { group in
            for (index, job) in jobs.enumerated() {
                group.addTask {
                    let url = try self.endpoint(path: "actions/jobs/\(job.id)/logs")
                    let log = try await self.downloadFromStorage(self.authorized(URLRequest(url: url)))
                    return (index, Self.report(fromLog: String(decoding: log, as: UTF8.self)))
                }
            }
            var collected: [(Int, String?)] = []
            collected.reserveCapacity(jobs.count)
            for try await item in group {
                collected.append(item)
            }
            return collected
        }
        let reports = indexed.sorted { $0.0 < $1.0 }.compactMap(\.1)
        return reports.isEmpty ? nil : reports.joined(separator: "\n\n")
    }

    /// The drafts under Modules/ on the branch; none when it has no Modules directory.
    public func drafts() async throws -> [DraftFeature] {
        try await branchModules().drafts
    }

    /// Connected Features and drafts under `Modules/` on the branch in one pass.
    public func branchModules() async throws -> BranchModules {
        struct Entry: Decodable, Sendable { let name: String; let type: String }
        struct Manifest: Decodable, Sendable { let id: String?; let draft: Bool? }
        enum Parsed: Sendable {
            case feature(BuildableFeature)
            case draft(DraftFeature)
        }
        let branch = [URLQueryItem(name: "ref", value: repository.branch)]
        let listing: Data
        do {
            listing = try await send(path: "contents/Modules", query: branch)
        } catch BuildClientError.notFound {
            return BranchModules()
        }
        let directories = try decode([Entry].self, from: listing).filter { $0.type == "dir" }
        // 各モジュールのマニフェストを並列取得して接続済み Feature と下書きを同時に判定する。
        let parsed = try await withThrowingTaskGroup(of: Parsed?.self) { group in
            for entry in directories {
                group.addTask {
                    let manifestData: Data
                    do {
                        manifestData = try await self.send(path: "contents/Modules/\(entry.name)/JibunKitFeature.json", query: branch,
                                                           accept: "application/vnd.github.raw+json")
                    } catch BuildClientError.notFound {
                        return nil
                    }
                    guard let manifest = try? self.decode(Manifest.self, from: manifestData) else { return nil }
                    if manifest.draft == true {
                        return .draft(DraftFeature(name: entry.name))
                    }
                    if let id = manifest.id, !id.isEmpty {
                        return .feature(BuildableFeature(id: id, name: entry.name))
                    }
                    return nil
                }
            }
            var features: [BuildableFeature] = []
            var drafts: [DraftFeature] = []
            for try await item in group {
                switch item {
                case .feature(let feature): features.append(feature)
                case .draft(let draft): drafts.append(draft)
                case nil: break
                }
            }
            return BranchModules(
                features: features.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
                drafts: drafts.sorted { $0.name < $1.name }
            )
        }
        return parsed
    }

    /// The lines between the report markers, without the timestamp GitHub puts before each line.
    static func report(fromLog log: String) -> String? {
        var lines: [Substring]?
        // A Swift Character holds "\r\n" whole, so split on any line break.
        for line in log.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var text = line
            let stamp = text.prefix { $0 != " " }
            if stamp.count >= 20, stamp.first?.isNumber == true, stamp.last == "Z", stamp.contains("T") {
                text = text.dropFirst(stamp.count).drop { $0 == " " }
            }
            if text == Self.reportStart {
                lines = []
            } else if text == Self.reportEnd, let found = lines {
                return found.joined(separator: "\n")
            } else {
                lines?.append(text)
            }
        }
        return lines?.joined(separator: "\n")
    }

    /// The API redirects downloads to storage that must not receive the GitHub token.
    private func downloadFromStorage(_ request: URLRequest) async throws -> Data {
        var (data, response) = try await transport.data(for: request, followRedirects: false)
        if (300..<400).contains(response.statusCode) {
            guard let location = response.value(forHTTPHeaderField: "Location"), let url = URL(string: location) else {
                throw BuildClientError.invalidResponse
            }
            (data, response) = try await transport.data(for: URLRequest(url: url), followRedirects: true)
        }
        try check(response, data: data)
        return data
    }

    /// 大きなファイル（IPA）をメモリに展開せず、リダイレクト先ストレージから直接ファイルへ書き出す。
    private func downloadFromStorageToFile(_ request: URLRequest, to destination: URL) async throws {
        let (data, response) = try await transport.data(for: request, followRedirects: false)
        if (300..<400).contains(response.statusCode) {
            guard let location = response.value(forHTTPHeaderField: "Location"), let url = URL(string: location) else {
                throw BuildClientError.invalidResponse
            }
            try? FileManager.default.removeItem(at: destination)
            let storageResponse = try await transport.download(for: URLRequest(url: url), followRedirects: true, to: destination)
            try check(storageResponse, data: Data())
            let attributes = try? FileManager.default.attributesOfItem(atPath: destination.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            guard size > 0 else {
                try? FileManager.default.removeItem(at: destination)
                throw BuildClientError.missingIPA
            }
            return
        }
        try check(response, data: data)
        guard !data.isEmpty else { throw BuildClientError.missingIPA }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
    }

    private func authorized(_ request: URLRequest, accept: String = "application/vnd.github+json") -> URLRequest {
        var request = request
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    /// `path` under `other`, or under this client's repository.
    private func endpoint(path: String, query: [URLQueryItem] = [], in other: BuildRepository? = nil) throws -> URL {
        let repository = other ?? repository
        var components = URLComponents()
        components.scheme = "https"
        components.host = "api.github.com"
        components.path = "/repos/\(repository.owner)/\(repository.name)/\(path)"
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw BuildClientError.invalidResponse }
        return url
    }

    func send(path: String, method: String = "GET", query: [URLQueryItem] = [], body: Data? = nil,
              accept: String = "application/vnd.github+json", in other: BuildRepository? = nil) async throws -> Data {
        var request = authorized(URLRequest(url: try endpoint(path: path, query: query, in: other)), accept: accept)
        request.httpMethod = method
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await transport.data(for: request, followRedirects: true)
        try check(response, data: data)
        return data
    }

    private func check(_ response: HTTPURLResponse, data: Data) throws {
        let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String ?? ""
        switch response.statusCode {
        case 200..<300: return
        case 401: throw BuildClientError.invalidToken
        case 403: throw BuildClientError.forbidden(message)
        case 404: throw BuildClientError.notFound
        case 422: throw BuildClientError.rejected(message)
        default: throw BuildClientError.server(response.statusCode)
        }
    }

    func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do { return try decoder.decode(type, from: data) } catch { throw BuildClientError.invalidResponse }
    }
}

#if canImport(Darwin)
/// A transport on an ephemeral session, so no cookie, credential or cache is
/// shared with other Features.
public final class URLSessionBuildTransport: NSObject, BuildHTTPTransport, URLSessionTaskDelegate {
    private let session = URLSession(configuration: .ephemeral)

    public override init() {}

    public func data(for request: URLRequest, followRedirects: Bool) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request, delegate: followRedirects ? nil : self)
        guard let response = response as? HTTPURLResponse else { throw BuildClientError.invalidResponse }
        return (data, response)
    }

    public func download(for request: URLRequest, followRedirects: Bool, to destination: URL) async throws -> HTTPURLResponse {
        let (temporary, response) = try await session.download(for: request, delegate: followRedirects ? nil : self)
        defer { try? FileManager.default.removeItem(at: temporary) }
        guard let response = response as? HTTPURLResponse else { throw BuildClientError.invalidResponse }
        if (200..<300).contains(response.statusCode) {
            let fileManager = FileManager.default
            let attributes = try? fileManager.attributesOfItem(atPath: temporary.path)
            let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 {
                try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fileManager.fileExists(atPath: destination.path) {
                    _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
                } else {
                    try fileManager.moveItem(at: temporary, to: destination)
                }
            }
        }
        return response
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest) async -> URLRequest? {
        nil
    }
}
#endif
