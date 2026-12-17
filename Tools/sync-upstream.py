#!/usr/bin/env python3
"""Fetch and merge upstream JibunKit changes into a derived host repository.

  python3 Tools/sync-upstream.py [--dry-run] [--push]

Fetches upstream directly without requiring a pre-configured `upstream` Git
remote, performs a trial or real merge, regenerates
`Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift` via
`Tools/jibunkit-feature.py sync`, and runs fast repository checks.

Standard library only. Intended for derived host repositories, not upstream
JibunKit itself.
"""
import argparse
from dataclasses import asdict, dataclass
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

DEFAULT_UPSTREAM = "y-aplus/JibunKit"
DEFAULT_REF = "main"
DEFAULT_GIT_USER_NAME = "github-actions[bot]"
DEFAULT_GIT_USER_EMAIL = "41898283+github-actions[bot]@users.noreply.github.com"
MODULE_FEATURES_PATH = "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift"
DERIVED_OWNED_EXACT = {
    "Tuist/ProjectDescriptionHelpers/EnabledFeatureBuildRequirements.swift",
    "JibunKitImports.json",
    MODULE_FEATURES_PATH,
}
DERIVED_OWNED_PREFIXES = ("Modules/", "docs-local/")
GITHUB_SLUG_RE = re.compile(r"^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$")
GITHUB_URL_RE = re.compile(
    r"^(?:https?://(?:[^@/]+@)?github\.com/|git@github\.com:|ssh://git@github\.com/)"
    r"([^/]+)/([^/]+?)(?:\.git)?/?$"
)
SHA_RE = re.compile(r"^[0-9a-fA-F]{40}$")


class SyncFailure(Exception):
    pass


@dataclass
class SyncResult:
    status: str
    commits_merged: int
    upstream_sha: str | None
    merged_sha: str | None
    workflows_changed: bool
    conflicts: list[str]
    report: str
    dry_run: bool = False

    def to_dict(self) -> dict:
        return asdict(self)


def run_cmd(command: list[str], cwd: Path, check: bool = True) -> subprocess.CompletedProcess:
    result = subprocess.run(
        command,
        cwd=cwd,
        text=True,
        encoding="utf-8",
        errors="replace",
        capture_output=True,
    )
    if check and result.returncode != 0:
        detail = (result.stderr or result.stdout or "").strip()
        raise SyncFailure(f"`{' '.join(command)}` failed{': ' + detail if detail else ''}")
    return result


def git(cwd: Path, *args: str, check: bool = True) -> subprocess.CompletedProcess:
    return run_cmd(["git", *args], cwd=cwd, check=check)


def git_identity_args(repo_root: Path) -> list[str]:
    """Return per-command `-c user.*=...` overrides only when Git identity is unset."""
    args: list[str] = []
    name_proc = git(repo_root, "config", "--get", "user.name", check=False)
    if name_proc.returncode != 0 or not name_proc.stdout.strip():
        args.extend(["-c", f"user.name={DEFAULT_GIT_USER_NAME}"])
    email_proc = git(repo_root, "config", "--get", "user.email", check=False)
    if email_proc.returncode != 0 or not email_proc.stdout.strip():
        args.extend(["-c", f"user.email={DEFAULT_GIT_USER_EMAIL}"])
    return args


def find_repo_root(start: Path | None = None) -> Path:
    base = (start or Path.cwd()).resolve()
    probe = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        cwd=base,
        text=True,
        encoding="utf-8",
        errors="replace",
        capture_output=True,
    )
    if probe.returncode == 0 and probe.stdout.strip():
        return Path(probe.stdout.strip()).resolve()
    return Path(__file__).resolve().parents[1]


def parse_github_slug(value: str) -> str | None:
    text = value.strip()
    if not text:
        return None
    if GITHUB_SLUG_RE.fullmatch(text):
        return text
    match = GITHUB_URL_RE.match(text)
    if match:
        return f"{match.group(1)}/{match.group(2)}"
    return None


