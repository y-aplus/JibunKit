import Foundation

/// A build that GitHub still keeps as a `build-RUN_ID` prerelease with an IPA.
/// The workflows keep the five newest, so an older one can disappear.
public struct PublishedBuild: Equatable, Identifiable, Sendable {
    public var run: BuildRun
    public var commit: String
    /// The first line of the commit message; empty when GitHub reports none.
    public var summary: String

    public var id: Int { run.id }
    public var shortCommit: String { String(commit.prefix(7)) }

    public init(run: BuildRun, commit: String, summary: String) {
        self.run = run
        self.commit = commit
        self.summary = summary
    }
}

extension GitHubBuildClient {
    /// The run IDs of the `build-RUN_ID` prereleases that have an IPA, newest
    /// first. Run IDs grow over time, so a larger one is a later build.
    func publishedRunIDs() async throws -> [Int] {
        struct Release: Decodable {
            struct Asset: Decodable { let name: String }
            let tag_name: String
            let prerelease: Bool
            let assets: [Asset]
        }
        let releases = try decode([Release].self, from: try await send(
            path: "releases", query: [URLQueryItem(name: "per_page", value: "30")]))
        return releases.compactMap { release -> Int? in
            guard release.prerelease, release.tag_name.hasPrefix("build-"),
                  release.assets.contains(where: { $0.name == Self.ipaName }) else { return nil }
            return Int(release.tag_name.dropFirst("build-".count))
        }.sorted(by: >)
    }

    /// The published build of `runID`; nil when the run is gone, did not
    /// succeed or built another branch. The prerelease's target is a commit,
    /// so the run says which branch it built.
    func publishedBuild(runID: Int) async throws -> PublishedBuild? {
        struct Details: Decodable {
            struct Commit: Decodable { let message: String? }
            let head_branch: String?
            let head_sha: String?
            let head_commit: Commit?
        }
        let data: Data
        do {
            data = try await send(path: "actions/runs/\(runID)")
        } catch BuildClientError.notFound {
            return nil
        }
        let details = try decode(Details.self, from: data)
        guard details.head_branch == repository.branch else { return nil }
        let run = try decode(BuildRun.self, from: data)
        guard run.succeeded else { return nil }
        let summary = details.head_commit?.message?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return PublishedBuild(run: run, commit: details.head_sha ?? "", summary: summary)
    }

    /// The branch's builds that can still be downloaded, newest first.
    public func publishedBuilds() async throws -> [PublishedBuild] {
        let ids = try await publishedRunIDs()
        return try await withThrowingTaskGroup(of: PublishedBuild?.self) { group in
            for id in ids {
                group.addTask { try await self.publishedBuild(runID: id) }
            }
            var builds: [PublishedBuild] = []
            for try await build in group {
                if let build { builds.append(build) }
            }
            return builds.sorted { $0.id > $1.id }
        }
    }
}
