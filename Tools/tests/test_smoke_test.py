import contextlib
import importlib.util
import io
import json
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("smoke_test", ROOT / "Tools/smoke-test.py")
smoke_test = importlib.util.module_from_spec(spec)
spec.loader.exec_module(smoke_test)

APP = "/Users/runner/Library/Developer/CoreSimulator/Devices/X/data/Containers/Bundle/Application/Y/JibunKit_App.app"
SAFE_JPG = re.compile(r"^[A-Za-z0-9._-]+\.jpg$")


class ListingTests(unittest.TestCase):
    def test_reads_ids_and_titles_and_ignores_other_output(self):
        output = ("objc[1]: some warning\r\njibunkit-smoke-capabilities\tready-marker\r\n"
                  "jibunkit-mini-app\tcounter\tCounter\r\n"
                  "jibunkit-mini-app\tnotes\tMy Notes\njibunkit-mini-app\tbare\n")
        self.assertEqual(smoke_test.parse_mini_apps(output),
                         [("counter", "Counter"), ("notes", "My Notes"), ("bare", "bare")])
        self.assertEqual(smoke_test.parse_capabilities(output), {"ready-marker"})

    def test_running_process(self):
        listing = ("PID\tStatus\tLabel\n123\t0\tUIKitApplication:com.jibunkit.app[4f2a][rb-legacy]\n"
                   "-\t0\tUIKitApplication:com.jibunkit.app.other[1][rb-legacy]\n")
        self.assertTrue(smoke_test.is_running(listing, "com.jibunkit.app"))
        self.assertEqual(smoke_test.running_pid(listing, "com.jibunkit.app"), 123)
        self.assertFalse(smoke_test.is_running(listing, "com.jibunkit.app.other"))
        self.assertIsNone(smoke_test.running_pid(listing, "com.jibunkit.app.other"))
        self.assertFalse(smoke_test.is_running(listing, "com.example.missing"))

    def test_ready_marker_matching(self):
        console = "com.jibunkit.app: 4242\r\njibunkit-smoke-ready\tcounter\r\n"
        self.assertTrue(smoke_test.has_ready_marker(console, "counter"))
        self.assertFalse(smoke_test.has_ready_marker(console, "home"))
        self.assertFalse(smoke_test.has_ready_marker(console, "count"))


