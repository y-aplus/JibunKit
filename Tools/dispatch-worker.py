#!/usr/bin/env python3
"""Headless Antigravity worker dispatcher and zero-token GitHub Issue queue checker.

Examples:
  python3 Tools/dispatch-worker.py --check-queue --repo y-aplus/JibunKit
  python3 Tools/dispatch-worker.py --auto-next --repo y-aplus/JibunKit --dry-run
  python3 Tools/dispatch-worker.py --run --worktree-name fix-24 --brief-file brief.md
"""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_MODEL = "gemini-4-neon-high"
DEFAULT_LABEL = "auto:ready"
IN_PROGRESS_LABEL = "auto:in-progress"
DEFAULT_WORKTREE_ROOT = Path.home() / ".cache" / "jibunkit-worktrees"


class DispatchError(Exception):
    pass


def parse_repo(url):
    """Return OWNER/REPO for a GitHub remote URL."""
    match = re.match(
        r"^(?:https://(?:[^@/]+@)?github\.com/|git@github\.com:|ssh://git@github\.com/)"
        r"([^/]+)/([^/]+?)(?:\.git)?/?$",
        url.strip(),
    )
    if not match:
        raise DispatchError(f"origin is not a GitHub repository: {url.strip()}")
    return f"{match.group(1)}/{match.group(2)}"