def resolve_upstream(value: str, repo_root: Path) -> tuple[str, str, str | None]:
    """Return (fetch_url, display_label, github_slug_or_none)."""
    text = (value or "").strip() or DEFAULT_UPSTREAM
    if text.startswith("file://"):
        return text, text, None
    local_candidate = Path(text)
    if not local_candidate.is_absolute():
        relative_candidate = (repo_root / local_candidate)
        if local_candidate.exists():
            return str(local_candidate.resolve()), text, None
        if relative_candidate.exists():
            return str(relative_candidate.resolve()), text, None
    elif local_candidate.exists():
        return str(local_candidate.resolve()), text, None
    if text.startswith(("/", "./", "../")):
        raise SyncFailure(f"Upstream path does not exist: {text}")
    if GITHUB_SLUG_RE.fullmatch(text):
        return f"https://github.com/{text}.git", text, text
    slug = parse_github_slug(text)
    return text, slug or text, slug


def check_clean_working_tree(repo_root: Path) -> None:
    merge_head = git(repo_root, "rev-parse", "-q", "--verify", "MERGE_HEAD", check=False)
    if merge_head.returncode == 0:
        raise SyncFailure("A Git merge is already in progress. Finish or abort it before syncing upstream.")
    status = git(repo_root, "status", "--porcelain").stdout
    changed = [line for line in status.splitlines() if line.strip()]
    if changed:
        raise SyncFailure(
            "Working tree has uncommitted changes. Commit or stash them before syncing upstream:\n  "
            + "\n  ".join(changed)
        )


def check_not_same_repo(repo_root: Path, fetch_url: str, upstream_slug: str | None, allow_same_repo: bool) -> None:
    if allow_same_repo:
        return
    origin = git(repo_root, "remote", "get-url", "origin", check=False)
    if origin.returncode != 0:
        return
    origin_url = origin.stdout.strip()
    if not origin_url:
        return
    origin_slug = parse_github_slug(origin_url)
    if upstream_slug and origin_slug and upstream_slug.lower() == origin_slug.lower():
        raise SyncFailure(
            f"origin ({origin_slug}) points to the same repository as upstream ({upstream_slug}). "
            "Tools/sync-upstream.py is for derived host repositories, not upstream itself "
            "(pass --allow-same-repo only for testing)."
        )
    origin_path = Path(origin_url)
    upstream_path = Path(fetch_url)
    if origin_path.exists() and upstream_path.exists():
        if origin_path.resolve() == upstream_path.resolve():
            raise SyncFailure(
                "origin points to the same local repository as upstream. "
                "Tools/sync-upstream.py is for derived host repositories, not upstream itself "
                "(pass --allow-same-repo only for testing)."
            )


def fetch_upstream(repo_root: Path, fetch_url: str, ref: str, expect_sha: str | None = None) -> str:
    """Fetch upstream into the local object database and return the target commit SHA."""
    if expect_sha:
        if not SHA_RE.fullmatch(expect_sha):
            raise SyncFailure(f"Invalid --expect-sha value: {expect_sha}")
        direct = git(repo_root, "fetch", "--no-tags", fetch_url, expect_sha, check=False)
        if direct.returncode == 0:
            fetched_sha = git(repo_root, "rev-parse", "FETCH_HEAD").stdout.strip()
            if fetched_sha.lower() != expect_sha.lower():
                raise SyncFailure(f"Fetched commit {fetched_sha} does not match expected {expect_sha}.")
            return fetched_sha
        # Fallback for remotes that forbid direct SHA fetch: fetch the ref and verify the SHA is reachable.
        by_ref = git(repo_root, "fetch", "--no-tags", fetch_url, ref, check=False)
        if by_ref.returncode != 0:
            detail = (direct.stderr or by_ref.stderr or "").strip()
            raise SyncFailure(f"Could not fetch {ref} ({expect_sha}) from {fetch_url}: {detail}")
        verify = git(repo_root, "cat-file", "-e", f"{expect_sha}^{{commit}}", check=False)
        if verify.returncode != 0:
            raise SyncFailure(f"Upstream ref {ref} does not contain expected commit {expect_sha}.")
        return expect_sha.lower()

    fetched = git(repo_root, "fetch", "--no-tags", fetch_url, ref, check=False)
    if fetched.returncode != 0:
        detail = (fetched.stderr or fetched.stdout or "").strip()
        raise SyncFailure(f"Could not fetch {ref} from {fetch_url}: {detail}")
    return git(repo_root, "rev-parse", "FETCH_HEAD").stdout.strip()


