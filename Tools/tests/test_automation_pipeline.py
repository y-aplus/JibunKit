import importlib.util
import io
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]


def _load_module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


gate = _load_module("pre_command_gate", ROOT / ".agents/hooks/pre_command_gate.py")
dispatcher = _load_module("dispatch_worker", ROOT / "Tools/dispatch-worker.py")


class RoadmapSchemaTests(unittest.TestCase):
    def test_roadmap_json_structure_and_milestones(self):
        roadmap_path = ROOT / "docs/delivery/roadmap.json"
        data = json.loads(roadmap_path.read_text(encoding="utf-8"))
        self.assertEqual(data["schema"], 1)
        self.assertEqual(data["status_document"], "docs/status.md")
        self.assertEqual(data["v1_plan"], "docs/delivery/plan.json")
        self.assertEqual(set(data["evidence_kinds"]), {"unit", "simulator", "inspection", "device"})
        self.assertEqual(list(data["milestones"].keys()), ["1.3.0", "1.4.0", "1.5.0", "1.6.0", "2.0.0"])

        units_by_id = {}
        criterion_ids = set()
        for unit in data["units"]:
            uid = unit["id"]
            self.assertNotIn(uid, units_by_id, f"duplicate unit {uid}")
            units_by_id[uid] = unit
            self.assertIn(unit["milestone"], data["milestones"])
            self.assertTrue(unit["title"].strip())
            self.assertTrue(unit["summary"].strip())
            self.assertTrue(unit["criteria"], f"{uid} missing criteria")
            for criterion in unit["criteria"]:
                cid = criterion["id"]
                self.assertTrue(cid.startswith(uid + "."), f"{cid} does not match {uid}")
                self.assertNotIn(cid, criterion_ids, f"duplicate criterion {cid}")
                criterion_ids.add(cid)
                self.assertTrue(criterion["kinds"])
                self.assertLessEqual(set(criterion["kinds"]), {"unit", "simulator", "inspection", "device"})

        assigned = set()
        for version, milestone in data["milestones"].items():
            self.assertTrue(milestone["title"].strip())
            self.assertTrue(milestone["units"])
            for uid in milestone["units"]:
                self.assertIn(uid, units_by_id)
                self.assertEqual(units_by_id[uid]["milestone"], version)
                assigned.add(uid)
        self.assertEqual(assigned, set(units_by_id.keys()))

        issues_13 = {issue for uid in data["milestones"]["1.3.0"]["units"] for issue in units_by_id[uid]["issues"]}
        self.assertTrue({19, 20, 24} <= issues_13)
        self.assertTrue(data["milestones"]["1.3.0"].get("device_batch_checklist"))

    def test_skills_frontmatter_present(self):
        for skill_name in ("jibunkit-auto-wave", "jibunkit-device-closeout"):
            path = ROOT / ".agents/skills" / skill_name / "SKILL.md"
            text = path.read_text(encoding="utf-8")
            self.assertTrue(text.startswith("---\n"), f"{path} missing YAML frontmatter")
            self.assertIn(f"name: {skill_name}\n", text)
            self.assertIn("description:", text)


