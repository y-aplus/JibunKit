"""Run tests declared by independent Feature packages; never require new tests."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import subprocess
import sys


def is_draft(package: Path) -> bool:
    """A draft is still being moved in; jibunkit-feature.py connect removes the flag."""
    try:
        return json.loads((package / "JibunKitFeature.json").read_text(encoding="utf-8")).get("draft") is True
    except (OSError, ValueError, AttributeError):
        return False


def run_swift_package_tests(package: Path, capture: bool) -> tuple[Path, list[str], str, int]:
    """単独の Swift パッケージのテストを実行する。"""
    description = json.loads(subprocess.check_output(
        ["swift", "package", "--package-path", str(package), "dump-package"], text=True
    ))
    tests = [target["name"] for target in description["targets"] if target["type"] == "test"]
    if not tests:
        return package, [], "", 0
    if not capture:
        print(f"Test {package}: {', '.join(tests)}", flush=True)
        subprocess.run(["swift", "test", "--package-path", str(package)], check=True)
        return package, tests, "", 0
    result = subprocess.run(
        ["swift", "test", "--package-path", str(package)],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
    )
    return package, tests, result.stdout, result.returncode


def main(root: Path) -> None:
    ios_packages: list[Path] = []
    swift_packages: list[Path] = []
    for manifest in sorted(root.glob("*/Package.swift")):
        package = manifest.parent
        if is_draft(package):
            print(f"Skip draft Feature: {package}", flush=True)
            continue
        # A Feature with iOS-only tests can supply its own xcodebuild invocation.
        # This is an explicit test entry point, not automatic platform inference.
        if (package / "ci-test.sh").is_file():
            ios_packages.append(package)
        else:
            swift_packages.append(package)

    if len(swift_packages) <= 1:
        for package in swift_packages:
            _, tests, _, _ = run_swift_package_tests(package, capture=False)
            if not tests:
                print(f"No declared Package tests: {package}", flush=True)
    else:
        # 独立パッケージは個別の .build を持つため並列実行してテスト時間を短縮する。
        workers = min(len(swift_packages), max(2, os.cpu_count() or 2))
        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = [pool.submit(run_swift_package_tests, package, True) for package in swift_packages]
            failed: list[Path] = []
            for future in futures:
                package, tests, output, returncode = future.result()
                if not tests:
                    print(f"No declared Package tests: {package}", flush=True)
                    continue
                print(f"Test {package}: {', '.join(tests)}", flush=True)
                if output:
                    print(output, end="" if output.endswith("\n") else "\n", flush=True)
                if returncode != 0:
                    failed.append(package)
            if failed:
                names = ", ".join(str(p) for p in failed)
                raise SystemExit(f"Package tests failed: {names}")

    # ci-test.sh はシミュレーター等の共有資源を使い得るため直列で実行する。
    for package in ios_packages:
        ios_runner = package / "ci-test.sh"
        print(f"Run Feature-owned test entry point: {ios_runner}", flush=True)
        subprocess.run(["bash", "ci-test.sh"], cwd=package, check=True)


if __name__ == "__main__":
    main(Path(sys.argv[1] if len(sys.argv) > 1 else "Modules"))