class VariantTests(unittest.TestCase):
    def test_default_single_variant_preserves_legacy_filenames(self):
        variants = smoke_test.resolve_variants()
        self.assertEqual(variants, [smoke_test.Variant("light", "")])
        self.assertTrue(smoke_test.is_default_single_variant(variants))
        self.assertEqual(smoke_test.screenshot_filename("home", variants[0], variants), "home.jpg")
        self.assertEqual(smoke_test.screenshot_filename("counter", variants[0], variants), "counter.jpg")

    def test_appearance_only_variants(self):
        variants = smoke_test.resolve_variants(appearances="light,dark")
        self.assertEqual(variants, [smoke_test.Variant("light", ""), smoke_test.Variant("dark", "")])
        self.assertFalse(smoke_test.is_default_single_variant(variants))
        self.assertEqual(smoke_test.screenshot_filename("home", variants[0], variants), "home-light.jpg")
        self.assertEqual(smoke_test.screenshot_filename("counter", variants[1], variants), "counter-dark.jpg")

        dark_only = smoke_test.resolve_variants(appearances="dark")
        self.assertEqual(smoke_test.screenshot_filename("counter", dark_only[0], dark_only), "counter-dark.jpg")

    def test_full_appearance_locale_matrix_and_arguments(self):
        variants = smoke_test.resolve_variants(appearances="light,dark", locales="en,ja")
        self.assertEqual(variants, [
            smoke_test.Variant("light", "en"),
            smoke_test.Variant("light", "ja"),
            smoke_test.Variant("dark", "en"),
            smoke_test.Variant("dark", "ja"),
        ])
        for variant in variants:
            name = smoke_test.screenshot_filename("counter", variant, variants)
            self.assertRegex(name, SAFE_JPG)
        self.assertEqual(smoke_test.screenshot_filename("home", variants[0], variants), "home-light-en.jpg")
        self.assertEqual(smoke_test.screenshot_filename("counter", variants[3], variants), "counter-dark-ja.jpg")

        self.assertEqual(smoke_test.locale_arguments(""), [])
        self.assertEqual(smoke_test.locale_arguments("en"), ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"])
        self.assertEqual(smoke_test.locale_arguments("ja"), ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP"])
        self.assertEqual(smoke_test.locale_arguments("en_GB"), ["-AppleLanguages", "(en)", "-AppleLocale", "en_GB"])
        self.assertEqual(smoke_test.locale_arguments("zh-Hans"), ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_Hans"])

        self.assertEqual(
            smoke_test.build_launch_arguments("home", variants[3], supports_ready=True),
            ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP", "-JibunKitSmokeReady"],
        )
        self.assertEqual(
            smoke_test.build_launch_arguments("counter", variants[3], supports_ready=True),
            ["-AppleLanguages", "(ja)", "-AppleLocale", "ja_JP", "-JibunKitOpenMiniApp", "counter", "-JibunKitSmokeReady"],
        )
        self.assertEqual(
            smoke_test.build_launch_arguments("counter", smoke_test.Variant("light", ""), supports_ready=False),
            ["-JibunKitOpenMiniApp", "counter"],
        )

    def test_variants_shorthand_and_validation(self):
        variants = smoke_test.resolve_variants(variants="light-en,dark-ja,light-en")
        self.assertEqual(variants, [
            smoke_test.Variant("light", "en"),
            smoke_test.Variant("dark", "ja"),
        ])
        with self.assertRaises(smoke_test.Failure):
            smoke_test.resolve_variants(appearances="sepia")
        with self.assertRaises(smoke_test.Failure):
            smoke_test.resolve_variants(locales="en/us")
        with self.assertRaises(smoke_test.Failure):
            smoke_test.resolve_variants(variants="light-en", appearances="dark")
        with self.assertRaises(smoke_test.Failure):
            smoke_test.resolve_variants(variants="light-en", locales="ja")
        with self.assertRaises(smoke_test.Failure):
            smoke_test.resolve_variants(variants="dark-")


class CrashTests(unittest.TestCase):
    body = {
        "exception": {"type": "EXC_BREAKPOINT", "signal": "SIGTRAP"},
        "asi": {"libswiftCore.dylib": ["Fatal error: Unexpectedly found nil while unwrapping"]},
        "faultingThread": 1,
        "usedImages": [{"name": "libswiftCore.dylib", "path": "/usr/lib/swift/libswiftCore.dylib"},
                       {"name": "JibunKit_App.debug.dylib", "path": APP + "/JibunKit_App.debug.dylib"}],
        "threads": [{"frames": []}, {"frames": [
            {"imageIndex": 0, "symbol": "_assertionFailure"},
            {"imageIndex": 1, "symbol": "NotesRootView.body.getter", "sourceFile": "NotesRootView.swift",
             "sourceLine": 12},
            {"imageIndex": 1, "symbol": "closure #1 in NotesStore.load()"},
        ]}],
    }

    def test_reason_and_own_frames(self):
        self.assertEqual(smoke_test.describe_crash(self.body), [
            "EXC_BREAKPOINT / SIGTRAP",
            "Fatal error: Unexpectedly found nil while unwrapping",
            "at NotesRootView.body.getter (NotesRootView.swift:12) in JibunKit_App.debug.dylib",
            "at closure #1 in NotesStore.load() in JibunKit_App.debug.dylib",
        ])

    def test_system_frames_when_the_app_has_none(self):
        body = {"exception": {"type": "EXC_CRASH", "signal": "SIGABRT"},
                "usedImages": [{"name": "libsystem_kernel.dylib", "path": "/usr/lib/system/libsystem_kernel.dylib"}],
                "threads": [{"frames": [{"imageIndex": 0, "symbol": "__pthread_kill"}]}]}
        self.assertEqual(smoke_test.describe_crash(body),
                         ["EXC_CRASH / SIGABRT", "at __pthread_kill in libsystem_kernel.dylib"])

    def test_parses_an_ips_file(self):
        text = json.dumps({"bundleID": "com.jibunkit.app", "bug_type": "309"}) + "\n" + json.dumps(self.body, indent=2)
        header, body = smoke_test.parse_crash_report(text)
        self.assertEqual(header["bundleID"], "com.jibunkit.app")
        self.assertEqual(body["faultingThread"], 1)
        self.assertIsNone(smoke_test.parse_crash_report("not json\n{}"))


class SampleParsingTests(unittest.TestCase):
    SAMPLE_OUTPUT = f"""\
Sampling process 4242 for 1 second with 1 millisecond of run time between samples
Call graph:
    850 Thread_10001   DispatchQueue_1: com.apple.main-thread  (serial)
    + 850 start_sim  (in dyld_sim) + 10  [0x102001000]
    +   850 main  (in JibunKit_App.debug.dylib) + 44  [0x104002000]  JibunKitApp.swift:7
    +     850 SlowRootView.body.getter  (in JibunKit_App.debug.dylib) + 128  [0x104008100]  SlowRootView.swift:42
    +       850 DispatchSemaphore.wait()  (in libswiftDispatch.dylib) + 28  [0x180001000]
    +         850 semaphore_wait_trap  (in libsystem_kernel.dylib) + 8  [0x180003000]
    850 Thread_10002   DispatchQueue_2: com.apple.libdispatch-manager  (serial)
    + 850 kevent_id  (in libsystem_kernel.dylib) + 8  [0x180004000]

Total number in stack (recursive counted multiple, when >=5):

Binary Images:
       0x104000000 -        0x104123fff +JibunKit_App.debug.dylib (0) <UUID> {APP}/JibunKit_App.debug.dylib
       0x180000000 -        0x1800fffff  libsystem_kernel.dylib (0) <UUID> /usr/lib/system/libsystem_kernel.dylib
"""

    def test_extracts_own_main_thread_frames_innermost_first(self):
        self.assertEqual(smoke_test.parse_sample_main_thread(self.SAMPLE_OUTPUT, app_name="JibunKit_App"), [
            "at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib",
            "at main (JibunKitApp.swift:7) in JibunKit_App.debug.dylib",
        ])

    def test_falls_back_to_system_frames_when_no_own_frames(self):
        text = """\
Call graph:
    500 Thread_10001   DispatchQueue_1: com.apple.main-thread  (serial)
    + 500 start_sim  (in dyld_sim) + 10  [0x102001000]
    +   500 semaphore_wait_trap  (in libsystem_kernel.dylib) + 8  [0x180003000]
"""
        self.assertEqual(smoke_test.parse_sample_main_thread(text, app_name="JibunKit_App"), [
            "at semaphore_wait_trap in libsystem_kernel.dylib",
            "at start_sim in dyld_sim",
        ])

    def test_sample_main_thread_handles_missing_binary_gracefully(self):
        ok_proc = subprocess.CompletedProcess(["/usr/bin/sample"], 0, stdout=self.SAMPLE_OUTPUT, stderr="")
        with mock.patch.object(smoke_test.subprocess, "run", return_value=ok_proc):
            self.assertEqual(smoke_test.sample_main_thread(4242, app_name="JibunKit_App"), [
                "at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib",
                "at main (JibunKitApp.swift:7) in JibunKit_App.debug.dylib",
            ])
        with mock.patch.object(smoke_test.subprocess, "run", side_effect=FileNotFoundError):
            self.assertEqual(smoke_test.sample_main_thread(4242, app_name="JibunKit_App"), [])
        with mock.patch.object(smoke_test.subprocess, "run", side_effect=subprocess.TimeoutExpired("sample", 10)):
            self.assertEqual(smoke_test.sample_main_thread(4242, app_name="JibunKit_App"), [])


class ConsoleTests(unittest.TestCase):
    def test_keeps_the_lines_that_say_why_it_stopped(self):
        console = ("com.jibunkit.app: 4242\nloading\nReminderFeature/ReminderRootView.swift:27: "
                   "Fatal error: Launch check crash test\n\n")
        self.assertEqual(smoke_test.stop_messages(console),
                         ["ReminderFeature/ReminderRootView.swift:27: Fatal error: Launch check crash test"])

    def test_otherwise_the_last_lines(self):
        self.assertEqual(smoke_test.stop_messages("a\nb\nc\nd\n"), ["b", "c", "d"])
        self.assertEqual(smoke_test.stop_messages(""), [])


class ReportTests(unittest.TestCase):
    def test_lists_results_and_screenshot_links(self):
        report = smoke_test.format_report(
            "iPhone 16e, iOS-26-0",
            [("home", "Mini app list", "OK", [], "home.jpg"),
             ("notes", "Notes", "CRASHED", ["EXC_BREAKPOINT / SIGTRAP"], None)],
            None, "https://github.com/o/r/releases/download/launch-1")
        self.assertEqual(report.splitlines(), [
            "Opened 2 mini app(s) in the iOS Simulator (iPhone 16e, iOS-26-0), Debug build:",
            "OK       Mini app list (home)",
            "         screenshot: https://github.com/o/r/releases/download/launch-1/home.jpg",
            "CRASHED  Notes (notes)",
            "         EXC_BREAKPOINT / SIGTRAP",
        ])

    def test_multi_variant_and_hung_report(self):
        variants = [smoke_test.Variant("light", "en"), smoke_test.Variant("dark", "ja")]
        report = smoke_test.format_report(
            "iPhone 16e, iOS-26-0",
            [
                ("home", "Mini app list", "OK", [], "home-light-en.jpg", "light/en"),
                ("slow", "Slow", "HUNG", [
                    "HUNG (main thread did not finish launching within 15s)",
                    "at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib",
                ], None, "dark/ja"),
            ],
            None,
            "https://github.com/o/r/releases/download/launch-2",
            variants=variants,
        )
        self.assertEqual(report.splitlines(), [
            "Opened 2 check(s) across 2 variant(s) (light/en, dark/ja) in the iOS Simulator (iPhone 16e, iOS-26-0), Debug build:",
            "OK       Mini app list (home, light/en)",
            "         screenshot: https://github.com/o/r/releases/download/launch-2/home-light-en.jpg",
            "HUNG     Slow (slow, dark/ja)",
            "         HUNG (main thread did not finish launching within 15s)",
            "         at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib",
        ])

    def test_launch_crash(self):
        report = smoke_test.format_report("iPhone", [], ["Mini-app IDs must be unique."], None)
        self.assertEqual(report.splitlines(), ["JibunKit stopped before it listed its mini apps:",
                                               "  Mini-app IDs must be unique."])


class WaitForAppTests(unittest.TestCase):
    def test_returns_early_when_process_exits(self):
        class FakeProcess:
            def __init__(self):
                self.calls = 0

            def poll(self):
                self.calls += 1
                return 1 if self.calls >= 2 else None

        process = FakeProcess()
        smoke_test.wait_for_app(process, duration=5.0, poll_interval=0.01)
        self.assertEqual(process.calls, 2)


class EndToEndMainTests(unittest.TestCase):
    def _make_fake_app(self, root):
        app_dir = root / "JibunKit_App.app"
        app_dir.mkdir()
        (app_dir / "Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "com.jibunkit.app"}))
        return app_dir

    def _run_main(self, argv, *, list_output, target_behaviors, sample_frames=None):
        """Run smoke_test.main with mocked simctl, Popen, screenshot, and sample_main_thread."""
        simctl_calls = []
        popen_cmds = []
        screenshots = []
        terminated = []
        running_state = {"alive": False, "pid": 4242}

        def fake_simctl(*args, timeout=120, check=True):
            simctl_calls.append(args)
            if args[:3] == ("list", "devices", "--json"):
                payload = {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-26-0": [
                    {"udid": "SIM-1", "name": "iPhone 16e"},
                ]}}
                return subprocess.CompletedProcess(args, 0, stdout=json.dumps(payload), stderr="")
            if args[0] == "launch" and smoke_test.LIST_ARGUMENT in args:
                return subprocess.CompletedProcess(args, 0, stdout=list_output, stderr="")
            if args[:3] == ("spawn", "SIM-1", "launchctl"):
                if running_state["alive"]:
                    out = f"PID\tStatus\tLabel\n{running_state['pid']}\t0\tUIKitApplication:com.jibunkit.app[1][rb-legacy]\n"
                else:
                    out = "PID\tStatus\tLabel\n-\t0\tUIKitApplication:com.jibunkit.app[1][rb-legacy]\n"
                return subprocess.CompletedProcess(args, 0, stdout=out, stderr="")
            if args[0] == "terminate":
                terminated.append(args)
                running_state["alive"] = False
            return subprocess.CompletedProcess(args, 0, stdout="", stderr="")

        class FakePopen:
            def __init__(self, cmd, stdout=None, stderr=None):
                popen_cmds.append(cmd)
                if smoke_test.OPEN_ARGUMENT in cmd:
                    target = cmd[cmd.index(smoke_test.OPEN_ARGUMENT) + 1]
                else:
                    target = "home"
                behavior = target_behaviors.get(target, "ok")
                self._returncode = None
                self.killed = False
                if behavior == "ok":
                    running_state["alive"] = True
                    if smoke_test.READY_ARGUMENT in cmd:
                        stdout.write(f"com.jibunkit.app: 4242\r\njibunkit-smoke-ready\t{target}\r\n")
                        stdout.flush()
                elif behavior == "hung":
                    running_state["alive"] = True
                    stdout.write("com.jibunkit.app: 4242\r\n")
                    stdout.flush()
                elif behavior == "crashed":
                    running_state["alive"] = False
                    self._returncode = 1
                    stdout.write("com.jibunkit.app: 4242\r\nFatal error: Boom during launch\r\n")
                    stdout.flush()

            def poll(self):
                return self._returncode

            def wait(self, timeout=None):
                if self._returncode is None:
                    self._returncode = 0
                return self._returncode

            def kill(self):
                self.killed = True
                self._returncode = -9

        def fake_screenshot(simulator, path, executor=None):
            screenshots.append(path.name)
            path.write_bytes(b"fake-jpg")
            return None

        stdout_buf, stderr_buf = io.StringIO(), io.StringIO()
        with mock.patch.object(smoke_test, "simctl", side_effect=fake_simctl), \
             mock.patch.object(smoke_test.subprocess, "Popen", side_effect=FakePopen), \
             mock.patch.object(smoke_test, "screenshot", side_effect=fake_screenshot), \
             mock.patch.object(smoke_test, "new_crash", return_value=None), \
             mock.patch.object(smoke_test, "sample_main_thread",
                               return_value=list(sample_frames or [])) as sample_mock, \
             contextlib.redirect_stdout(stdout_buf), \
             contextlib.redirect_stderr(stderr_buf):
            exit_code = smoke_test.main(argv)
        return exit_code, simctl_calls, popen_cmds, screenshots, terminated, sample_mock, stderr_buf.getvalue()

    def test_variants_switch_appearance_locales_and_restore_light(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, simctl_calls, popen_cmds, screenshots, _, _, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--screenshot-url", "https://example.invalid/launch-1",
                 "--variants", "light-en,dark-ja", "--wait", "0", "--hang-timeout", "0.2"],
                list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tcounter\tCounter\n",
                target_behaviors={"home": "ok", "counter": "ok"},
            )
            self.assertEqual(exit_code, 0)
            self.assertIn("4 OK, 0 crashed, 0 hung", stderr)
            appearance_calls = [call for call in simctl_calls if call[:2] == ("ui", "SIM-1")]
            self.assertEqual(appearance_calls, [
                ("ui", "SIM-1", "appearance", "light"),
                ("ui", "SIM-1", "appearance", "dark"),
                ("ui", "SIM-1", "appearance", "light"),
            ])
            self.assertEqual(screenshots, [
                "home-light-en.jpg",
                "counter-light-en.jpg",
                "home-dark-ja.jpg",
                "counter-dark-ja.jpg",
            ])
            self.assertIn("-AppleLanguages", popen_cmds[0])
            self.assertIn("(en)", popen_cmds[0])
            self.assertIn("en_US", popen_cmds[0])
            self.assertIn("(ja)", popen_cmds[2])
            self.assertIn("ja_JP", popen_cmds[2])
            report = (out / "report.txt").read_text(encoding="utf-8")
            self.assertIn("https://example.invalid/launch-1/home-light-en.jpg", report)
            self.assertIn("https://example.invalid/launch-1/counter-dark-ja.jpg", report)

    def test_default_variant_keeps_legacy_names(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, simctl_calls, _, screenshots, _, _, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--wait", "0", "--hang-timeout", "0.2"],
                list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tcounter\tCounter\n",
                target_behaviors={"home": "ok", "counter": "ok"},
            )
            self.assertEqual(exit_code, 0)
            self.assertIn("2 OK, 0 crashed, 0 hung", stderr)
            self.assertEqual(screenshots, ["home.jpg", "counter.jpg"])
            appearance_calls = [call for call in simctl_calls if call[:2] == ("ui", "SIM-1")]
            self.assertEqual(appearance_calls, [("ui", "SIM-1", "appearance", "light")])

    def test_hang_detection_samples_terminates_and_exits_nonzero(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, simctl_calls, _, screenshots, terminated, sample_mock, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--appearances", "dark", "--wait", "0", "--hang-timeout", "0.05"],
                list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tslow\tSlow\n",
                target_behaviors={"home": "ok", "slow": "hung"},
                sample_frames=["at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib"],
            )
            self.assertEqual(exit_code, 1)
            self.assertIn("1 OK, 0 crashed, 1 hung", stderr)
            self.assertEqual(screenshots, ["home-dark.jpg"])
            sample_mock.assert_called_once_with(4242, app_name="JibunKit_App")
            self.assertGreaterEqual(len(terminated), 2)
            # Restored back to light even though the dark run failed.
            appearance_calls = [call for call in simctl_calls if call[:2] == ("ui", "SIM-1")]
            self.assertEqual(appearance_calls[-1], ("ui", "SIM-1", "appearance", "light"))
            report = (out / "report.txt").read_text(encoding="utf-8")
            self.assertIn("HUNG     Slow (slow, dark)", report)
            self.assertIn("HUNG (main thread did not finish launching within 0.05s)", report)
            self.assertIn("at SlowRootView.body.getter (SlowRootView.swift:42) in JibunKit_App.debug.dylib", report)

    def test_hang_detection_falls_back_when_sample_empty(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, _, _, screenshots, _, _, _ = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--wait", "0", "--hang-timeout", "0.05"],
                list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tslow\tSlow\n",
                target_behaviors={"home": "ok", "slow": "hung"},
                sample_frames=[],
            )
            self.assertEqual(exit_code, 1)
            self.assertEqual(screenshots, ["home.jpg"])
            report = (out / "report.txt").read_text(encoding="utf-8")
            self.assertIn("HUNG     Slow (slow)", report)
            self.assertIn("HUNG (main thread did not finish launching within 0.05s)", report)

    def test_crash_before_ready_reports_crashed(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, _, _, screenshots, _, sample_mock, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--wait", "0", "--hang-timeout", "0.2"],
                list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tboom\tBoom\n",
                target_behaviors={"home": "ok", "boom": "crashed"},
            )
            self.assertEqual(exit_code, 1)
            self.assertIn("1 OK, 1 crashed, 0 hung", stderr)
            self.assertEqual(screenshots, ["home.jpg"])
            sample_mock.assert_not_called()
            report = (out / "report.txt").read_text(encoding="utf-8")
            self.assertIn("CRASHED  Boom (boom)", report)
            self.assertIn("Fatal error: Boom during launch", report)

    def test_legacy_binary_without_ready_capability_still_passes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, _, popen_cmds, screenshots, _, _, _ = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out), "--wait", "0"],
                list_output="jibunkit-mini-app\tcounter\tCounter\n",
                target_behaviors={"home": "ok", "counter": "ok"},
            )
            self.assertEqual(exit_code, 0)
            self.assertEqual(screenshots, ["home.jpg", "counter.jpg"])
            for cmd in popen_cmds:
                self.assertNotIn(smoke_test.READY_ARGUMENT, cmd)

    def test_invalid_timeout_and_wait_raise_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            with self.assertRaises(smoke_test.Failure):
                smoke_test.main(["--simulator", "SIM-1", "--app", str(app), "--output", str(out), "--hang-timeout", "0"])
            with self.assertRaises(smoke_test.Failure):
                smoke_test.main(["--simulator", "SIM-1", "--app", str(app), "--output", str(out), "--wait", "-1"])

    def test_only_filters_targets_and_skip_note_appears_in_report(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, _, _, screenshots, _, _, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--only", "notes", "--skip-note", "Checked changed mini apps since build-10 (2 unchanged skipped).",
                 "--wait", "0", "--hang-timeout", "0.2"],
                list_output=(
                    "jibunkit-smoke-capabilities\tready-marker\n"
                    "jibunkit-mini-app\tcounter\tCounter\n"
                    "jibunkit-mini-app\tnotes\tNotes\n"
                    "jibunkit-mini-app\tbuilder\tBuild\n"
                ),
                target_behaviors={"home": "ok", "notes": "ok", "counter": "crashed"},
            )
            self.assertEqual(exit_code, 0)
            self.assertIn("2 OK, 0 crashed, 0 hung", stderr)
            self.assertEqual(screenshots, ["home.jpg", "notes.jpg"])
            report = (out / "report.txt").read_text(encoding="utf-8")
            self.assertEqual(report.splitlines()[1], "Checked changed mini apps since build-10 (2 unchanged skipped).")

    def test_only_home_checks_launcher_only_and_unknown_id_fails(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = self._make_fake_app(root)
            out = root / "out"
            exit_code, _, _, screenshots, _, _, stderr = self._run_main(
                ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                 "--only", "home", "--wait", "0", "--hang-timeout", "0.2"],
                list_output=(
                    "jibunkit-smoke-capabilities\tready-marker\n"
                    "jibunkit-mini-app\tcounter\tCounter\n"
                ),
                target_behaviors={"home": "ok", "counter": "crashed"},
            )
            self.assertEqual(exit_code, 0)
            self.assertIn("1 OK, 0 crashed, 0 hung", stderr)
            self.assertEqual(screenshots, ["home.jpg"])

            with self.assertRaises(smoke_test.Failure):
                self._run_main(
                    ["--simulator", "SIM-1", "--app", str(app), "--output", str(out),
                     "--only", "missing", "--wait", "0"],
                    list_output="jibunkit-smoke-capabilities\tready-marker\njibunkit-mini-app\tcounter\tCounter\n",
                    target_behaviors={"home": "ok", "counter": "ok"},
                )


