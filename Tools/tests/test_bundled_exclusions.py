import importlib.util
from pathlib import Path
import re
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "verify_excluded_features", ROOT / "Tools/verify-excluded-features.py"
)
VERIFIER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(VERIFIER)


def make_manifest(
    *,
    exclude_counter: bool = False,
    exclude_reminder: bool = False,
    include_widget: bool = True,
) -> dict:
    app_deps = [
        {"package": {"product": "JibunKitCore"}},
        {"package": {"product": "JibunKitBackup"}},
        {"target": {"name": "JibunKitShare-Extension"}},
    ]
    conditions = ["$(inherited)"]
    if not exclude_counter:
        app_deps.extend(
            [
                {"package": {"product": "CounterFeature"}},
                {"package": {"product": "CounterIntegration"}},
            ]
        )
    else:
        conditions.append("JIBUNKIT_EXCLUDE_COUNTER")
    if not exclude_reminder:
        app_deps.extend(
            [
                {"package": {"product": "ReminderFeature"}},
                {"package": {"product": "ReminderIntegration"}},
            ]
        )
    else:
        conditions.append("JIBUNKIT_EXCLUDE_REMINDER")
    if include_widget:
        app_deps.append({"target": {"name": "JibunKitWidget-Extension"}})

    settings_base = {"ASSETCATALOG_COMPILER_APPICON_NAME": {"string": "AppIcon"}}
    if len(conditions) > 1:
        settings_base["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = {"array": conditions}

    targets = [
        {
            "name": "JibunKit-App",
            "dependencies": app_deps,
            "settings": {"base": settings_base},
        },
        {
            "name": "JibunKitShare-Extension",
            "dependencies": [{"package": {"product": "JibunKitCore"}}],
        },
    ]
    if include_widget:
        targets.append(
            {
                "name": "JibunKitWidget-Extension",
                "dependencies": [{"package": {"product": "JibunKitCore"}}],
            }
        )
    return {"name": "JibunKit", "targets": targets}


class ManifestSingleProjectInitTests(unittest.TestCase):
    def test_project_swift_uses_make_project_and_preserves_script_anchors(self):
        project = (ROOT / "Project.swift").read_text(encoding="utf-8")
        helper = (ROOT / "Tuist/ProjectDescriptionHelpers/ModuleFeature.swift").read_text(
            encoding="utf-8"
        )

        # Tuist's Project.init dumps manifest JSON to stdout, so Project(...) must be
        # constructed once across Project.swift and ModuleFeature.swift.
        project_code = re.sub(r"//.*", "", project)
        helper_code = re.sub(r"//.*", "", helper)
        self.assertIn("let project = ModuleFeatures.makeProject(", project_code)
        self.assertNotIn("applyingBundledExclusions(to: Project(", project_code)
        self.assertEqual(len(re.findall(r"\bProject\s*\(", project_code)), 0)
        self.assertNotIn("applyingBundledExclusions(to project: Project)", helper_code)
        self.assertEqual(len(re.findall(r"\bProject\s*\(", helper_code)), 1)

        # Preserve anchors patched by Tools/prepare-*.py and build-ios.yml.
        self.assertEqual(project.count("    targets: [\n"), 1)
        self.assertEqual(project.count('packages: [.package(path: ".")]'), 1)
        self.assertEqual(project.count('name: "JibunKit-App", destinations:'), 1)
        self.assertIn('dependencies: [.package(product: "JibunKitCore")', project)

    def test_excluded_features_workflow_covers_non_empty_exclusions(self):
        workflow = (ROOT / ".github/workflows/excluded-features.yml").read_text(
            encoding="utf-8"
        )
        self.assertIn("Tools/verify-excluded-features.py", workflow)
        self.assertIn("counter,reminder;counter;reminder;", workflow)
        self.assertIn("Project.swift", workflow)
        self.assertIn("Tuist/ProjectDescriptionHelpers/**", workflow)


class VerifyExcludedFeaturesUnitTests(unittest.TestCase):
    def test_parse_patterns_preserves_empty_default(self):
        self.assertEqual(
            VERIFIER.parse_patterns(None),
            ["counter,reminder", "counter", "reminder", ""],
        )
        self.assertEqual(
            VERIFIER.parse_patterns("counter,reminder; counter ; reminder ; "),
            ["counter,reminder", "counter", "reminder", ""],
        )

    def test_inspect_manifest_accepts_valid_exclusion_combinations(self):
        VERIFIER.inspect_manifest(
            make_manifest(exclude_counter=True, exclude_reminder=True, include_widget=False),
            "counter,reminder",
        )
        VERIFIER.inspect_manifest(
            make_manifest(exclude_counter=True, exclude_reminder=False, include_widget=False),
            "counter",
        )
        VERIFIER.inspect_manifest(
            make_manifest(exclude_counter=False, exclude_reminder=True, include_widget=True),
            "reminder",
        )
        VERIFIER.inspect_manifest(
            make_manifest(exclude_counter=False, exclude_reminder=False, include_widget=True),
            "",
        )
        VERIFIER.inspect_manifest(
            make_manifest(exclude_counter=True, exclude_reminder=False, include_widget=True),
            "counter",
            has_module_widgets=True,
        )

    def test_inspect_manifest_rejects_leaked_dependency_or_widget(self):
        with self.assertRaisesRegex(VERIFIER.VerificationError, "still depends on CounterFeature"):
            VERIFIER.inspect_manifest(
                make_manifest(exclude_counter=False, exclude_reminder=False, include_widget=False),
                "counter",
            )
        with self.assertRaisesRegex(VERIFIER.VerificationError, "JibunKitWidget-Extension to be omitted"):
            VERIFIER.inspect_manifest(
                make_manifest(exclude_counter=True, exclude_reminder=True, include_widget=True),
                "counter,reminder",
            )
        with self.assertRaisesRegex(VERIFIER.VerificationError, "missing JIBUNKIT_EXCLUDE_REMINDER"):
            manifest = make_manifest(exclude_counter=False, exclude_reminder=True, include_widget=True)
            manifest["targets"][0]["settings"]["base"].pop("SWIFT_ACTIVE_COMPILATION_CONDITIONS")
            VERIFIER.inspect_manifest(manifest, "reminder")

    def test_inspect_built_app_checks_widget_and_shortcuts_presence(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            app = root / "JibunKit_App.app"
            (app / "PlugIns/JibunKitShare_Extension.appex").mkdir(parents=True)
            shortcuts = root / "GeneratedFeatureSources/JibunKitShortcuts.swift"
            shortcuts.parent.mkdir(parents=True)

            shortcuts.write_text("// Generated by FeatureAppShortcuts\n", encoding="utf-8")
            VERIFIER.inspect_built_app(root, app, "counter,reminder")

            with self.assertRaisesRegex(VERIFIER.VerificationError, "JibunKitWidget_Extension.appex"):
                VERIFIER.inspect_built_app(root, app, "reminder")

            (app / "PlugIns/JibunKitWidget_Extension.appex").mkdir(parents=True)
            shortcuts.write_text(
                "struct JibunKitShortcuts: AppShortcutsProvider {}\n", encoding="utf-8"
            )
            VERIFIER.inspect_built_app(root, app, "reminder")
            VERIFIER.inspect_built_app(root, app, "")

            with self.assertRaisesRegex(VERIFIER.VerificationError, "JibunKitWidget_Extension.appex to be omitted"):
                VERIFIER.inspect_built_app(root, app, "counter")


if __name__ == "__main__":
    unittest.main()