def abort_merge(repo_root: Path, had_module_features: bool) -> None:
    identity_args = git_identity_args(repo_root)
    merge_head = git(repo_root, "rev-parse", "-q", "--verify", "MERGE_HEAD", check=False)
    if merge_head.returncode == 0:
        aborted = git(repo_root, *identity_args, "merge", "--abort", check=False)
        if aborted.returncode != 0:
            git(repo_root, *identity_args, "reset", "--merge", check=False)
    else:
        git(repo_root, *identity_args, "reset", "--merge", check=False)
    if not had_module_features:
        generated = repo_root / MODULE_FEATURES_PATH
        if generated.exists():
            generated.unlink()


def detect_incoming_workflows(repo_root: Path, target_sha: str) -> bool:
    merge_base = git(repo_root, "merge-base", "HEAD", target_sha, check=False)
    if merge_base.returncode == 0 and merge_base.stdout.strip():
        base = merge_base.stdout.strip()
        changed = git(repo_root, "diff", "--name-only", base, target_sha).stdout.splitlines()
    else:
        changed = git(repo_root, "ls-tree", "-r", "--name-only", target_sha).stdout.splitlines()
    return any(path.startswith(".github/workflows/") for path in changed)


def is_derived_owned(path: str) -> bool:
    return path in DERIVED_OWNED_EXACT or path.startswith(DERIVED_OWNED_PREFIXES)


def format_conflict_report(
    display_upstream: str,
    display_ref: str,
    short_sha: str,
    commits_merged: int,
    conflicts: list[str],
    fetch_target: str,
) -> str:
    host_files = [path for path in conflicts if is_derived_owned(path)]
    foundation_files = [path for path in conflicts if not is_derived_owned(path)]
    lines = [
        f"Merge conflict while syncing {display_upstream}@{display_ref} ({short_sha}, {commits_merged} commit(s)).",
        "Aborted the merge and left the working tree clean.",
    ]
    if foundation_files:
        lines.append("")
        lines.append("Foundation-owned files with conflicts (upstream owns these; keep local edits narrow):")
        for path in foundation_files:
            lines.append(f"  - {path}")
    if host_files:
        lines.append("")
        lines.append("Derived-host / Feature files with conflicts (preserve your host settings and Features):")
        for path in host_files:
            lines.append(f"  - {path}")
    lines.extend([
        "",
        "Resolve locally by running:",
        f"  git fetch {fetch_target} {display_ref}",
        "  git merge FETCH_HEAD",
        "  python3 Tools/jibunkit-feature.py sync",
        "See docs/updating.md for conflict resolution and verification guidance.",
    ])
    return "\n".join(lines)


def run_post_merge_checks(repo_root: Path) -> tuple[bool, str]:
    """Regenerate ModuleFeatures.swift and run fast repository checks.

    Returns (ok, diagnostic_or_empty).
    """
    feature_tool = repo_root / "Tools/jibunkit-feature.py"
    if feature_tool.is_file():
        sync_proc = run_cmd([sys.executable, "Tools/jibunkit-feature.py", "sync"], cwd=repo_root, check=False)
        if sync_proc.returncode != 0:
            output = (sync_proc.stdout + "\n" + sync_proc.stderr).strip()
            return False, f"`python3 Tools/jibunkit-feature.py sync` failed:\n{output}"
        if (repo_root / MODULE_FEATURES_PATH).is_file():
            git(repo_root, "add", MODULE_FEATURES_PATH)

        check_sync = run_cmd(
            [sys.executable, "Tools/jibunkit-feature.py", "sync", "--check"], cwd=repo_root, check=False
        )
        if check_sync.returncode != 0:
            output = (check_sync.stdout + "\n" + check_sync.stderr).strip()
            return False, f"`python3 Tools/jibunkit-feature.py sync --check` failed:\n{output}"

    for script in ("Tools/check-localization.py", "Tools/check-doc-links.py"):
        if (repo_root / script).is_file():
            proc = run_cmd([sys.executable, script], cwd=repo_root, check=False)
            if proc.returncode != 0:
                output = (proc.stdout + "\n" + proc.stderr).strip()
                return False, f"`python3 {script}` failed:\n{output}"

    return True, ""