class TargetPlannerTests(unittest.TestCase):
    def _git(self, cwd, *args):
        proc = subprocess.run(
            ["git", *args],
            cwd=cwd,
            text=True,
            encoding="utf-8",
            capture_output=True,
            check=True,
        )
        return proc.stdout.strip()

    def _write(self, path, content):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def _commit(self, cwd, msg):
        self._git(cwd, "add", "-A")
        self._git(cwd, "commit", "-m", msg)

    def _make_repo(self, tmp):
        repo = Path(tmp) / "repo"
        repo.mkdir()
        self._git(repo, "init", "-b", "main")
        self._git(repo, "config", "user.name", "Test")
        self._git(repo, "config", "user.email", "test@example.com")
        self._write(repo / "Sources/CounterFeature/Counter.swift", "// counter\n")
        self._write(repo / "Sources/ReminderFeature/Reminder.swift", "// reminder\n")
        self._write(repo / "Sources/JibunKit/App.swift", "// host\n")
        self._write(repo / "Modules/Builder/JibunKitFeature.json", '{"id": "builder"}\n')
        self._write(repo / "Modules/Notes/JibunKitFeature.json", '{"id": "notes"}\n')
        self._write(repo / "Modules/Notes/Notes.swift", "// v1\n")
        self._write(repo / "Modules/DraftApp/JibunKitFeature.json", '{"id": "draftapp", "draft": true}\n')
        self._write(repo / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift", "// gen\n")
        self._write(repo / "Tuist/ProjectDescriptionHelpers/ModuleFeature.swift", "// helper\n")
        self._write(repo / "README.md", "# Host\n")
        self._commit(repo, "Initial commit")
        return repo

    def test_no_baseline_returns_all(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_repo(tmp)
            plan = smoke_test.select_changed_targets(repo)
            self.assertEqual(plan["mode"], "all")
            self.assertIsNone(plan["targets"])
            self.assertEqual(plan["only"], "")

    def test_changed_module_subset_skips_unchanged_and_ignores_module_features_file(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_repo(tmp)
            self._git(repo, "tag", "build-100")

            self._write(repo / "Modules/Notes/Notes.swift", "// v2\n")
            self._write(repo / "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift", "// regenerated\n")
            self._commit(repo, "Update Notes")

            plan = smoke_test.select_changed_targets(repo)
            self.assertEqual(plan["mode"], "subset")
            self.assertEqual(plan["baseline"], "build-100")
            self.assertEqual(plan["targets"], ["home", "notes"])
            self.assertEqual(plan["only"], "notes")
            self.assertEqual(plan["skipped_count"], 3)  # counter, reminder, builder
            self.assertEqual(plan["note"], "Checked changed mini apps since build-100 (3 unchanged skipped).")

            # Excluding counter reduces skipped count by 1; excluding notes leaves home_only.
            plan_excl = smoke_test.select_changed_targets(repo, excluded_ids=["counter"])
            self.assertEqual(plan_excl["skipped_count"], 2)

            plan_excl_notes = smoke_test.select_changed_targets(repo, excluded_ids=["notes"])
            self.assertEqual(plan_excl_notes["mode"], "home_only")
            self.assertEqual(plan_excl_notes["only"], "home")

    def test_docs_and_draft_changes_select_home_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo = self._make_repo(tmp)
            self._git(repo, "tag", "build-200")

            self._write(repo / "README.md", "# Updated\n")
            self._write(repo / "Modules/DraftApp/Draft.swift", "// draft\n")
            self._commit(repo, "Update docs and draft")

            plan = smoke_test.select_changed_targets(repo)
            self.assertEqual(plan["mode"], "home_only")
            self.assertEqual(plan["targets"], ["home"])
            self.assertEqual(plan["only"], "home")
            self.assertIn("build-200", plan["note"])

            # Verify --plan-targets CLI prints the same JSON.
            buf = io.StringIO()
            with contextlib.redirect_stdout(buf):
                rc = smoke_test.main(["--plan-targets", "--repo-root", str(repo)])
            self.assertEqual(rc, 0)
            self.assertEqual(json.loads(buf.getvalue()), plan)

    def test_shared_host_changes_fall_back_to_all(self):
        for rel_path in (
            "Sources/JibunKit/App.swift",
            "Project.swift",
            "Package.swift",
            "Tuist/ProjectDescriptionHelpers/ModuleFeature.swift",
        ):
            with self.subTest(path=rel_path), tempfile.TemporaryDirectory() as tmp:
                repo = self._make_repo(tmp)
                self._git(repo, "tag", "build-300")
                self._write(repo / rel_path, "// changed\n")
                self._commit(repo, f"Change {rel_path}")
                plan = smoke_test.select_changed_targets(repo)
                self.assertEqual(plan["mode"], "all")
                self.assertEqual(plan["only"], "")
                self.assertIn("build-300", plan["note"])

    def test_workflow_defaults_and_filtering_inputs(self):
        workflow = (ROOT / ".github/workflows/smoke-test.yml").read_text(encoding="utf-8")
        self.assertIn('default: "light"', workflow)
        self.assertNotIn('default: "light,dark"', workflow)
        self.assertNotIn('default: "en,ja"', workflow)
        self.assertIn("fetch-depth: 0", workflow)
        self.assertIn("exclude_features:", workflow)
        self.assertIn("changed_only:", workflow)
        self.assertIn("only_features:", workflow)
        self.assertIn("TUIST_EXCLUDED_FEATURES:", workflow)
        self.assertIn("--plan-targets", workflow)


if __name__ == "__main__":
    unittest.main()
