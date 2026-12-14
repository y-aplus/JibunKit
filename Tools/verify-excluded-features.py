#!/usr/bin/env python3
"""Verify Tuist manifest generation and Release iOS builds with TUIST_EXCLUDED_FEATURES.

Runs on macOS with the pinned Tuist and Xcode toolchain to ensure bundled
Feature exclusions (`counter`, `reminder`) produce a single valid Tuist JSON
manifest, generate cleanly, compile `JibunKit-App` in Release without signing,
and include/omit the Widget extension and App Shortcuts provider as expected.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys

DEFAULT_PATTERNS = ("counter,reminder", "counter", "reminder", "")


class VerificationError(RuntimeError):
    pass


def parse_patterns(raw: str | None) -> list[str]:
    """Parse a semicolon-separated list of TUIST_EXCLUDED_FEATURES values.

    Empty entries are preserved so the default unfiltered build (`""`) can be
    included alongside non-empty exclusion lists.
    """
    if raw is None:
        return list(DEFAULT_PATTERNS)
    return [part.strip() for part in raw.split(";")]


def excluded_id_set(pattern: str) -> set[str]:
    return {
        part.strip().lower()
        for part in pattern.split(",")
        if part.strip()
    }


def extract_strings(value) -> set[str]:
    """Collect string tokens from a nested JSON structure (Codable SettingValue)."""
    found: set[str] = set()
    if isinstance(value, str):
        found.update(value.split())
    elif isinstance(value, list):
        for item in value:
            found.update(extract_strings(item))
    elif isinstance(value, dict):
        for item in value.values():
            found.update(extract_strings(item))
    return found


def active_module_capabilities(repo: Path, excluded: set[str]) -> tuple[bool, bool]:
    """Return (has_module_widgets, has_module_shortcuts) for included Modules/."""
    has_widgets = False
    has_shortcuts = False
    modules_dir = repo / "Modules"
    if not modules_dir.is_dir():
        return False, False
    for manifest_path in sorted(modules_dir.glob("*/JibunKitFeature.json")):
        data = json.loads(manifest_path.read_text(encoding="utf-8"))
        if data.get("draft"):
            continue
        feature_id = str(data.get("id", "")).strip().lower()
        if feature_id in excluded:
            continue
        if data.get("widgets"):
            has_widgets = True
        if data.get("appShortcuts"):
            has_shortcuts = True
    return has_widgets, has_shortcuts


def _package_products(target: dict) -> set[str]:
    products: set[str] = set()
    for dep in target.get("dependencies", []):
        if isinstance(dep, dict) and isinstance(dep.get("package"), dict):
            product = dep["package"].get("product")
            if isinstance(product, str):
                products.add(product)
    return products


def _target_dependencies(target: dict) -> set[str]:
    names: set[str] = set()
    for dep in target.get("dependencies", []):
        if isinstance(dep, dict) and isinstance(dep.get("target"), dict):
            name = dep["target"].get("name")
            if isinstance(name, str):
                names.add(name)
    return names


def inspect_manifest(
    project: dict,
    pattern: str,
    *,
    has_module_widgets: bool = False,
) -> None:
    """Validate `tuist dump` JSON against expected bundled exclusions."""
    if not isinstance(project, dict) or not isinstance(project.get("targets"), list):
        raise VerificationError("Unsupported Tuist manifest JSON: missing targets list.")

    excluded = excluded_id_set(pattern)
    exclude_counter = "counter" in excluded
    exclude_reminder = "reminder" in excluded
    expect_widget = (not exclude_counter) or has_module_widgets

    targets = {
        target["name"]: target
        for target in project["targets"]
        if isinstance(target, dict) and isinstance(target.get("name"), str)
    }
    if "JibunKit-App" not in targets:
        raise VerificationError("Manifest is missing JibunKit-App target.")

    app = targets["JibunKit-App"]
    app_products = _package_products(app)
    app_targets = _target_dependencies(app)
    base_settings = (app.get("settings") or {}).get("base") or {}
    conditions = extract_strings(base_settings.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS"))

    for feature_excluded, products, condition in (
        (exclude_counter, ("CounterFeature", "CounterIntegration"), "JIBUNKIT_EXCLUDE_COUNTER"),
        (exclude_reminder, ("ReminderFeature", "ReminderIntegration"), "JIBUNKIT_EXCLUDE_REMINDER"),
    ):
        for product in products:
            if feature_excluded and product in app_products:
                raise VerificationError(
                    f"TUIST_EXCLUDED_FEATURES={pattern!r}: JibunKit-App still depends on {product}."
                )
            if not feature_excluded and product not in app_products:
                raise VerificationError(
                    f"TUIST_EXCLUDED_FEATURES={pattern!r}: JibunKit-App is missing {product}."
                )
        if feature_excluded and condition not in conditions:
            raise VerificationError(
                f"TUIST_EXCLUDED_FEATURES={pattern!r}: JibunKit-App is missing {condition}."
            )
        if not feature_excluded and condition in conditions:
            raise VerificationError(
                f"TUIST_EXCLUDED_FEATURES={pattern!r}: JibunKit-App unexpectedly defines {condition}."
            )

    has_widget_target = "JibunKitWidget-Extension" in targets
    has_widget_dep = "JibunKitWidget-Extension" in app_targets
    if expect_widget:
        if not has_widget_target or not has_widget_dep:
            raise VerificationError(
                f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected JibunKitWidget-Extension target and dependency."
            )
    else:
        if has_widget_target or has_widget_dep:
            raise VerificationError(
                f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected JibunKitWidget-Extension to be omitted."
            )


def inspect_built_app(
    repo: Path,
    app_bundle: Path,
    pattern: str,
    *,
    has_module_widgets: bool = False,
    has_module_shortcuts: bool = False,
) -> None:
    """Validate built .app bundle plugins and generated AppShortcuts provider."""
    excluded = excluded_id_set(pattern)
    exclude_counter = "counter" in excluded
    expect_widget = (not exclude_counter) or has_module_widgets
    expect_shortcuts = (not exclude_counter) or has_module_shortcuts

    if not app_bundle.is_dir():
        raise VerificationError(f"Missing built app bundle: {app_bundle}")

    share_appex = app_bundle / "PlugIns/JibunKitShare_Extension.appex"
    if not share_appex.is_dir():
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: missing {share_appex}."
        )

    widget_appex = app_bundle / "PlugIns/JibunKitWidget_Extension.appex"
    if expect_widget and not widget_appex.is_dir():
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected {widget_appex} to exist."
        )
    if not expect_widget and widget_appex.exists():
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected {widget_appex} to be omitted."
        )

    shortcuts_file = repo / "GeneratedFeatureSources/JibunKitShortcuts.swift"
    if not shortcuts_file.is_file():
        raise VerificationError(f"Missing generated shortcuts file: {shortcuts_file}")
    shortcuts_text = shortcuts_file.read_text(encoding="utf-8")
    has_provider = "struct JibunKitShortcuts: AppShortcutsProvider" in shortcuts_text
    if expect_shortcuts and not has_provider:
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected JibunKitShortcuts provider in {shortcuts_file}."
        )
    if not expect_shortcuts and has_provider:
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: expected JibunKitShortcuts provider to be omitted."
        )


def _run(command: list[str], *, cwd: Path, env: dict[str, str], capture: bool = False) -> str:
    result = subprocess.run(
        command,
        cwd=cwd,
        env=env,
        text=True,
        encoding="utf-8",
        capture_output=capture,
    )
    if result.returncode != 0:
        detail = ""
        if capture:
            tail = ((result.stderr or "") + "\n" + (result.stdout or "")).strip().splitlines()[-60:]
            detail = "\n" + "\n".join(tail)
        raise VerificationError(f"Command failed ({result.returncode}): {' '.join(command)}{detail}")
    return result.stdout if capture else ""


def verify_pattern(
    repo: Path,
    pattern: str,
    *,
    derived_data: Path,
    source_packages: Path,
    configuration: str,
) -> None:
    label = pattern or "<empty>"
    print(f"\n=== Verifying TUIST_EXCLUDED_FEATURES={label} ===", flush=True)
    env = {**os.environ, "TUIST_EXCLUDED_FEATURES": pattern}
    excluded = excluded_id_set(pattern)
    has_module_widgets, has_module_shortcuts = active_module_capabilities(repo, excluded)

    raw_dump = _run(["tuist", "dump", "--path", str(repo)], cwd=repo, env=env, capture=True)
    try:
        manifest = json.loads(raw_dump)
    except json.JSONDecodeError as error:
        raise VerificationError(
            f"TUIST_EXCLUDED_FEATURES={pattern!r}: `tuist dump` did not emit a single valid JSON object: {error}"
        ) from error
    inspect_manifest(manifest, pattern, has_module_widgets=has_module_widgets)
    print(f"Manifest dump OK for TUIST_EXCLUDED_FEATURES={label}", flush=True)

    _run(["tuist", "generate", "--no-open"], cwd=repo, env=env)

    app_bundle = derived_data / f"Build/Products/{configuration}-iphoneos/JibunKit_App.app"
    if app_bundle.exists():
        shutil.rmtree(app_bundle)

    _run(
        [
            "xcodebuild",
            "build",
            "-workspace",
            "JibunKit.xcworkspace",
            "-scheme",
            "JibunKit-App",
            "-configuration",
            configuration,
            "-destination",
            "generic/platform=iOS",
            "-derivedDataPath",
            str(derived_data),
            "-clonedSourcePackagesDirPath",
            str(source_packages),
            "COMPILER_INDEX_STORE_ENABLE=NO",
            "CODE_SIGNING_ALLOWED=NO",
        ],
        cwd=repo,
        env=env,
    )
    inspect_built_app(
        repo,
        app_bundle,
        pattern,
        has_module_widgets=has_module_widgets,
        has_module_shortcuts=has_module_shortcuts,
    )
    print(f"Build and bundle checks OK for TUIST_EXCLUDED_FEATURES={label}", flush=True)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--patterns",
        default=None,
        help="Semicolon-separated TUIST_EXCLUDED_FEATURES values (default: 'counter,reminder;counter;reminder;')",
    )
    parser.add_argument(
        "--derived-data",
        type=Path,
        default=Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "ExcludedFeaturesDerivedData",
    )
    parser.add_argument(
        "--source-packages",
        type=Path,
        default=Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "ExcludedFeaturesSourcePackages",
    )
    parser.add_argument(
        "--configuration",
        default="Release",
        choices=("Release", "Debug"),
    )
    args = parser.parse_args(argv)
    repo = Path(__file__).resolve().parents[1]
    patterns = parse_patterns(args.patterns)

    try:
        for pattern in patterns:
            verify_pattern(
                repo,
                pattern,
                derived_data=args.derived_data,
                source_packages=args.source_packages,
                configuration=args.configuration,
            )
    except VerificationError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1

    print(f"\nAll {len(patterns)} TUIST_EXCLUDED_FEATURES build pattern(s) passed.", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