def push_to_origin(repo_root: Path, branch: str) -> None:
    origin_url = git(repo_root, "remote", "get-url", "origin").stdout.strip()
    use_gh_credential = (
        origin_url.startswith("https://github.com/")
        and shutil.which("gh") is not None
        and os.environ.get("GITHUB_ACTIONS") != "true"
    )
    cmd = ["git"]
    if use_gh_credential:
        cmd.extend([
            "-c", "credential.https://github.com.helper=",
            "-c", "credential.https://github.com.helper=!gh auth git-credential",
        ])
    cmd.extend(["push", "origin", f"HEAD:refs/heads/{branch}"])
    push = run_cmd(cmd, cwd=repo_root, check=False)
    if push.returncode != 0:
        stderr = (push.stderr or push.stdout or "").strip()
        if "`workflow` scope" in stderr or "workflows" in stderr and "refusing to allow" in stderr:
            raise SyncFailure(
                "The push changes a file under .github/workflows/, which requires workflow permission.\n"
                "From a computer with GitHub CLI: run `gh auth refresh -h github.com -s workflow` and retry.\n"
                "From GitHub Actions: save a fine-grained token with Contents (Read and write) and "
                "Workflows (Read and write) as repository secret `JIBUNKIT_WORKFLOW_TOKEN`."
            )
        raise SyncFailure(f"git push origin HEAD:refs/heads/{branch} failed: {stderr}")


