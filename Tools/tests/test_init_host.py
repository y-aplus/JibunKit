import importlib.util
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location("init_host", ROOT / "Tools/init-host.py")
INIT_HOST = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(INIT_HOST)


class InitHostTests(unittest.TestCase):
    def test_validate_repo_slug_accepts_shorthand_and_urls(self):
        self.assertEqual(INIT_HOST.validate_repo_slug("alice/my-jibunkit"), ("alice", "my-jibunkit"))
        self.assertEqual(
            INIT_HOST.validate_repo_slug("https://github.com/alice/my-jibunkit.git"),
            ("alice", "my-jibunkit"),
        )
        with self.assertRaises(INIT_HOST.InitHostError):
            INIT_HOST.validate_repo_slug("invalid-slug")

    def test_plan_commands_creates_private_repo_and_optional_build(self):
        target = Path("/tmp/my-jibunkit")
        steps = INIT_HOST.plan_commands(
            repo_slug="alice/my-jibunkit",
            target_dir=target,
            trigger_build=True,
        )
        commands = [cmd for _, cmd, _ in steps]
        self.assertEqual(commands[0][:4], ["gh", "repo", "create", "alice/my-jibunkit"])
        self.assertIn("--private", commands[0])
        self.assertIn(["git", "remote", "rename", "origin", "upstream"], commands)
        self.assertIn(["git", "remote", "add", "origin", "https://github.com/alice/my-jibunkit.git"], commands)
        self.assertIn(["gh", "repo", "set-default", "alice/my-jibunkit"], commands)
        self.assertEqual(commands[-1][:4], ["gh", "workflow", "run", "quick-ipa.yml"])

    def test_plan_commands_existing_skips_repo_create(self):
        steps = INIT_HOST.plan_commands(
            repo_slug="alice/my-jibunkit",
            target_dir=Path("/tmp/my-jibunkit"),
            existing=True,
        )
        self.assertFalse(any(cmd[:3] == ["gh", "repo", "create"] for _, cmd, _ in steps))

    def test_builder_token_url_prefills_owner_and_permissions(self):
        url = INIT_HOST.builder_token_url("alice/my-jibunkit")
        self.assertIn("target_name=alice", url)
        self.assertIn("actions=write", url)
        self.assertIn("contents=read", url)

    def test_dry_run_exits_zero(self):
        code = INIT_HOST.main(["--repo", "alice/my-jibunkit", "--dir", "/tmp/nonexistent-jibunkit", "--dry-run"])
        self.assertEqual(code, 0)


if __name__ == "__main__":
    unittest.main()
