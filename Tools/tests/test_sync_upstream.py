"""Tests for Tools/sync-upstream.py and .github/workflows/sync-upstream.yml."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
TOOL = ROOT / "Tools/sync-upstream.py"
WORKFLOW = ROOT / ".github/workflows/sync-upstream.yml"

STUB_FEATURE_TOOL = """#!/usr/bin/env python3
import json
from pathlib import Path
import sys

root = Path(__file__).resolve().parents[1]
output = root / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift"

def expected():
    modules_dir = root / "Modules"
    names = []
    if modules_dir.is_dir():
        for child in sorted(modules_dir.iterdir()):
            manifest = child / "JibunKitFeature.json"
            if manifest.is_file():
                data = json.loads(manifest.read_text(encoding="utf-8"))
                names.append(f"{child.name}:{data['id']}")
    return "// generated\\n" + "\\n".join(names) + "\\n"

if sys.argv[1:] == ["sync"]:
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(expected(), encoding="utf-8")
    sys.exit(0)
if sys.argv[1:] == ["sync", "--check"]:
    current = output.read_text(encoding="utf-8") if output.is_file() else ""
    if current != expected():
        print("ModuleFeatures.swift is out of date", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
sys.exit(0)
"""

PASS_SCRIPT = "#!/usr/bin/env python3\nimport sys\nsys.exit(0)\n"
FAIL_SCRIPT = "#!/usr/bin/env python3\nimport sys\nprint('localization mismatch', file=sys.stderr)\nsys.exit(1)\n"


def run_git(cwd: Path, *args: str) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=cwd,
        text=True,
        encoding="utf-8",
        capture_output=True,
        check=True,
    )
    return proc.stdout.strip()


def commit_all(cwd: Path, message: str) -> str:
    run_git(cwd, "add", "-A")
    run_git(cwd, "commit", "-m", message)
    return run_git(cwd, "rev-parse", "HEAD")


def write_file(path: Path, content: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content, encoding="utf-8")


class SyncUpstreamTests(unittest.TestCase):
    def make_repos(self, tmpdir: str) -> tuple[Path, Path, Path]:
        """Create local upstream, bare derived-origin, and derived working copy."""
        base = Path(tmpdir)
        upstream = base / "upstream"
        origin_bare = base / "derived-origin.git"
        derived = base / "derived"

        upstream.mkdir()
        run_git(upstream, "init", "-b", "main")
        run_git(upstream, "config", "user.name", "Test")
        run_git(upstream, "config", "user.email", "test@example.com")

        write_file(upstream / "Sources/JibunKit/App.swift", "// v1\n")
        write_file(upstream / "Modules/Builder/JibunKitFeature.json", '{"id": "builder"}\n')
        write_file(
            upstream / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift",
            "// generated\nBuilder:builder\n",
        )
        write_file(upstream / "Tools/jibunkit-feature.py", STUB_FEATURE_TOOL)
        write_file(upstream / "Tools/check-localization.py", PASS_SCRIPT)
        write_file(upstream / "Tools/check-doc-links.py", PASS_SCRIPT)
        commit_all(upstream, "Initial upstream foundation")

        run_git(base, "init", "--bare", "-b", "main", str(origin_bare))
        run_git(base, "clone", str(upstream), str(derived))
        run_git(derived, "config", "user.name", "Test")
        run_git(derived, "config", "user.email", "test@example.com")
        # Point origin to the separate derived bare repo (no `upstream` remote configured).
        run_git(derived, "remote", "set-url", "origin", str(origin_bare))
        run_git(derived, "push", "-u", "origin", "main")
        return upstream, origin_bare, derived

    def run_sync(self, cwd: Path, *args: str, env: dict[str, str] | None = None) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(TOOL), *args],
            cwd=cwd,
            env=env,
            text=True,
            encoding="utf-8",
            capture_output=True,
        )

    def test_already_up_to_date_exits_zero_without_new_commit(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            before = run_git(derived, "rev-parse", "HEAD")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--json")
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "up_to_date")
            self.assertEqual(data["commits_merged"], 0)
            self.assertFalse(data["workflows_changed"])
            self.assertEqual(data["conflicts"], [])
            self.assertIn("Already up to date", data["report"])
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")

    def test_clean_merge_regenerates_conflicting_module_features(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)

            # Derived host adds its own Feature and updates ModuleFeatures.swift.
            write_file(derived / "Modules/CustomNotes/JibunKitFeature.json", '{"id": "customnotes"}\n')
            write_file(
                derived / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift",
                "// generated\nBuilder:builder\nCustomNotes:customnotes\n",
            )
            commit_all(derived, "Add CustomNotes feature")

            # Upstream adds a new foundation change and updates ModuleFeatures.swift (causes conflict there).
            write_file(upstream / "Sources/JibunKit/App.swift", "// v2\n")
            write_file(upstream / "Modules/Starter/JibunKitFeature.json", '{"id": "starter"}\n')
            write_file(
                upstream / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift",
                "// generated\nBuilder:builder\nStarter:starter\n",
            )
            upstream_sha = commit_all(upstream, "Upstream v2 with Starter")
            derived_before = run_git(derived, "rev-parse", "HEAD")

            # Dry run succeeds cleanly even when ModuleFeatures.swift conflicts, leaving HEAD untouched.
            dry = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--dry-run", "--json")
            self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
            dry_data = json.loads(dry.stdout)
            self.assertEqual(dry_data["status"], "merged")
            self.assertTrue(dry_data["dry_run"])
            self.assertEqual(dry_data["conflicts"], [])
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), derived_before)
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--json")
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "merged")
            self.assertEqual(data["commits_merged"], 1)
            self.assertEqual(data["upstream_sha"], upstream_sha)
            self.assertIsNotNone(data["merged_sha"])
            self.assertFalse(data["workflows_changed"])
            self.assertEqual(data["conflicts"], [])
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")

            # ModuleFeatures.swift was deterministically regenerated with all 3 Features.
            module_features = (derived / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift").read_text(encoding="utf-8")
            self.assertIn("Builder:builder", module_features)
            self.assertIn("CustomNotes:customnotes", module_features)
            self.assertIn("Starter:starter", module_features)

            # Confirm it created a real 2-parent merge commit.
            parents = run_git(derived, "rev-list", "--parents", "-n", "1", "HEAD").split()
            self.assertEqual(len(parents), 3)

    def test_dry_run_detects_workflows_changed_and_leaves_tree_untouched(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            before = run_git(derived, "rev-parse", "HEAD")

            write_file(upstream / "Sources/JibunKit/App.swift", "// v2\n")
            commit_all(upstream, "Update app")
            write_file(upstream / ".github/workflows/ci.yml", "name: CI\n")
            upstream_sha = commit_all(upstream, "Update CI workflow")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--plan", "--json")
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "merged")
            self.assertTrue(data["dry_run"])
            self.assertEqual(data["commits_merged"], 2)
            self.assertEqual(data["upstream_sha"], upstream_sha)
            self.assertIsNone(data["merged_sha"])
            self.assertTrue(data["workflows_changed"])
            self.assertEqual(data["conflicts"], [])

            # HEAD and working tree are completely untouched.
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")
            self.assertFalse((derived / ".github/workflows/ci.yml").exists())

    def test_conflict_aborts_cleanly_and_reports_paths(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)

            write_file(derived / "Sources/JibunKit/App.swift", "// derived local edit\n")
            before = commit_all(derived, "Derived local edit")

            write_file(upstream / "Sources/JibunKit/App.swift", "// upstream conflicting edit\n")
            commit_all(upstream, "Upstream conflicting edit")

            for extra in (["--dry-run", "--json"], ["--json"]):
                with self.subTest(args=extra):
                    proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", *extra)
                    self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
                    data = json.loads(proc.stdout)
                    self.assertEqual(data["status"], "conflict")
                    self.assertEqual(data["conflicts"], ["Sources/JibunKit/App.swift"])
                    self.assertIn("Sources/JibunKit/App.swift", data["report"])
                    self.assertIn("docs/updating.md", data["report"])
                    self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
                    self.assertEqual(run_git(derived, "status", "--porcelain"), "")
                    merge_head = subprocess.run(
                        ["git", "rev-parse", "-q", "--verify", "MERGE_HEAD"],
                        cwd=derived,
                        capture_output=True,
                    )
                    self.assertNotEqual(merge_head.returncode, 0)

    def test_post_merge_check_failure_aborts_cleanly(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            before = run_git(derived, "rev-parse", "HEAD")

            write_file(upstream / "Tools/check-localization.py", FAIL_SCRIPT)
            commit_all(upstream, "Introduce failing localization check")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--json")
            self.assertEqual(proc.returncode, 1, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "check_failed")
            self.assertIn("check-localization.py", data["report"])
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")

    def test_refuses_dirty_working_tree(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            write_file(derived / "Sources/JibunKit/App.swift", "// uncommitted\n")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main")
            self.assertEqual(proc.returncode, 1)
            self.assertIn("uncommitted changes", proc.stderr)

    def test_refuses_when_origin_matches_upstream(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)

            # GitHub slug match.
            run_git(derived, "remote", "set-url", "origin", "https://github.com/y-aplus/JibunKit.git")
            proc = self.run_sync(derived, "--upstream", "y-aplus/JibunKit", "--dry-run")
            self.assertEqual(proc.returncode, 1)
            self.assertIn("derived host", proc.stderr)

            # Local path match refused without --allow-same-repo, allowed with it.
            run_git(derived, "remote", "set-url", "origin", str(upstream))
            refused = self.run_sync(derived, "--upstream", str(upstream), "--dry-run")
            self.assertEqual(refused.returncode, 1)
            self.assertIn("derived host", refused.stderr)

            allowed = self.run_sync(derived, "--upstream", str(upstream), "--dry-run", "--allow-same-repo", "--json")
            self.assertEqual(allowed.returncode, 0, allowed.stdout + allowed.stderr)
            self.assertEqual(json.loads(allowed.stdout)["status"], "up_to_date")

    def test_expect_sha_locks_merge_and_push_updates_origin(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, origin_bare, derived = self.make_repos(tmp)

            write_file(upstream / "Sources/JibunKit/App.swift", "// v2\n")
            sha_v2 = commit_all(upstream, "Upstream v2")
            write_file(upstream / "Sources/JibunKit/App.swift", "// v3\n")
            commit_all(upstream, "Upstream v3")

            proc = self.run_sync(
                derived,
                "--upstream", str(upstream),
                "--ref", "main",
                "--expect-sha", sha_v2,
                "--push",
                "--json",
            )
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "merged")
            self.assertEqual(data["upstream_sha"], sha_v2)
            self.assertEqual(data["commits_merged"], 1)
            self.assertEqual((derived / "Sources/JibunKit/App.swift").read_text(encoding="utf-8"), "// v2\n")
            self.assertEqual(run_git(origin_bare, "rev-parse", "refs/heads/main"), data["merged_sha"])

    def test_no_commit_leaves_merge_staged(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            before = run_git(derived, "rev-parse", "HEAD")

            write_file(upstream / "Sources/JibunKit/App.swift", "// v2\n")
            commit_all(upstream, "Upstream v2")

            proc = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--no-commit", "--json")
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            data = json.loads(proc.stdout)
            self.assertEqual(data["status"], "merged")
            self.assertIsNone(data["merged_sha"])
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
            self.assertIn("Sources/JibunKit/App.swift", run_git(derived, "diff", "--cached", "--name-only"))

    def test_succeeds_without_git_identity_configured_and_respects_existing_identity(self):
        with tempfile.TemporaryDirectory() as tmp:
            upstream, _, derived = self.make_repos(tmp)
            write_file(upstream / "Sources/JibunKit/App.swift", "// v2\n")
            commit_all(upstream, "Upstream v2")

            # Remove repo-level identity and scrub global/system/env identity just like a clean GitHub runner.
            run_git(derived, "config", "--unset", "user.name")
            run_git(derived, "config", "--unset", "user.email")
            empty_home = Path(tmp) / "empty-home"
            empty_home.mkdir()
            clean_env = {
                key: value
                for key, value in os.environ.items()
                if key not in {
                    "GIT_AUTHOR_NAME",
                    "GIT_AUTHOR_EMAIL",
                    "GIT_COMMITTER_NAME",
                    "GIT_COMMITTER_EMAIL",
                    "EMAIL",
                    "GIT_CONFIG_PARAMETERS",
                    "GIT_CONFIG_COUNT",
                }
            }
            clean_env["HOME"] = str(empty_home)
            clean_env["GIT_CONFIG_NOSYSTEM"] = "1"
            clean_env["GIT_CONFIG_GLOBAL"] = "/dev/null"

            before = run_git(derived, "rev-parse", "HEAD")
            dry = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--dry-run", "--json", env=clean_env)
            self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
            dry_data = json.loads(dry.stdout)
            self.assertEqual(dry_data["status"], "merged")
            self.assertTrue(dry_data["dry_run"])
            self.assertEqual(run_git(derived, "rev-parse", "HEAD"), before)
            self.assertEqual(run_git(derived, "status", "--porcelain"), "")

            merged = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--json", env=clean_env)
            self.assertEqual(merged.returncode, 0, merged.stdout + merged.stderr)
            merged_data = json.loads(merged.stdout)
            self.assertEqual(merged_data["status"], "merged")
            self.assertIsNotNone(merged_data["merged_sha"])
            ident = run_git(derived, "log", "-1", "--format=%cn|%ce")
            self.assertEqual(ident, "github-actions[bot]|41898283+github-actions[bot]@users.noreply.github.com")
            # Must not mutate repository or global git config.
            local_name = subprocess.run(
                ["git", "config", "--local", "--get", "user.name"],
                cwd=derived,
                env=clean_env,
                text=True,
                capture_output=True,
            )
            self.assertNotEqual(local_name.returncode, 0)

            # When user.name and user.email ARE configured, preserve them on the merge commit.
            run_git(derived, "config", "user.name", "Custom Owner")
            run_git(derived, "config", "user.email", "owner@example.com")
            write_file(upstream / "Sources/JibunKit/App.swift", "// v3\n")
            commit_all(upstream, "Upstream v3")

            merged_custom = self.run_sync(derived, "--upstream", str(upstream), "--ref", "main", "--json", env=clean_env)
            self.assertEqual(merged_custom.returncode, 0, merged_custom.stdout + merged_custom.stderr)
            custom_ident = run_git(derived, "log", "-1", "--format=%cn|%ce")
            self.assertEqual(custom_ident, "Custom Owner|owner@example.com")

    def test_sync_upstream_workflow_structure(self):
        text = WORKFLOW.read_text(encoding="utf-8")
        self.assertIn("name: Sync Upstream", text)
        self.assertIn("group: import-feature-${{ github.ref }}", text)
        self.assertIn("upstream_ref:", text)
        self.assertIn("verify_mode:", text)
        self.assertIn("options: [compile, launch, fast]", text)
        self.assertIn("JIBUNKIT_WORKFLOW_TOKEN", text)
        self.assertIn("=== JibunKit import report ===", text)
        self.assertIn("=== end of report ===", text)


if __name__ == "__main__":
    unittest.main()
