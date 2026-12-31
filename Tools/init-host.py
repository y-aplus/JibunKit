#!/usr/bin/env python3
"""Create and configure a private derived JibunKit host in one command.

Usage:
  python3 Tools/init-host.py --repo OWNER/my-jibunkit
  python3 Tools/init-host.py --repo OWNER/my-jibunkit --dir ../my-jibunkit --build
  python3 Tools/init-host.py --repo OWNER/my-jibunkit --dry-run

Automates the Day-0 setup steps from docs/build.md:
1. Verifies Git and GitHub CLI (`gh`) sign-in.
2. Creates a private GitHub repository (unless `--existing` is passed).
3. Clones upstream JibunKit, configures `upstream` and `origin`, pushes `main`,
   and sets `gh repo set-default`.
4. Optionally triggers the first `quick-ipa.yml` build and prints the direct
   Builder token creation URL so you can finish setup on iPhone without extra CLI steps.
"""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
import urllib.parse

UPSTREAM_URL = "https://github.com/y-aplus/JibunKit.git"
REPO_SLUG_RE = re.compile(r"^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$")


class InitHostError(RuntimeError):
    pass


def validate_repo_slug(slug: str) -> tuple[str, str]:
    cleaned = slug.strip()
    for prefix in ("https://github.com/", "http://github.com/", "github.com/"):
        if cleaned.startswith(prefix):
            cleaned = cleaned[len(prefix):]
    if cleaned.endswith(".git"):
        cleaned = cleaned[:-4]
    if not REPO_SLUG_RE.fullmatch(cleaned):
        raise InitHostError(f"Expected OWNER/REPO for --repo, got: {slug!r}")
    owner, name = cleaned.split("/", 1)
    return owner, name


def builder_token_url(slug: str) -> str:
    owner, _ = validate_repo_slug(slug)
    params = urllib.parse.urlencode({
        "name": "JibunKit Build",
        "description": f"Starts the Build IPA (quick) workflow of {slug} from JibunKit",
        "target_name": owner,
        "expires_in": "90",
        "actions": "write",
        "contents": "read",
    })
    return f"https://github.com/settings/personal-access-tokens/new?{params}"


def plan_commands(
    repo_slug: str,
    target_dir: Path,
    upstream_url: str = UPSTREAM_URL,
    branch: str = "main",
    public: bool = False,
    existing: bool = False,
    trigger_build: bool = False,
) -> list[tuple[str, list[str], Path | None]]:
    validate_repo_slug(repo_slug)
    visibility = "--public" if public else "--private"
    origin_url = f"https://github.com/{repo_slug}.git"
    steps: list[tuple[str, list[str], Path | None]] = []
    if not existing:
        steps.append((
            f"Create GitHub repository {repo_slug}",
            ["gh", "repo", "create", repo_slug, visibility, "--description", "Personal JibunKit derived host"],
            None,
        ))
    steps.extend([
        (
            f"Clone upstream into {target_dir}",
            ["git", "clone", "--branch", branch, upstream_url, str(target_dir)],
            None,
        ),
        (
            "Rename origin remote to upstream",
            ["git", "remote", "rename", "origin", "upstream"],
            target_dir,
        ),
        (
            f"Add origin remote {origin_url}",
            ["git", "remote", "add", "origin", origin_url],
            target_dir,
        ),
        (
            f"Push {branch} to origin",
            ["git", "push", "-u", "origin", branch],
            target_dir,
        ),
        (
            f"Set default gh repository to {repo_slug}",
            ["gh", "repo", "set-default", repo_slug],
            target_dir,
        ),
    ])
    if trigger_build:
        steps.append((
            "Start first Build IPA (quick) workflow",
            ["gh", "workflow", "run", "quick-ipa.yml", "--repo", repo_slug, "--ref", branch, "-f", "publish=true"],
            target_dir,
        ))
    return steps


def check_prerequisites() -> None:
    for tool in ("git", "gh"):
        if shutil.which(tool) is None:
            raise InitHostError(f"Required tool not found in PATH: {tool}")
    auth = subprocess.run(["gh", "auth", "status"], capture_output=True, text=True)
    if auth.returncode != 0:
        raise InitHostError("GitHub CLI is not signed in. Run `gh auth login` first.")


def run_steps(steps: list[tuple[str, list[str], Path | None]], dry_run: bool = False) -> None:
    for label, cmd, cwd in steps:
        where = f" (in {cwd})" if cwd else ""
        print(f"-> {label}{where}")
        print(f"   $ {' '.join(cmd)}")
        if dry_run:
            continue
        result = subprocess.run(cmd, cwd=cwd)
        if result.returncode != 0:
            raise InitHostError(f"Step failed ({result.returncode}): {' '.join(cmd)}")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--repo", help="Derived repository as OWNER/REPO (prompted interactively if omitted)")
    parser.add_argument("--dir", type=Path, help="Local directory to clone into (default: ./<REPO>)")
    parser.add_argument("--upstream", default=UPSTREAM_URL, help=f"Upstream Git URL (default: {UPSTREAM_URL})")
    parser.add_argument("--branch", default="main", help="Branch to push (default: main)")
    parser.add_argument("--public", action="store_true", help="Create a public repo instead of private")
    parser.add_argument("--existing", action="store_true", help="Use an already-created empty GitHub repository")
    parser.add_argument("--build", action="store_true", help="Trigger the first Build IPA (quick) workflow immediately")
    parser.add_argument("--dry-run", action="store_true", help="Print the planned commands without running them")
    args = parser.parse_args(argv)

    try:
        repo_input = args.repo
        if not repo_input:
            if not sys.stdin.isatty():
                raise InitHostError("Pass --repo OWNER/REPO when running non-interactively.")
            repo_input = input("Derived repository (OWNER/REPO): ").strip()
        owner, name = validate_repo_slug(repo_input)
        repo_slug = f"{owner}/{name}"
        target_dir = (args.dir or Path.cwd() / name).resolve()
        if not args.dry_run and target_dir.exists():
            raise InitHostError(f"Target directory already exists: {target_dir}")
        if not args.dry_run:
            check_prerequisites()

        steps = plan_commands(
            repo_slug=repo_slug,
            target_dir=target_dir,
            upstream_url=args.upstream,
            branch=args.branch,
            public=args.public,
            existing=args.existing,
            trigger_build=args.build,
        )
        run_steps(steps, dry_run=args.dry_run)

        print("\nNext steps:")
        print(f"  1. Local checkout: cd {target_dir}")
        print(f"  2. Create Builder token on GitHub (select ONLY {repo_slug}):")
        print(f"     {builder_token_url(repo_slug)}")
        if not args.build:
            print("  3. Build your first IPA: python3 Tools/build-ipa.py")
        else:
            print(f"  3. Watch your first build: https://github.com/{repo_slug}/actions/workflows/quick-ipa.yml")
        print("  4. Install the IPA with BariStore or SideStore, open Build, and paste your repository & token.")
        return 0
    except InitHostError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