def resolve_repo(explicit_repo=None, repo_root=ROOT):
    if explicit_repo:
        return explicit_repo
    result = subprocess.run(
        ["git", "-C", str(repo_root), "remote", "get-url", "origin"],
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    if result.returncode != 0:
        raise DispatchError(f"Could not read origin remote: {result.stderr.strip()}")
    return parse_repo(result.stdout)


def check_queue(repo, label=DEFAULT_LABEL):
    """Query open GitHub issues with `label` without invoking any LLM."""
    if shutil.which("gh") is None:
        raise DispatchError("GitHub CLI `gh` is not installed.")
    cmd = [
        "gh", "issue", "list",
        "--repo", repo,
        "--state", "open",
        "--label", label,
        "--json", "number,title,labels,url",
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise DispatchError(f"`gh issue list` failed: {(result.stderr or result.stdout).strip()}")
    try:
        issues = json.loads(result.stdout or "[]")
    except ValueError as error:
        raise DispatchError(f"Invalid JSON from `gh issue list`: {error}") from error
    issues = sorted(issues, key=lambda item: int(item.get("number", 0)))
    return {
        "count": len(issues),
        "label": label,
        "repo": repo,
        "issues": issues,
    }


def fetch_issue_details(repo, number):
    cmd = [
        "gh", "issue", "view", str(number),
        "--repo", repo,
        "--json", "number,title,body,comments,url",
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise DispatchError(f"`gh issue view {number}` failed: {(result.stderr or result.stdout).strip()}")
    return json.loads(result.stdout)


def claim_issue(repo, number, ready_label=DEFAULT_LABEL, in_progress_label=IN_PROGRESS_LABEL):
    cmd = [
        "gh", "issue", "edit", str(number),
        "--repo", repo,
        "--remove-label", ready_label,
        "--add-label", in_progress_label,
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise DispatchError(f"`gh issue edit {number}` failed: {(result.stderr or result.stdout).strip()}")
    return cmd


def build_agy_command(prompt, model=DEFAULT_MODEL, schema_file=None):
    """Construct the headless `agy` CLI invocation with `--print=<prompt>` attached via `=`."""
    cmd = [
        "agy",
        "--model", model,
        "--dangerously-skip-permissions",
        "--output-format", "json",
    ]
    if schema_file:
        cmd.extend(["--json-schema", str(schema_file)])
    cmd.append(f"--print={prompt}")
    return cmd


def build_issue_prompt(issue, repo, worktree_path, branch):
    """Build a self-contained worker prompt referencing the jibunkit-auto-wave skill."""
    number = issue["number"]
    title = issue.get("title", "")
    url = issue.get("url", f"https://github.com/{repo}/issues/{number}")
    body = (issue.get("body") or "").strip() or "(empty issue body)"
    comments = issue.get("comments") or []
    comment_lines = []
    for comment in comments:
        author = (comment.get("author") or {}).get("login") or "unknown"
        text = (comment.get("body") or "").strip()
        if text:
            comment_lines.append(f"- @{author}: {text}")
    comments_block = "\n".join(comment_lines) if comment_lines else "(no comments)"
    return (
        f"# Autonomous Wave Execution — {repo}#{number}\n\n"
        f"You are running inside isolated git worktree `{worktree_path}` on branch `{branch}`.\n"
        f"First read and follow `.agents/skills/jibunkit-auto-wave/SKILL.md`, `CONTRIBUTING.md`, "
        f"`docs/compatibility.md`, and `docs/ci-boundaries.md`.\n\n"
        f"## Issue Details\n"
        f"- Number: #{number}\n"
        f"- Title: {title}\n"
        f"- URL: {url}\n\n"
        f"### Description\n{body}\n\n"
        f"### Comments\n{comments_block}\n\n"
        f"## Completion Requirements\n"
        f"- Complete triage, implementation, tests, doc/ledger/CHANGELOG sync, self-review, "
        f"and local/cloud verification per `.agents/skills/jibunkit-auto-wave/SKILL.md`.\n"
        f"- Transition #{number} from `{IN_PROGRESS_LABEL}` to `device:pending` (or `auto:blocked` "
        f"if a compatibility/signing decision or 3-failure boundary is reached).\n"
    )


def plan_worktree(worktree_name, worktree_root=DEFAULT_WORKTREE_ROOT, base_ref="main", branch=None, repo_root=ROOT):
    root_path = Path(worktree_root).expanduser()
    wt_path = root_path / worktree_name
    branch_name = branch or f"auto/{worktree_name}"
    git_cmd = [
        "git", "-C", str(repo_root),
        "worktree", "add", "-b", branch_name, str(wt_path), base_ref,
    ]
    return wt_path, branch_name, git_cmd


def ensure_worktree(worktree_name, worktree_root=DEFAULT_WORKTREE_ROOT, base_ref="main", branch=None, repo_root=ROOT):
    wt_path, branch_name, git_cmd = plan_worktree(worktree_name, worktree_root, base_ref, branch, repo_root)
    wt_path.parent.mkdir(parents=True, exist_ok=True)
    if wt_path.exists():
        return wt_path, branch_name, None
    # Check whether branch already exists.
    check_branch = subprocess.run(
        ["git", "-C", str(repo_root), "show-ref", "--verify", "--quiet", f"refs/heads/{branch_name}"],
        capture_output=True,
    )
    if check_branch.returncode == 0:
        git_cmd = ["git", "-C", str(repo_root), "worktree", "add", str(wt_path), branch_name]
    result = subprocess.run(git_cmd, capture_output=True, text=True, encoding="utf-8")
    if result.returncode != 0:
        raise DispatchError(f"Failed to create worktree `{wt_path}`: {(result.stderr or result.stdout).strip()}")
    return wt_path, branch_name, git_cmd


def cleanup_worktree_if_safe(wt_path, branch_name, base_ref="main", repo_root=ROOT):
    """Remove worktree and local branch only if clean and merged into base_ref."""
    if not Path(wt_path).exists():
        return {"cleaned": False, "reason": "worktree does not exist"}
    status = subprocess.run(
        ["git", "-C", str(wt_path), "status", "--porcelain"],
        capture_output=True, text=True, encoding="utf-8",
    )
    if status.returncode != 0 or status.stdout.strip():
        return {"cleaned": False, "reason": "worktree has uncommitted changes"}
    merged = subprocess.run(
        ["git", "-C", str(repo_root), "merge-base", "--is-ancestor", branch_name, base_ref],
        capture_output=True,
    )
    if merged.returncode != 0:
        return {"cleaned": False, "reason": f"branch {branch_name} is not merged into {base_ref}"}
    remove = subprocess.run(
        ["git", "-C", str(repo_root), "worktree", "remove", str(wt_path)],
        capture_output=True, text=True, encoding="utf-8",
    )
    if remove.returncode != 0:
        return {"cleaned": False, "reason": (remove.stderr or remove.stdout).strip()}
    subprocess.run(
        ["git", "-C", str(repo_root), "branch", "-d", branch_name],
        capture_output=True, text=True, encoding="utf-8",
    )
    return {"cleaned": True, "reason": f"removed clean merged worktree {wt_path}"}


def write_run_log(worktree_root, run_id, record):
    logs_dir = Path(worktree_root).expanduser() / "logs"
    logs_dir.mkdir(parents=True, exist_ok=True)
    log_path = logs_dir / f"{run_id}.json"
    log_path.write_text(json.dumps(record, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    return log_path


def run_worker(
    prompt,
    worktree_name,
    model=DEFAULT_MODEL,
    worktree_root=DEFAULT_WORKTREE_ROOT,
    base_ref="main",
    branch=None,
    schema_file=None,
    cleanup=False,
    dry_run=False,
    repo_root=ROOT,
    extra_metadata=None,
    before_launch=None,
):
    wt_path, branch_name, planned_git_cmd = plan_worktree(
        worktree_name, worktree_root=worktree_root, base_ref=base_ref, branch=branch, repo_root=repo_root
    )
    agy_cmd = build_agy_command(prompt, model=model, schema_file=schema_file)
    if dry_run:
        plan = {
            "status": "dry-run",
            "model": model,
            "worktree_path": str(wt_path),
            "branch": branch_name,
            "base_ref": base_ref,
            "git_worktree_command": planned_git_cmd,
            "agy_command": agy_cmd,
            "cleanup_worktree": cleanup,
        }
        if extra_metadata:
            plan.update(extra_metadata)
        return plan

    if shutil.which("agy") is None:
        raise DispatchError("Antigravity CLI `agy` is not installed or not in PATH.")
    wt_path, branch_name, actual_git_cmd = ensure_worktree(
        worktree_name, worktree_root=worktree_root, base_ref=base_ref, branch=branch, repo_root=repo_root
    )
    # Side effects that only make sense once the worker can start, such as
    # claiming an issue, run here: a missing `agy` or a worktree that cannot be
    # created must not leave the issue claimed by a worker that never ran.
    if before_launch is not None:
        before_launch()
    started_at = datetime.now(timezone.utc)
    run_id = f"{started_at.strftime('%Y%m%d-%H%M%S')}-{worktree_name}"
    result = subprocess.run(
        agy_cmd,
        cwd=str(wt_path),
        capture_output=True,
        text=True,
        encoding="utf-8",
    )
    finished_at = datetime.now(timezone.utc)
    cleanup_result = None
    if cleanup and result.returncode == 0:
        cleanup_result = cleanup_worktree_if_safe(wt_path, branch_name, base_ref=base_ref, repo_root=repo_root)

    parsed_output = None
    if result.stdout.strip():
        try:
            parsed_output = json.loads(result.stdout)
        except ValueError:
            parsed_output = None

    record = {
        "run_id": run_id,
        "status": "completed" if result.returncode == 0 else "failed",
        "returncode": result.returncode,
        "model": model,
        "worktree_path": str(wt_path),
        "branch": branch_name,
        "base_ref": base_ref,
        "started_at": started_at.isoformat(),
        "finished_at": finished_at.isoformat(),
        "git_worktree_command": actual_git_cmd,
        "agy_command": agy_cmd[:-1] + ["--print=<redacted-in-summary>"],
        "cleanup": cleanup_result,
        "stdout_parsed": parsed_output,
        "stderr": result.stderr.strip(),
    }
    if extra_metadata:
        record.update(extra_metadata)
    log_path = write_run_log(worktree_root, run_id, record)
    record["log_file"] = str(log_path)
    return record


def auto_next(
    repo,
    label=DEFAULT_LABEL,
    model=DEFAULT_MODEL,
    worktree_root=DEFAULT_WORKTREE_ROOT,
    base_ref="main",
    schema_file=None,
    cleanup=False,
    dry_run=False,
    repo_root=ROOT,
):
    queue = check_queue(repo, label=label)
    if queue["count"] == 0:
        return {
            "status": "noop",
            "reason": f"no {label} issues",
            "repo": repo,
            "label": label,
        }
    issue_summary = queue["issues"][0]
    number = issue_summary["number"]
    worktree_name = f"issue-{number}"
    branch_name = f"auto/issue-{number}"
    wt_path, branch_name, _ = plan_worktree(
        worktree_name, worktree_root=worktree_root, base_ref=base_ref, branch=branch_name, repo_root=repo_root
    )
    issue_details = fetch_issue_details(repo, number)
    prompt = build_issue_prompt(issue_details, repo, wt_path, branch_name)
    claim_cmd = [
        "gh", "issue", "edit", str(number),
        "--repo", repo,
        "--remove-label", label,
        "--add-label", IN_PROGRESS_LABEL,
    ]
    def claim():
        claim_issue(repo, number, ready_label=label, in_progress_label=IN_PROGRESS_LABEL)

    return run_worker(
        prompt=prompt,
        worktree_name=worktree_name,
        model=model,
        worktree_root=worktree_root,
        base_ref=base_ref,
        branch=branch_name,
        schema_file=schema_file,
        cleanup=cleanup,
        dry_run=dry_run,
        repo_root=repo_root,
        extra_metadata={
            "repo": repo,
            "issue_number": number,
            "issue_title": issue_details.get("title", ""),
            "claim_command": claim_cmd,
        },
        before_launch=claim,
    )


def build_parser():
    parser = argparse.ArgumentParser(
        description=__doc__,
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--check-queue", action="store_true",
                      help="Check open GitHub issues for --label and output JSON (zero LLM cost)")
    mode.add_argument("--run", action="store_true",
                      help="Run a headless Antigravity worker in an isolated git worktree")
    mode.add_argument("--auto-next", action="store_true",
                      help="Claim the oldest ready issue and run a headless worker (noop if empty)")

    parser.add_argument("--repo", help="GitHub OWNER/REPO (default: resolved from origin remote)")
    parser.add_argument("--label", default=DEFAULT_LABEL,
                        help=f"GitHub issue label to query (default: {DEFAULT_LABEL})")
    parser.add_argument("--model", default=DEFAULT_MODEL,
                        help=f"Antigravity model name (default: {DEFAULT_MODEL})")
    parser.add_argument("--worktree-name", help="Directory name under --worktree-root (for --run)")
    parser.add_argument("--worktree-root", type=Path, default=DEFAULT_WORKTREE_ROOT,
                        help=f"Root directory for worktrees and logs (default: {DEFAULT_WORKTREE_ROOT})")
    parser.add_argument("--base-ref", default="main", help="Git base ref for new worktrees (default: main)")
    parser.add_argument("--branch", help="Optional explicit branch name for --run")
    prompt_group = parser.add_mutually_exclusive_group()
    prompt_group.add_argument("--brief-file", type=Path, help="Path to a Markdown/text brief file (for --run)")
    prompt_group.add_argument("--prompt", help="Inline prompt string (for --run)")
    parser.add_argument("--schema-file", type=Path, help="Optional JSON schema file passed to agy --json-schema")
    parser.add_argument("--cleanup-worktree", action="store_true",
                        help="Remove worktree after successful run when clean and merged into --base-ref")
    parser.add_argument("--dry-run", action="store_true",
                        help="Print planned git/gh/agy commands as JSON without executing them")
    return parser


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.check_queue:
            repo = resolve_repo(args.repo)
            result = check_queue(repo, label=args.label)
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return 0

        if args.auto_next:
            repo = resolve_repo(args.repo)
            result = auto_next(
                repo=repo,
                label=args.label,
                model=args.model,
                worktree_root=args.worktree_root,
                base_ref=args.base_ref,
                schema_file=args.schema_file,
                cleanup=args.cleanup_worktree,
                dry_run=args.dry_run,
            )
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return 0 if result.get("status") in {"noop", "dry-run", "completed"} else 1

        if args.run:
            if args.brief_file:
                prompt = args.brief_file.read_text(encoding="utf-8")
            elif args.prompt:
                prompt = args.prompt
            else:
                parser.error("--run requires --brief-file or --prompt")
            worktree_name = args.worktree_name or (
                "wave-" + datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S")
            )
            result = run_worker(
                prompt=prompt,
                worktree_name=worktree_name,
                model=args.model,
                worktree_root=args.worktree_root,
                base_ref=args.base_ref,
                branch=args.branch,
                schema_file=args.schema_file,
                cleanup=args.cleanup_worktree,
                dry_run=args.dry_run,
            )
            print(json.dumps(result, ensure_ascii=False, indent=2))
            return 0 if result.get("status") in {"dry-run", "completed"} else 1
    except (DispatchError, OSError) as error:
        print(json.dumps({"status": "error", "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
