import Foundation

/// Fine-grained step progress of a running GitHub Actions workflow run.
public struct WorkflowStepProgress: Equatable, Sendable {
    public let jobName: String
    public let currentStepName: String?
    public let completedSteps: Int
    public let totalSteps: Int

    public init(jobName: String, currentStepName: String?, completedSteps: Int, totalSteps: Int) {
        self.jobName = jobName
        self.currentStepName = currentStepName
        self.completedSteps = completedSteps
        self.totalSteps = totalSteps
    }

    public var fractionCompleted: Double {
        guard totalSteps > 0 else { return 0 }
        return min(max(Double(completedSteps) / Double(totalSteps), 0), 1)
    }
}

/// Connection and workflow readiness checks for the configured derived host.
public struct RepositoryDiagnostics: Equatable, Sendable {
    public let repositoryReachable: Bool
    public let branchReachable: Bool
    public let availableWorkflows: Set<String>
    public let errorMessage: String?

    public init(
        repositoryReachable: Bool,
        branchReachable: Bool,
        availableWorkflows: Set<String>,
        errorMessage: String? = nil
    ) {
        self.repositoryReachable = repositoryReachable
        self.branchReachable = branchReachable
        self.availableWorkflows = availableWorkflows
        self.errorMessage = errorMessage
    }

    public var hasQuickBuild: Bool { availableWorkflows.contains(GitHubBuildClient.workflow) }
    public var hasImport: Bool { availableWorkflows.contains(GitHubBuildClient.importWorkflow) }
    public var hasMigrate: Bool { availableWorkflows.contains(GitHubBuildClient.migrateWorkflow) }
    public var hasLaunchCheck: Bool { availableWorkflows.contains(GitHubBuildClient.launchWorkflow) }
    public var hasSyncUpstream: Bool { availableWorkflows.contains(GitHubBuildClient.syncUpstreamWorkflow) }
    public var hasNewFeature: Bool { availableWorkflows.contains(GitHubBuildClient.newFeatureWorkflow) }

    public var isReadyForBuilds: Bool {
        repositoryReachable && branchReachable && hasQuickBuild
    }
}

/// Summary of a GitHub repository accessible to the configured token.
public struct UserRepositorySummary: Codable, Equatable, Identifiable, Sendable {
    public let fullName: String
    public let defaultBranch: String
    public let isPrivate: Bool
    public let summary: String?

    public var id: String { fullName }

    enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case defaultBranch = "default_branch"
        case isPrivate = "private"
        case summary = "description"
    }

    public init(fullName: String, defaultBranch: String, isPrivate: Bool, summary: String? = nil) {
        self.fullName = fullName
        self.defaultBranch = defaultBranch
        self.isPrivate = isPrivate
        self.summary = summary
    }
}

/// A curated mini-app entry from `docs/catalog.json` that users can browse and
/// import directly from Builder without typing repository URLs.
public struct CatalogFeature: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let summary: String
    public let repository: String
    public let path: String
    public let ref: String
    public let tags: [String]

    public init(
        id: String,
        name: String,
        summary: String,
        repository: String,
        path: String = "",
        ref: String = "",
        tags: [String] = []
    ) {
        self.id = id
        self.name = name
        self.summary = summary
        self.repository = repository
        self.path = path
        self.ref = ref
        self.tags = tags
    }
}

/// Lightweight client-side inspection of a repository before dispatching a workflow.
public enum RepositoryKindDetection: Equatable, Sendable {
    case jibunkitFeature(id: String?, suggestedName: String)
    case standardApp(suggestedName: String)
    case unknown(suggestedName: String)

    public var suggestedName: String {
        switch self {
        case .jibunkitFeature(_, let name), .standardApp(let name), .unknown(let name):
            return name
        }
    }