def sync_upstream(
    repo_root: Path,
    upstream: str = DEFAULT_UPSTREAM,
    ref: str = DEFAULT_REF,
    dry_run: bool = False,
    no_commit: bool = False,
    push: bool = False,
    branch: str | None = None,
    allow_same_repo: bool = False,
    expect_sha: str | None = None,
    ref_label: str | None = None,
) -> SyncResult:
    if push and (dry_run or no_commit):
        raise SyncFailure("--push cannot be combined with --dry-run/--plan or --no-commit.")

    check_clean_working_tree(repo_root)
    fetch_url, display_upstream, upstream_slug = resolve_upstream(upstream, repo_root)
    check_not_same_repo(repo_root, fetch_url, upstream_slug, allow_same_repo=allow_same_repo)

    current_branch = git(repo_root, "rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
    target_branch = branch or (None if current_branch == "HEAD" else current_branch)
    if push and not target_branch:
        raise SyncFailure("Check out a branch or pass --branch before using --push on a detached HEAD.")

    display_ref = (ref_label or ref).strip() or DEFAULT_REF
    upstream_sha = fetch_upstream(repo_root, fetch_url, ref, expect_sha=expect_sha)
    short_sha = upstream_sha[:7]
    head_sha = git(repo_root, "rev-parse", "HEAD").stdout.strip()

    is_ancestor = git(repo_root, "merge-base", "--is-ancestor", upstream_sha, "HEAD", check=False)
    if is_ancestor.returncode == 0:
        report = f"Already up to date with {display_upstream}@{display_ref} ({short_sha})."
        return SyncResult(
            status="up_to_date",
            commits_merged=0,
            upstream_sha=upstream_sha,
            merged_sha=head_sha,
            workflows_changed=False,
            conflicts=[],
            report=report,
            dry_run=dry_run,
        )

    commits_merged = int(git(repo_root, "rev-list", "--count", f"HEAD..{upstream_sha}").stdout.strip())
    workflows_changed = detect_incoming_workflows(repo_root, upstream_sha)
    had_module_features = git(repo_root, "cat-file", "-e", f"HEAD:{MODULE_FEATURES_PATH}", check=False).returncode == 0

    identity_args = git_identity_args(repo_root)
    merge = git(repo_root, *identity_args, "merge", "--no-commit", "--no-ff", upstream_sha, check=False)
    conflicts = sorted(
        line.strip()
        for line in git(repo_root, "diff", "--name-only", "--diff-filter=U").stdout.splitlines()
        if line.strip()
    )
    resolved_module_features = False

    if conflicts == [MODULE_FEATURES_PATH] and (repo_root / "Tools/jibunkit-feature.py").is_file():
        regen = run_cmd([sys.executable, "Tools/jibunkit-feature.py", "sync"], cwd=repo_root, check=False)
        if regen.returncode == 0:
            git(repo_root, "add", MODULE_FEATURES_PATH)
            conflicts = sorted(
                line.strip()
                for line in git(repo_root, "diff", "--name-only", "--diff-filter=U").stdout.splitlines()
                if line.strip()
            )
            resolved_module_features = not conflicts
        else:
            abort_merge(repo_root, had_module_features)
            detail = (regen.stdout + "\n" + regen.stderr).strip()
            report = (
                f"Failed to regenerate {MODULE_FEATURES_PATH} while resolving merge conflict:\n{detail}\n"
                "Aborted the merge and left the working tree clean."
            )
            return SyncResult(
                status="check_failed",
                commits_merged=commits_merged,
                upstream_sha=upstream_sha,
                merged_sha=None,
                workflows_changed=workflows_changed,
                conflicts=[],
                report=report,
                dry_run=dry_run,
            )

    if conflicts:
        abort_merge(repo_root, had_module_features)
        report = format_conflict_report(
            display_upstream=display_upstream,
            display_ref=display_ref,
            short_sha=short_sha,
            commits_merged=commits_merged,
            conflicts=conflicts,
            fetch_target=fetch_url,
        )
        return SyncResult(
            status="conflict",
            commits_merged=commits_merged,
            upstream_sha=upstream_sha,
            merged_sha=None,
            workflows_changed=workflows_changed,
            conflicts=conflicts,
            report=report,
            dry_run=dry_run,
        )

    if merge.returncode != 0 and not resolved_module_features:
        abort_merge(repo_root, had_module_features)
        detail = (merge.stderr or merge.stdout or "").strip()
        raise SyncFailure(f"git merge failed: {detail}")

    staged_files = git(repo_root, "diff", "--cached", "--name-only").stdout.splitlines()
    workflows_changed = workflows_changed or any(path.startswith(".github/workflows/") for path in staged_files)

    checks_ok, check_error = run_post_merge_checks(repo_root)
    if not checks_ok:
        abort_merge(repo_root, had_module_features)
        report = (
            f"Post-merge checks failed while syncing {display_upstream}@{display_ref} ({short_sha}).\n"
            f"{check_error}\n"
            "Aborted the merge and left the working tree clean."
        )
        return SyncResult(
            status="check_failed",
            commits_merged=commits_merged,
            upstream_sha=upstream_sha,
            merged_sha=None,
            workflows_changed=workflows_changed,
            conflicts=[],
            report=report,
            dry_run=dry_run,
        )

    if dry_run:
        abort_merge(repo_root, had_module_features)
        lines = [
            f"Dry run: {commits_merged} upstream commit(s) from {display_upstream}@{display_ref} ({short_sha}) can be merged cleanly.",
        ]
        if workflows_changed:
            lines.append("Incoming commits modify files under .github/workflows/.")
        lines.append("No changes were committed.")
        return SyncResult(
            status="merged",
            commits_merged=commits_merged,
            upstream_sha=upstream_sha,
            merged_sha=None,
            workflows_changed=workflows_changed,
            conflicts=[],
            report="\n".join(lines),
            dry_run=True,
        )

    if no_commit:
        lines = [
            f"Merged {commits_merged} upstream commit(s) from {display_upstream}@{display_ref} ({short_sha}) without committing (--no-commit).",
            "Review the staged changes and run `git commit` when ready.",
        ]
        if workflows_changed:
            lines.append("Incoming commits modify files under .github/workflows/.")
        return SyncResult(
            status="merged",
            commits_merged=commits_merged,
            upstream_sha=upstream_sha,
            merged_sha=None,
            workflows_changed=workflows_changed,
            conflicts=[],
            report="\n".join(lines),
            dry_run=False,
        )

    commit_message = f"Merge upstream {display_upstream}@{display_ref} ({short_sha})"
    git(repo_root, *identity_args, "commit", "--no-edit", "-m", commit_message)
    merged_sha = git(repo_root, "rev-parse", "HEAD").stdout.strip()

    if push:
        assert target_branch is not None
        push_to_origin(repo_root, target_branch)

    branch_label = target_branch or "HEAD"
    lines = [
        f"Merged {commits_merged} upstream commit(s) from {display_upstream}@{display_ref} ({short_sha}) "
        f"into {branch_label} ({merged_sha[:7]}).",
    ]
    if push:
        lines.append(f"Pushed {target_branch} to origin.")
    if workflows_changed:
        lines.append("Incoming commits updated files under .github/workflows/.")
    return SyncResult(
        status="merged",
        commits_merged=commits_merged,
        upstream_sha=upstream_sha,
        merged_sha=merged_sha,
        workflows_changed=workflows_changed,
        conflicts=[],
        report="\n".join(lines),
        dry_run=False,
    )


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "--upstream",
        default=DEFAULT_UPSTREAM,
        help=f"Upstream OWNER/REPO, Git URL or local path (default: {DEFAULT_UPSTREAM})",
    )
    parser.add_argument(
        "--ref",
        default=DEFAULT_REF,
        help=f"Upstream branch, tag or commit SHA (default: {DEFAULT_REF})",
    )
    parser.add_argument(
        "--dry-run",
        "--plan",
        dest="dry_run",
        action="store_true",
        help="Run a trial merge and checks without modifying HEAD or the working tree",
    )
    parser.add_argument(
        "--no-commit",
        action="store_true",
        help="Merge and run checks, leaving the merge staged without committing",
    )
    parser.add_argument(
        "--push",
        action="store_true",
        help="Push the merged commit to origin",
    )
    parser.add_argument(
        "--branch",
        help="Target branch name for --push (default: current branch)",
    )
    parser.add_argument(
        "--allow-same-repo",
        action="store_true",
        help="Allow running when origin matches upstream (for testing only)",
    )
    parser.add_argument(
        "--expect-sha",
        help="Lock the merge to a specific 40-character upstream commit SHA",
    )
    parser.add_argument(
        "--ref-label",
        help="Human-readable upstream ref label for reports and commit messages",
    )
    parser.add_argument(
        "--json",
        dest="as_json",
        action="store_true",
        help="Output a structured JSON summary",
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    repo_root = find_repo_root()
    try:
        result = sync_upstream(
            repo_root=repo_root,
            upstream=args.upstream,
            ref=args.ref,
            dry_run=args.dry_run,
            no_commit=args.no_commit,
            push=args.push,
            branch=args.branch,
            allow_same_repo=args.allow_same_repo,
            expect_sha=args.expect_sha,
            ref_label=args.ref_label,
        )
    except SyncFailure as error:
        if args.as_json:
            payload = {
                "status": "check_failed",
                "commits_merged": 0,
                "upstream_sha": None,
                "merged_sha": None,
                "workflows_changed": False,
                "conflicts": [],
                "report": str(error),
                "dry_run": args.dry_run,
            }
            print(json.dumps(payload, indent=2))
        else:
            print(f"error: {error}", file=sys.stderr)
        return 1

    if args.as_json:
        print(json.dumps(result.to_dict(), indent=2))
    else:
        print(result.report)

    return 0 if result.status in {"up_to_date", "merged"} else 1


if __name__ == "__main__":
    sys.exit(main())