class PreCommandGateTests(unittest.TestCase):
    def _make_fake_repo(self, tmpdir, failing=None):
        failing = set(failing or ())
        root = Path(tmpdir)
        tools = root / "Tools"
        tools.mkdir(parents=True, exist_ok=True)
        scripts = {
            "check-doc-links.py": "0 broken link(s)",
            "check-localization.py": "localization ok",
            "jibunkit-feature.py": "sync ok",
        }
        for name, ok_msg in scripts.items():
            if name in failing:
                body = f"import sys\nprint('{name} failed', file=sys.stderr)\nsys.exit(1)\n"
            else:
                body = f"print('{ok_msg}')\n"
            (tools / name).write_text(body, encoding="utf-8")
        return root

    def _run_hook(self, raw_stdin):
        proc = subprocess.run(
            [sys.executable, str(ROOT / ".agents/hooks/pre_command_gate.py")],
            input=raw_stdin,
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_hooks_json_format(self):
        hooks_path = ROOT / ".agents/hooks.json"
        data = json.loads(hooks_path.read_text(encoding="utf-8"))
        self.assertIn("jibunkit-pre-push-gate", data)
        pre_tool = data["jibunkit-pre-push-gate"]["PreToolUse"]
        self.assertEqual(len(pre_tool), 1)
        self.assertEqual(pre_tool[0]["matcher"], "run_command")
        handler = pre_tool[0]["hooks"][0]
        self.assertEqual(handler["type"], "command")
        self.assertEqual(handler["command"], "python3 ./hooks/pre_command_gate.py")
        self.assertEqual(handler["timeout"], 25)
        self.assertTrue((ROOT / ".agents/hooks/pre_command_gate.py").is_file())

    def test_allows_normal_and_temp_delete_and_compile_check(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_repo(tmp, failing={"check-doc-links.py"})
            for cmd in (
                "git status",
                "python3 Tools/compile-check.py",
                "git push origin --delete compile-check/20261213-123456-abcdef0",
                "git push origin -d temp-branch",
                "git push origin :refs/heads/compile-check/20261213-123456-abcdef0",
            ):
                payload = {
                    "cwd": str(repo),
                    "toolCall": {"name": "run_command", "args": {"CommandLine": cmd}},
                }
                self.assertEqual(self._run_hook(json.dumps(payload)), {"decision": "allow"}, cmd)

    def test_allows_push_and_build_ipa_when_checks_pass(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_repo(tmp)
            for cmd in ("git push origin main", "python3 Tools/build-ipa.py --exclude counter"):
                payload = {
                    "cwd": str(repo),
                    "toolCall": {"name": "run_command", "args": {"CommandLine": cmd}},
                }
                self.assertEqual(self._run_hook(json.dumps(payload)), {"decision": "allow"}, cmd)

    def test_denies_push_and_build_ipa_when_check_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_fake_repo(tmp, failing={"check-localization.py"})
            for cmd in ("git push origin main", "python3 Tools/build-ipa.py"):
                payload = {
                    "cwd": str(repo),
                    "toolCall": {"name": "run_command", "args": {"CommandLine": cmd}},
                }
                result = self._run_hook(json.dumps(payload))
                self.assertEqual(result["decision"], "deny", cmd)
                self.assertIn("check-localization.py", result["reason"])

    def test_fails_open_on_invalid_stdin_or_non_repo_cwd(self):
        self.assertEqual(self._run_hook("{not valid json"), {})
        with tempfile.TemporaryDirectory() as tmp:
            payload = {
                "cwd": tmp,
                "toolCall": {"name": "run_command", "args": {"CommandLine": "git push origin main"}},
            }
            self.assertEqual(self._run_hook(json.dumps(payload)), {})


class DispatchWorkerTests(unittest.TestCase):
    def test_build_agy_command_attaches_print_and_defaults_model(self):
        cmd = dispatcher.build_agy_command("Do work", schema_file=Path("/tmp/schema.json"))
        self.assertEqual(cmd[:6], [
            "agy",
            "--model", "gemini-4-neon-high",
            "--dangerously-skip-permissions",
            "--output-format", "json",
        ])
        self.assertIn("--json-schema", cmd)
        self.assertEqual(cmd[-1], "--print=Do work")
        self.assertNotIn("--print", cmd)

    def test_check_queue_parses_and_sorts_issues(self):
        fake_stdout = json.dumps([
            {"number": 24, "title": "BLE crash", "labels": [{"name": "auto:ready"}], "url": "https://example/24"},
            {"number": 19, "title": "Builder notice", "labels": [{"name": "auto:ready"}], "url": "https://example/19"},
        ])
        fake_proc = subprocess.CompletedProcess(["gh"], 0, stdout=fake_stdout, stderr="")
        with patch.object(dispatcher.shutil, "which", return_value="/usr/bin/gh"), \
             patch.object(dispatcher.subprocess, "run", return_value=fake_proc) as mock_run:
            result = dispatcher.check_queue("y-aplus/JibunKit", label="auto:ready")
        self.assertEqual(result["count"], 2)
        self.assertEqual(result["label"], "auto:ready")
        self.assertEqual([item["number"] for item in result["issues"]], [19, 24])
        mock_run.assert_called_once()

    def test_auto_next_empty_queue_is_zero_token_noop(self):
        empty_queue = {"count": 0, "label": "auto:ready", "repo": "y-aplus/JibunKit", "issues": []}
        with patch.object(dispatcher, "check_queue", return_value=empty_queue), \
             patch.object(dispatcher, "run_worker") as mock_run_worker, \
             patch.object(dispatcher, "claim_issue") as mock_claim:
            result = dispatcher.auto_next("y-aplus/JibunKit")
        self.assertEqual(result["status"], "noop")
        self.assertEqual(result["reason"], "no auto:ready issues")
        mock_run_worker.assert_not_called()
        mock_claim.assert_not_called()

    def test_auto_next_dry_run_selects_oldest_issue_and_skips_mutation(self):
        queue = {
            "count": 2,
            "label": "auto:ready",
            "repo": "y-aplus/JibunKit",
            "issues": [
                {"number": 20, "title": "Location", "labels": [], "url": "https://example/20"},
                {"number": 24, "title": "BLE", "labels": [], "url": "https://example/24"},
            ],
        }
        details = {
            "number": 20,
            "title": "Location",
            "url": "https://example/20",
            "body": "Need requestLocation",
            "comments": [{"author": {"login": "owner"}, "body": "Approved"}],
        }
        with patch.object(dispatcher, "check_queue", return_value=queue), \
             patch.object(dispatcher, "fetch_issue_details", return_value=details), \
             patch.object(dispatcher, "claim_issue") as mock_claim:
            result = dispatcher.auto_next("y-aplus/JibunKit", dry_run=True)
        self.assertEqual(result["status"], "dry-run")
        self.assertEqual(result["issue_number"], 20)
        self.assertEqual(result["model"], "gemini-4-neon-high")
        self.assertTrue(result["agy_command"][-1].startswith("--print="))
        self.assertIn(".agents/skills/jibunkit-auto-wave/SKILL.md", result["agy_command"][-1])
        self.assertIn("Need requestLocation", result["agy_command"][-1])
        mock_claim.assert_not_called()

    QUEUE = {
        "count": 1,
        "label": "auto:ready",
        "repo": "y-aplus/JibunKit",
        "issues": [{"number": 20, "title": "Location", "labels": [], "url": "https://example/20"}],
    }
    DETAILS = {"number": 20, "title": "Location", "url": "https://example/20", "body": "Fix it", "comments": []}

    def _auto_next(self, worktree_root, **patches):
        with patch.object(dispatcher, "check_queue", return_value=self.QUEUE), \
             patch.object(dispatcher, "fetch_issue_details", return_value=self.DETAILS):
            return dispatcher.auto_next("y-aplus/JibunKit", worktree_root=worktree_root)

    def test_auto_next_without_agy_leaves_issue_unclaimed(self):
        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(dispatcher.shutil, "which", return_value=None), \
             patch.object(dispatcher, "ensure_worktree") as mock_worktree, \
             patch.object(dispatcher, "claim_issue") as mock_claim:
            with self.assertRaisesRegex(dispatcher.DispatchError, "agy"):
                self._auto_next(Path(tmp))
        mock_worktree.assert_not_called()
        mock_claim.assert_not_called()

    def test_auto_next_worktree_failure_leaves_issue_unclaimed(self):
        failure = dispatcher.DispatchError("Failed to create worktree")
        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(dispatcher.shutil, "which", return_value="/usr/bin/agy"), \
             patch.object(dispatcher, "ensure_worktree", side_effect=failure), \
             patch.object(dispatcher, "claim_issue") as mock_claim, \
             patch.object(dispatcher.subprocess, "run") as mock_run:
            with self.assertRaisesRegex(dispatcher.DispatchError, "Failed to create worktree"):
                self._auto_next(Path(tmp))
        mock_claim.assert_not_called()
        mock_run.assert_not_called()

    def test_auto_next_claim_failure_does_not_launch_worker(self):
        with tempfile.TemporaryDirectory() as tmp:
            wt_path = Path(tmp) / "issue-20"
            with patch.object(dispatcher.shutil, "which", return_value="/usr/bin/agy"), \
                 patch.object(dispatcher, "ensure_worktree", return_value=(wt_path, "auto/issue-20", None)), \
                 patch.object(dispatcher, "claim_issue",
                              side_effect=dispatcher.DispatchError("`gh issue edit 20` failed")), \
                 patch.object(dispatcher.subprocess, "run") as mock_run:
                with self.assertRaisesRegex(dispatcher.DispatchError, "gh issue edit 20"):
                    self._auto_next(Path(tmp))
            mock_run.assert_not_called()
            self.assertFalse((Path(tmp) / "logs").exists())

    def test_auto_next_claims_after_worktree_and_before_agy(self):
        events = []
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            wt_path = root / "issue-20"
            git_cmd = ["git", "worktree", "add", "-b", "auto/issue-20", str(wt_path), "main"]

            def fake_worktree(*args, **kwargs):
                events.append("worktree")
                return wt_path, "auto/issue-20", git_cmd

            def fake_claim(repo, number, ready_label, in_progress_label):
                events.append(("claim", repo, number, ready_label, in_progress_label))

            def fake_run(cmd, **kwargs):
                events.append(cmd[0])
                self.assertEqual(kwargs["cwd"], str(wt_path))
                return subprocess.CompletedProcess(cmd, 0, stdout='{"ok": true}', stderr="")

            with patch.object(dispatcher.shutil, "which", return_value="/usr/bin/agy"), \
                 patch.object(dispatcher, "ensure_worktree", side_effect=fake_worktree), \
                 patch.object(dispatcher, "claim_issue", side_effect=fake_claim), \
                 patch.object(dispatcher.subprocess, "run", side_effect=fake_run):
                result = self._auto_next(root)

            self.assertEqual(events, [
                "worktree",
                ("claim", "y-aplus/JibunKit", 20, "auto:ready", "auto:in-progress"),
                "agy",
            ])
            self.assertEqual(result["status"], "completed")
            self.assertEqual(result["issue_number"], 20)
            self.assertEqual(result["stdout_parsed"], {"ok": True})
            self.assertEqual(result["agy_command"][-1], "--print=<redacted-in-summary>")
            log = Path(result["log_file"])
            self.assertEqual(log.parent, root / "logs")
            self.assertEqual(json.loads(log.read_text(encoding="utf-8"))["issue_number"], 20)

    def test_cli_run_dry_run_outputs_json_plan(self):
        buf = io.StringIO()
        with patch.object(sys, "stdout", buf):
            code = dispatcher.main([
                "--run",
                "--worktree-name", "test-wave",
                "--prompt", "Verify everything",
                "--dry-run",
            ])
        self.assertEqual(code, 0)
        output = json.loads(buf.getvalue())
        self.assertEqual(output["status"], "dry-run")
        self.assertEqual(output["branch"], "auto/test-wave")
        self.assertEqual(output["agy_command"][-1], "--print=Verify everything")


if __name__ == "__main__":
    unittest.main()