    /// Converts a repository name or subdirectory path into a valid UpperCamelCase
    /// Swift Feature name suitable for `Modules/<Name>`.
    public static func suggestFeatureName(from repositoryOrPath: String) -> String {
        let trimmed = repositoryOrPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastComponent = trimmed
            .split(separator: "/")
            .last
            .map(String.init)?
            .replacingOccurrences(of: ".git", with: "") ?? ""
        let parts = lastComponent.split { !$0.isLetter && !$0.isNumber }
        let camel = parts.map { part -> String in
            guard let first = part.first else { return "" }
            return first.uppercased() + part.dropFirst()
        }.joined()
        guard let first = camel.first, first.isLetter else {
            return camel.isEmpty ? "" : "App\(camel)"
        }
        return camel
    }
}

/// Template choices for scaffolding a new mini app directly from Builder GUI.
public enum NewFeatureTemplate: String, CaseIterable, Identifiable, Sendable {
    case blank
    case swiftdata
    case api

    public var id: String { rawValue }
}

/// Structured presentation of a workflow report printed between the JibunKit
/// report markers, so users see scannable cards instead of raw terminal logs.
public struct ParsedImportReport: Equatable, Sendable {
    public enum Severity: Equatable, Sendable {
        case success
        case warning
        case error
        case info
    }

    public struct Highlight: Equatable, Identifiable, Sendable {
        public let id: Int
        public let severity: Severity
        public let text: String

        public init(id: Int, severity: Severity, text: String) {
            self.id = id
            self.severity = severity
            self.text = text
        }
    }

    public let headline: String
    public let severity: Severity
    public let highlights: [Highlight]
    public let rawText: String

    public init(headline: String, severity: Severity, highlights: [Highlight], rawText: String) {
        self.headline = headline
        self.severity = severity
        self.highlights = highlights
        self.rawText = rawText
    }

    public static func parse(_ raw: String) -> ParsedImportReport {
        let lines = raw
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            return ParsedImportReport(headline: "", severity: .info, highlights: [], rawText: raw)
        }

        var highlights: [Highlight] = []
        var hasError = false
        var hasWarning = false
        var hasSuccess = false

        for (index, line) in lines.enumerated() {
            let lower = line.lowercased()
            let sev: Severity
            if lower.contains("error:") || lower.contains("crashed") || lower.contains("hung")
                || lower.contains("conflict") || lower.contains("failed") || lower.contains("not supported") {
                sev = .error
                hasError = true
            } else if lower.contains("warning:") || lower.contains("manual") || lower.contains("check finding")
                || lower.contains("remaining") || lower.contains("paid membership") || lower.contains("not copied") {
                sev = .warning
                hasWarning = true
            } else if lower.hasPrefix("ok ") || lower.contains(": ok") || lower.hasPrefix("verdict: ready")
                || lower.contains("merged cleanly") || lower.contains("connected") || lower.contains("created modules/") {
                sev = .success
                hasSuccess = true
            } else {
                sev = .info
            }
            if index == 0 || sev != .info || highlights.count < 8 {
                highlights.append(Highlight(id: index, severity: sev, text: line))
            }
            if highlights.count >= 12 { break }
        }

        let overall: Severity = hasError ? .error : (hasWarning ? .warning : (hasSuccess ? .success : .info))
        let headline = lines.first(where: { $0.lowercased().hasPrefix("verdict:") }) ?? lines[0]
        return ParsedImportReport(headline: headline, severity: overall, highlights: highlights, rawText: raw)
    }

    /// Formats the workflow report into a ready-to-paste prompt for coding AI
    /// agents (Claude Code, Codex, Cursor, Antigravity) to diagnose and fix.
    public static func aiFixPrompt(operationTitle: String, repository: String, rawReport: String) -> String {
        """
        I ran "\(operationTitle)" in JibunKit Builder for repository \(repository).
        Please inspect the report below, explain what needs to be fixed, and make the required changes following AGENTS.md (keep edits inside Modules/<Name>/ and run `python3 Tools/jibunkit-feature.py sync --check` and `python3 Tools/jibunkit-feature.py check`).

        Report:
        ```
        \(rawReport)
        ```
        """
    }
}
