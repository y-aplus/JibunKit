#!/usr/bin/env python3
"""Open mini apps of a built JibunKit app in a booted iOS Simulator.

  python3 Tools/smoke-test.py --simulator UDID --app path/to/JibunKit_App.app \\
      --output DIR [--screenshot-url URL] \\
      [--appearances light,dark] [--locales en,ja] [--variants light-en,dark-ja] \\
      [--only counter,notes] [--skip-note TEXT] [--hang-timeout 30]
  python3 Tools/smoke-test.py --plan-targets [--repo-root DIR] [--baseline REF] \\
      [--exclude-features counter,reminder]

installs the app (a Debug build for the Simulator), asks it for its mini apps
(`-JibunKitListMiniApps`), then for each configured appearance/locale variant
starts the app fresh for the launcher (`home`) and each mini app with
`-JibunKitOpenMiniApp <id>`, waits for main-thread launch readiness
(`-JibunKitSmokeReady`), checks that the app stays running and takes a
screenshot. Those arguments work only in Debug builds; a `jibunkit://` URL
would first make iOS ask whether to open the app.

A crash is reported with the reason and the app's own frames from the
Simulator's crash report (`CRASHED`). A main-thread hang during launch is
reported as `HUNG` with top main-thread frames sampled from the live process
when available. DIR receives the screenshots (`home.jpg`, `<id>.jpg` for the
single default light variant, or `<id>-<appearance>[-<locale>].jpg` when
variants/appearances/locales are configured) and `report.txt`; with
--screenshot-url the report links each screenshot as URL/<file>.

This is a smoke test: it proves that each mini app's first screen opens in the
Simulator, not that the app works or that it behaves the same on a device.
Run it on macOS with Xcode. It exits 1 when the app or a mini app crashed or hung.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass
from datetime import datetime
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import time

LIST_ARGUMENT = "-JibunKitListMiniApps"
OPEN_ARGUMENT = "-JibunKitOpenMiniApp"
READY_ARGUMENT = "-JibunKitSmokeReady"
LIST_PREFIX = "jibunkit-mini-app\t"
CAPABILITIES_PREFIX = "jibunkit-smoke-capabilities\t"
READY_CAPABILITY = "ready-marker"
READY_PREFIX = "jibunkit-smoke-ready\t"
VALID_APPEARANCES = ("light", "dark")
LOCALE_DEFAULTS = {
    "en": ("en", "en_US"),
    "ja": ("ja", "ja_JP"),
}
SAFE_TOKEN = re.compile(r"^[A-Za-z0-9_-]+$")
SAFE_ID = re.compile(r"^[A-Za-z0-9._-]+$")
MODULE_FEATURES_PATH = "Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift"
SHARED_HOST_ROOT_FILES = {"Project.swift", "Package.swift", "Package.resolved"}
DEFAULT_WAIT = 2.0
LEGACY_WAIT = 6.0
DEFAULT_HANG_TIMEOUT = 30.0
CRASH_REPORTS = Path.home() / "Library/Logs/DiagnosticReports"
FRAMES = 5
# What Swift, the Objective-C runtime and UIKit print when they stop the app.
STOP_MESSAGE = re.compile(r"Fatal error|Precondition failed|Assertion failed|Terminating app|uncaught exception"
                          r"|Thread \d+: |EXC_[A-Z_]+")
SAMPLE_THREAD = re.compile(r"^\s+\d+\s+Thread_\d+.*")
SAMPLE_FRAME = re.compile(
    r"^[\s+|!:]*\d+\s+(?P<symbol>.+?)\s+\(in\s+(?P<image>[^)]+)\)"
    r"(?:\s+\+\s+\d+)?(?:\s+\[0x[0-9a-fA-F]+\])?(?:\s+(?P<source>\S+:\d+))?"
)


class Failure(Exception):
    pass


@dataclass(frozen=True)
class Variant:
    appearance: str
    locale: str = ""

    @property
    def label(self):
        return f"{self.appearance}/{self.locale}" if self.locale else self.appearance


def simctl(*args, timeout=120, check=True):
    result = subprocess.run(["xcrun", "simctl", *args], text=True, encoding="utf-8", errors="replace",
                            capture_output=True, timeout=timeout)
    if check and result.returncode != 0:
        raise Failure(f"`simctl {' '.join(args)}` failed: {(result.stderr or result.stdout).strip()}")
    return result


def parse_appearances(value):
    """Parse comma-separated Simulator appearances from `light,dark`."""
    items = [item.strip().lower() for item in value.split(",") if item.strip()]
    if not items:
        raise Failure("--appearances must list at least one appearance (light or dark).")
    result = []
    for item in items:
        if item not in VALID_APPEARANCES:
            raise Failure(f"Unsupported appearance {item!r}; choose from {', '.join(VALID_APPEARANCES)}.")
        if item not in result:
            result.append(item)
    return result


def parse_locales(value):
    """Parse comma-separated locale codes, or [''] when empty (Simulator default)."""
    if not value or not value.strip():
        return [""]
    items = [item.strip() for item in value.split(",") if item.strip()]
    if not items:
        return [""]
    result = []
    for item in items:
        if not SAFE_TOKEN.fullmatch(item):
            raise Failure(f"Unsupported locale {item!r}; use letters, digits, '-' or '_'.")
        if item not in result:
            result.append(item)
    return result


def parse_variants(value):
    """Parse comma-separated variant shorthands like `light-en,dark-ja` or `light,dark`."""
    items = [item.strip() for item in value.split(",") if item.strip()]
    if not items:
        raise Failure("--variants must list at least one variant (e.g. light-en,dark-ja).")
    result = []
    for item in items:
        if "-" in item:
            appearance, locale = item.split("-", 1)
            appearance = appearance.lower()
            if not locale or not SAFE_TOKEN.fullmatch(locale):
                raise Failure(f"Unsupported locale in variant {item!r}.")
        else:
            appearance, locale = item.lower(), ""
        if appearance not in VALID_APPEARANCES:
            raise Failure(f"Unsupported appearance in variant {item!r}; choose light or dark.")
        variant = Variant(appearance=appearance, locale=locale)
        if variant not in result:
            result.append(variant)
    return result


def resolve_variants(appearances=None, locales=None, variants=None):
    """Resolve CLI appearance/locale/variant inputs into an ordered list of Variants."""
    variants_text = (variants or "").strip()
    appearances_text = (appearances or "").strip()
    locales_text = (locales or "").strip()
    if variants_text:
        if appearances_text or locales_text:
            raise Failure("Cannot combine --variants with --appearances or --locales.")
        return parse_variants(variants_text)
    app_list = parse_appearances(appearances_text or "light")
    loc_list = parse_locales(locales_text)
    return [Variant(appearance=appearance, locale=locale) for appearance in app_list for locale in loc_list]


def is_default_single_variant(variants):
    """Whether the run is the single backward-compatible default (light, Simulator locale)."""
    return variants == [Variant("light", "")]


def parse_only_targets(value):
    """Parse comma-separated target IDs for `--only`, deduplicated in order."""
    items = [item.strip() for item in value.split(",") if item.strip()]
    if not items:
        raise Failure("--only must list at least one mini app ID (or 'home').")
    result = []
    seen = set()
    for item in items:
        if not SAFE_ID.fullmatch(item):
            raise Failure(f"Unsupported target ID {item!r} in --only.")
        lowered = item.lower()
        if lowered not in seen:
            seen.add(lowered)
            result.append(item)
    return result


def filter_targets(apps, only=None):
    """Filter discovered mini apps to `--only` targets while keeping `home` first."""
    base = [("home", "Mini app list")]
    if only is None or not str(only).strip():
        return base + list(apps)
    requested = parse_only_targets(str(only))
    known = {app_id.lower() for app_id, _ in apps}
    missing = [item for item in requested if item.lower() != "home" and item.lower() not in known]
    if missing:
        raise Failure(f"Requested mini app(s) not found in the built app: {', '.join(missing)}.")
    requested_lower = {item.lower() for item in requested}
    filtered = [item for item in apps if item[0].lower() in requested_lower]
    return base + filtered


def is_shared_host_path(path):
    """Whether a repository-relative path modifies shared host/foundation code."""
    normalized = path.replace("\\", "/").lstrip("./")
    if normalized.startswith("Sources/"):
        return True
    if normalized in SHARED_HOST_ROOT_FILES:
        return True
    if normalized.startswith("Tuist/") and normalized != MODULE_FEATURES_PATH:
        return True
    return False


def _git_output(repo_root, *args):
    return subprocess.run(
        ["git", *args],
        cwd=repo_root,
        text=True,
        encoding="utf-8",
        errors="replace",
        capture_output=True,
    )


def _normalize_excluded_ids(excluded_ids):
    if excluded_ids is None:
        return set()
    if isinstance(excluded_ids, str):
        raw_items = excluded_ids.split(",")
    else:
        raw_items = excluded_ids
    return {
        item.strip().lower()
        for item in raw_items
        if item and item.strip() and item.strip().lower() != "builder"
    }


def select_changed_targets(repo_root, baseline_ref=None, excluded_ids=()):
    """Plan which mini apps to open in Simulator based on Git diff since the latest `build-*` tag.

    Returns a dict with keys: `mode` (`all`, `subset`, or `home_only`), `targets`,
    `only` (CSV suitable for `--only`, empty for `all`), `baseline`, `skipped_count`, and `note`.
    """
    repo = Path(repo_root).resolve()
    excluded = _normalize_excluded_ids(excluded_ids)

    baseline = None
    if baseline_ref:
        verify = _git_output(repo, "rev-parse", "--verify", f"{baseline_ref}^{{commit}}")
        if verify.returncode == 0:
            baseline = baseline_ref
    else:
        tags_proc = _git_output(repo, "tag", "--list", "build-*", "--sort=-creatordate")
        tags = [line.strip() for line in tags_proc.stdout.splitlines() if line.strip()] if tags_proc.returncode == 0 else []
        for tag in tags:
            if _git_output(repo, "merge-base", "--is-ancestor", tag, "HEAD").returncode == 0:
                baseline = tag
                break
        if baseline is None and tags:
            baseline = tags[0]
        if baseline is None:
            parent = _git_output(repo, "rev-parse", "--verify", "HEAD~1^{commit}")
            if parent.returncode == 0:
                baseline = "HEAD~1"

    if baseline is None:
        return {
            "mode": "all",
            "targets": None,
            "only": "",
            "baseline": None,
            "skipped_count": 0,
            "note": "",
        }

    is_ancestor = _git_output(repo, "merge-base", "--is-ancestor", baseline, "HEAD").returncode == 0
    diff_spec = f"{baseline}..HEAD" if is_ancestor else f"{baseline}...HEAD"
    diff_proc = _git_output(repo, "diff", "--name-only", diff_spec)
    if diff_proc.returncode != 0:
        return {
            "mode": "all",
            "targets": None,
            "only": "",
            "baseline": baseline,
            "skipped_count": 0,
            "note": "",
        }

    changed_paths = [line.strip() for line in diff_proc.stdout.splitlines() if line.strip()]
    if any(is_shared_host_path(path) for path in changed_paths):
        return {
            "mode": "all",
            "targets": None,
            "only": "",
            "baseline": baseline,
            "skipped_count": 0,
            "note": f"Host foundation changed since {baseline}; checked all included mini apps.",
        }

    included_ids = set()
    if (repo / "Sources/CounterFeature").is_dir() and "counter" not in excluded:
        included_ids.add("counter")
    if (repo / "Sources/ReminderFeature").is_dir() and "reminder" not in excluded:
        included_ids.add("reminder")

    dir_to_id = {}
    modules_dir = repo / "Modules"
    if modules_dir.is_dir():
        for child in sorted(modules_dir.iterdir()):
            if not child.is_dir():
                continue
            manifest = child / "JibunKitFeature.json"
            if not manifest.is_file():
                continue
            try:
                data = json.loads(manifest.read_text(encoding="utf-8"))
            except (OSError, json.JSONDecodeError):
                continue
            if not isinstance(data, dict) or data.get("draft") is True:
                continue
            feature_id = str(data.get("id") or "").strip()
            if not feature_id or feature_id.lower() in excluded:
                continue
            dir_to_id[child.name] = feature_id
            included_ids.add(feature_id.lower())

    changed_dirs = set()
    for path in changed_paths:
        normalized = path.replace("\\", "/").lstrip("./")
        if normalized.startswith("Modules/"):
            parts = normalized.split("/")
            if len(parts) >= 2 and parts[1]:
                changed_dirs.add(parts[1])

    changed_ids = sorted({dir_to_id[name] for name in changed_dirs if name in dir_to_id}, key=str.lower)
    if changed_ids:
        changed_lower = {item.lower() for item in changed_ids}
        skipped_count = len([item for item in included_ids if item not in changed_lower])
        if skipped_count > 0:
            note = f"Checked changed mini apps since {baseline} ({skipped_count} unchanged skipped)."
        else:
            note = f"Checked changed mini apps since {baseline}."
        return {
            "mode": "subset",
            "targets": ["home", *changed_ids],
            "only": ",".join(changed_ids),
            "baseline": baseline,
            "skipped_count": skipped_count,
            "note": note,
        }

    return {
        "mode": "home_only",
        "targets": ["home"],
        "only": "home",
        "baseline": baseline,
        "skipped_count": len(included_ids),
        "note": f"No mini app sources changed since {baseline}; checked the mini app list only.",
    }


def locale_arguments(locale):
    """Launch arguments that switch an iOS app's language/locale without rebooting the Simulator."""
    if not locale:
        return []
    lower = locale.lower()
    if lower in LOCALE_DEFAULTS:
        language, apple_locale = LOCALE_DEFAULTS[lower]
    elif "_" in locale:
        language, apple_locale = locale.split("_", 1)[0], locale
    elif "-" in locale:
        language, apple_locale = locale, locale.replace("-", "_")
    else:
        language, apple_locale = locale, locale
    return ["-AppleLanguages", f"({language})", "-AppleLocale", apple_locale]


def screenshot_filename(app_id, variant, variants):
    """Screenshot filename matching `^[A-Za-z0-9._-]+\\.jpg$`."""
    if is_default_single_variant(variants):
        return f"{app_id}.jpg"
    if variant.locale:
        return f"{app_id}-{variant.appearance}-{variant.locale}.jpg"
    return f"{app_id}-{variant.appearance}.jpg"


def build_launch_arguments(target_id, variant, supports_ready=True):
    """Arguments passed after `<bundle_id>` to `xcrun simctl launch`."""
    arguments = locale_arguments(variant.locale)
    if target_id != "home":
        arguments.extend([OPEN_ARGUMENT, target_id])
    if supports_ready:
        arguments.append(READY_ARGUMENT)
    return arguments


def parse_mini_apps(output):
    """[(id, title)] from the app's `-JibunKitListMiniApps` output."""
    apps = []
    for line in output.splitlines():
        if line.startswith(LIST_PREFIX):
            fields = line[len(LIST_PREFIX):].rstrip("\r").split("\t")
            apps.append((fields[0], fields[1] if len(fields) > 1 else fields[0]))
    return apps


def parse_capabilities(output):
    """Capability tokens printed by `-JibunKitListMiniApps`."""
    capabilities = set()
    for line in output.splitlines():
        if line.startswith(CAPABILITIES_PREFIX):
            payload = line[len(CAPABILITIES_PREFIX):].rstrip("\r")
            for token in re.split(r"[\t,]+", payload):
                token = token.strip()
                if token:
                    capabilities.add(token)
    return capabilities


def has_ready_marker(console_text, target_id):
    """Whether console output contains the post-mount readiness signal for `target_id`."""
    expected = f"{READY_PREFIX}{target_id}"
    return any(line.strip("\r") == expected for line in console_text.splitlines())


def running_pid(launchctl_list, bundle_id):
    """PID of a live process of the app from Simulator `launchctl list`, or None."""
    for line in launchctl_list.splitlines():
        fields = line.split("\t")
        if len(fields) == 3 and fields[2].startswith(f"UIKitApplication:{bundle_id}["):
            pid = fields[0].strip()
            if pid.isdigit():
                return int(pid)
    return None


def is_running(launchctl_list, bundle_id):
    """Whether `launchctl list` (inside the Simulator) shows a live process of the app."""
    return running_pid(launchctl_list, bundle_id) is not None


def parse_crash_report(text):
    """The header and body of an .ips crash report, or None when it is not one."""
    header, _, body = text.partition("\n")
    try:
        return json.loads(header), json.loads(body)
    except json.JSONDecodeError:
        return None


def describe_crash(body):
    """Lines that say why the app stopped and where, from an .ips body."""
    lines = []
    exception = body.get("exception") or {}
    kind = " / ".join(value for value in (exception.get("type"), exception.get("signal")) if value)
    if kind:
        lines.append(kind)
    for messages in (body.get("asi") or {}).values():
        lines += [message.strip() for message in messages if message.strip()][:3]
    termination = body.get("termination") or {}
    if termination.get("indicator") and not kind:
        lines.append(termination["indicator"])
    images = body.get("usedImages") or []
    threads = body.get("threads") or []
    faulting = body.get("faultingThread", 0)
    frames = threads[faulting].get("frames", []) if faulting < len(threads) else []

    def own(frame):
        index = frame.get("imageIndex")
        return index is not None and index < len(images) and ".app/" in (images[index].get("path") or "")

    chosen = [frame for frame in frames if own(frame)][:FRAMES] or frames[:FRAMES]
    for frame in chosen:
        symbol = frame.get("symbol") or "?"
        index = frame.get("imageIndex")
        image = images[index].get("name", "?") if index is not None and index < len(images) else "?"
        place = f" ({frame['sourceFile']}:{frame['sourceLine']})" if frame.get("sourceFile") else ""
        lines.append(f"at {symbol}{place} in {image}")
    return lines


def parse_sample_main_thread(sample_text, app_name=None):
    """Extract top main-thread stack frames from macOS `/usr/bin/sample` output."""
    own_images = set()
    in_binary_images = False
    for line in sample_text.splitlines():
        if line.startswith("Binary Images:"):
            in_binary_images = True
            continue
        if in_binary_images and ".app/" in line:
            path_part = line.split(".app/", 1)[1].strip()
            if path_part:
                own_images.add(Path(path_part).name)

    lines = sample_text.splitlines()
    in_call_graph = False
    threads = []
    current_header = None
    current_frames = []
    for line in lines:
        if not in_call_graph:
            if line.strip() == "Call graph:":
                in_call_graph = True
            continue
        if line.startswith("Total number in stack") or line.startswith("Binary Images:"):
            break
        if SAMPLE_THREAD.match(line):
            if current_header is not None:
                threads.append((current_header, current_frames))
            current_header = line
            current_frames = []
            continue
        if current_header is not None:
            match = SAMPLE_FRAME.match(line)
            if match:
                current_frames.append((
                    match.group("symbol").strip(),
                    match.group("image").strip(),
                    match.group("source"),
                ))
    if current_header is not None:
        threads.append((current_header, current_frames))
    if not threads:
        return []

    main_frames = next(
        (frames for header, frames in threads
         if "com.apple.main-thread" in header or "Main Thread" in header or "DispatchQueue_1:" in header),
        threads[0][1],
    )
    if not main_frames:
        return []

    # Reverse call graph order so the innermost blocking frame comes first.
    ordered = []
    seen_frames = set()
    for frame in reversed(main_frames):
        if frame not in seen_frames:
            seen_frames.add(frame)
            ordered.append(frame)

    def is_own(image):
        if image in own_images:
            return True
        if app_name and (image == app_name or image.startswith(f"{app_name}.")):
            return True
        return False

    chosen = [frame for frame in ordered if is_own(frame[1])][:FRAMES] or ordered[:FRAMES]
    formatted = []
    for symbol, image, source in chosen:
        place = f" ({source})" if source else ""
        formatted.append(f"at {symbol}{place} in {image}")
    return formatted


def sample_main_thread(pid, app_name=None, timeout=10):
    """Sample a hung Simulator process via macOS `/usr/bin/sample`, falling back cleanly."""
    if pid is None:
        return []
    try:
        result = subprocess.run(
            ["/usr/bin/sample", str(pid), "1", "-mayDie"],
            text=True, encoding="utf-8", errors="replace",
            capture_output=True, timeout=timeout,
        )
    except (OSError, subprocess.TimeoutExpired):
        return []
    if result.returncode != 0 and not result.stdout:
        return []
    return parse_sample_main_thread(result.stdout, app_name=app_name)


def new_crash(bundle_id, since, seen, wait=15):
    """The description of the newest crash report of the app written after `since`, or None.
    ReportCrash writes it a few seconds after the process ends, so this waits up to `wait` seconds."""
    deadline = time.time() + wait
    while True:
        paths = sorted(CRASH_REPORTS.glob("**/*.ips"), key=lambda path: path.stat().st_mtime, reverse=True) \
            if CRASH_REPORTS.is_dir() else []
        for path in paths:
            if path in seen or path.stat().st_mtime < since:
                continue
            parsed = parse_crash_report(path.read_text(encoding="utf-8", errors="replace"))
            if parsed and parsed[0].get("bundleID") == bundle_id:
                seen.add(path)
                return describe_crash(parsed[1])
        if time.time() >= deadline:
            return None
        time.sleep(1)


def stop_messages(console):
    """The lines of the app's console output that say why it stopped, or its last lines."""
    lines = [line.strip() for line in console.splitlines() if line.strip()]
    found = [line for line in lines if STOP_MESSAGE.search(line)]
    return (found or lines[-3:])[:5]


def convert_png_to_jpeg(png, path):
    """撮影した PNG をモバイル表示向けにリサイズして JPEG へ変換する。"""
    subprocess.run(["sips", "--resampleWidth", "600", "-s", "format", "jpeg", "-s", "formatOptions", "70",
                    str(png), "--out", str(path)], check=True, capture_output=True)
    png.unlink()


def screenshot(simulator, path, executor=None):
    """A JPEG screenshot, scaled down so it is quick to load on a phone."""
    png = path.with_suffix(".png")
    simctl("io", simulator, "screenshot", "--type=png", str(png))
    if executor is not None:
        return executor.submit(convert_png_to_jpeg, png, path)
    convert_png_to_jpeg(png, path)
    return None


def wait_for_app(process, duration, poll_interval=0.25):
    """最大 `duration` 秒待機し、プロセスが早期終了（クラッシュ）した場合は即座に抜ける。"""
    deadline = time.monotonic() + duration
    while True:
        if process.poll() is not None:
            return
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return
        time.sleep(min(poll_interval, remaining))


def wait_for_ready(process, console_path, target_id, timeout, poll_interval=0.2):
    """Wait until the ready marker is logged, the process exits, or `timeout` elapses."""
    deadline = time.monotonic() + timeout
    while True:
        if console_path.exists():
            text = console_path.read_text(encoding="utf-8", errors="replace")
            if has_ready_marker(text, target_id):
                return "ready"
        if process.poll() is not None:
            return "exited"
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        time.sleep(min(poll_interval, remaining))
    if console_path.exists():
        text = console_path.read_text(encoding="utf-8", errors="replace")
        if has_ready_marker(text, target_id):
            return "ready"
    if process.poll() is not None:
        return "exited"
    return "hung"


def format_seconds(value):
    return f"{value:g}s"


def hang_summary(timeout):
    return f"HUNG (main thread did not finish launching within {format_seconds(timeout)})"


def launch(simulator, bundle_id, *arguments):
    return simctl("launch", "--terminate-running-process", simulator, bundle_id, *arguments, timeout=60)


def format_report(device, results, crashed_launch, screenshot_url, variants=None, skip_note=None):
    if crashed_launch is not None:
        lines = ["JibunKit stopped before it listed its mini apps:"] + [f"  {line}" for line in crashed_launch]
    elif variants and not is_default_single_variant(variants):
        variant_list = ", ".join(variant.label for variant in variants)
        lines = [
            f"Opened {len(results)} check(s) across {len(variants)} variant(s) "
            f"({variant_list}) in the iOS Simulator ({device}), Debug build:"
        ]
    else:
        lines = [f"Opened {len(results)} mini app(s) in the iOS Simulator ({device}), Debug build:"]
    if crashed_launch is None and skip_note and skip_note.strip():
        lines.append(skip_note.strip())
    for entry in results:
        if len(entry) == 6:
            app_id, title, status, details, image, variant_label = entry
        else:
            app_id, title, status, details, image = entry
            variant_label = ""
        label = f"{app_id}, {variant_label}" if variant_label else app_id
        lines.append(f"{status:<8} {title} ({label})")
        lines += [f"         {line}" for line in details]
        if image and screenshot_url:
            lines.append(f"         screenshot: {screenshot_url}/{image}")
    return "\n".join(lines)


def check_target(simulator, bundle_id, app_name, target_id, title, variant, variants, output_dir,
                 seen, supports_ready, settle_wait, hang_timeout, image_pool, conversion_futures):
    """Launch one target (`home` or a mini app) for one variant and return its result tuple."""
    image = screenshot_filename(target_id, variant, variants)
    stem = Path(image).stem
    variant_label = "" if is_default_single_variant(variants) else variant.label
    launch_args = build_launch_arguments(target_id, variant, supports_ready=supports_ready)
    opened = time.time() - 1
    console_path = output_dir / f"{stem}.console.txt"
    status = "CRASHED"
    details = []
    final_image = None
    printed = ""

    try:
        with console_path.open("w", encoding="utf-8") as console:
            # With --console-pty, launch keeps running with the app and records what it prints.
            process = subprocess.Popen(
                ["xcrun", "simctl", "launch", "--console-pty", "--terminate-running-process",
                 simulator, bundle_id, *launch_args],
                stdout=console, stderr=subprocess.STDOUT,
            )
            try:
                state = (wait_for_ready(process, console_path, target_id, hang_timeout)
                         if supports_ready else "ready")
                if state == "ready":
                    if settle_wait > 0:
                        wait_for_app(process, settle_wait)
                    pid = running_pid(simctl("spawn", simulator, "launchctl", "list", check=False).stdout, bundle_id)
                    alive = process.poll() is None and pid is not None
                    if alive:
                        conversion_futures.append(screenshot(simulator, output_dir / image, executor=image_pool))
                        status, details, final_image = "OK", [], image
                    else:
                        status = "CRASHED"
                elif state == "hung":
                    pid = running_pid(simctl("spawn", simulator, "launchctl", "list", check=False).stdout, bundle_id)
                    if process.poll() is not None:
                        status = "CRASHED"
                    elif pid is not None:
                        frames = sample_main_thread(pid, app_name=app_name)
                        status = "HUNG"
                        details = [hang_summary(hang_timeout)] + frames
                    else:
                        status = "HUNG_OR_CRASHED"
                else:
                    status = "CRASHED"
            finally:
                simctl("terminate", simulator, bundle_id, check=False)
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                    process.wait()
        if console_path.exists():
            printed = console_path.read_text(encoding="utf-8", errors="replace")
    finally:
        console_path.unlink(missing_ok=True)

    if status == "HUNG_OR_CRASHED":
        crash_details = new_crash(bundle_id, opened, seen) or []
        console_stops = [line for line in (line.strip() for line in printed.splitlines())
                         if line and STOP_MESSAGE.search(line)][:5]
        if crash_details or console_stops:
            status = "CRASHED"
            details = console_stops + crash_details
        else:
            status = "HUNG"
            extra = [line for line in stop_messages(printed) if not line.startswith(f"{bundle_id}:")]
            details = [hang_summary(hang_timeout)] + extra
    elif status == "CRASHED":
        # GitHub's macOS runners may write no crash report; the console usually says why.
        details = stop_messages(printed) + (new_crash(bundle_id, opened, seen) or [])
        details = details or ["The app stopped; it printed nothing and no crash report was found."]
    elif status == "HUNG" and len(details) == 1:
        extra = [line for line in stop_messages(printed) if not line.startswith(f"{bundle_id}:")]
        details.extend(extra)

    if variant_label:
        return (target_id, title, status, details, final_image, variant_label)
    return (target_id, title, status, details, final_image)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--simulator", help="UDID of a booted iOS Simulator")
    parser.add_argument("--app", type=Path, help="The built app (Debug, iphonesimulator)")
    parser.add_argument("--output", type=Path, help="Directory for screenshots and report.txt")
    parser.add_argument("--screenshot-url", help="Where the screenshots will be published, for the report")
    parser.add_argument("--wait", type=float, default=None,
                        help="Seconds to settle after launch readiness (default: 2s, or 6s without ready marker)")
    parser.add_argument("--hang-timeout", type=float, default=DEFAULT_HANG_TIMEOUT,
                        help="Seconds to wait for main-thread launch readiness before reporting HUNG (default: 30)")
    parser.add_argument("--appearances", default=None,
                        help="Comma-separated Simulator appearances from light,dark (default: light)")
    parser.add_argument("--locales", default=None,
                        help="Comma-separated launch locales such as en,ja (default: Simulator locale)")
    parser.add_argument("--variants", default=None,
                        help="Comma-separated appearance[-locale] pairs such as light-en,dark-ja")
    parser.add_argument("--only", default=None,
                        help="Comma-separated mini app IDs to check in addition to home (or 'home' only)")
    parser.add_argument("--skip-note", default=None,
                        help="Optional summary note line included in report.txt")
    parser.add_argument("--plan-targets", action="store_true",
                        help="Print JSON target plan from Git diff since the latest build-* tag and exit")
    parser.add_argument("--repo-root", type=Path, default=None,
                        help="Repository root for --plan-targets (default: current directory)")
    parser.add_argument("--baseline", default=None,
                        help="Baseline Git ref for --plan-targets (default: latest build-* tag)")
    parser.add_argument("--exclude-features", default="",
                        help="Comma-separated excluded Feature IDs for --plan-targets")
    args = parser.parse_args(argv)

    if args.plan_targets:
        plan = select_changed_targets(
            args.repo_root or Path.cwd(),
            baseline_ref=args.baseline,
            excluded_ids=args.exclude_features,
        )
        print(json.dumps(plan, indent=2))
        return 0

    if not args.simulator or not args.app or not args.output:
        raise Failure("--simulator, --app, and --output are required unless --plan-targets is set.")
    if args.hang_timeout <= 0:
        raise Failure("--hang-timeout must be greater than 0.")
    if args.wait is not None and args.wait < 0:
        raise Failure("--wait must be 0 or greater.")
    if args.only is not None and args.only.strip():
        parse_only_targets(args.only)
    variants = resolve_variants(appearances=args.appearances, locales=args.locales, variants=args.variants)

    bundle_id = plistlib.loads((args.app / "Info.plist").read_bytes())["CFBundleIdentifier"]
    app_name = args.app.stem
    args.output.mkdir(parents=True, exist_ok=True)
    device = next((f"{item['name']}, {runtime.rsplit('.', 1)[-1]}"
                   for runtime, items in json.loads(simctl("list", "devices", "--json").stdout)["devices"].items()
                   for item in items if item["udid"] == args.simulator), args.simulator)
    simctl("install", args.simulator, str(args.app))
    # Permission prompts would cover the screens; notifications still ask.
    simctl("privacy", args.simulator, "grant", "all", bundle_id, check=False)
    simctl("status_bar", args.simulator, "override", "--time", "9:41", check=False)
    seen = set()
    start = time.time() - 1

    # With --console-pty, launch waits for the app, which prints the list and exits.
    try:
        listing = simctl("launch", "--console-pty", "--terminate-running-process", args.simulator, bundle_id,
                         LIST_ARGUMENT, timeout=90, check=False)
        apps = parse_mini_apps(listing.stdout)
        capabilities = parse_capabilities(listing.stdout)
        listing_timed_out = False
    except subprocess.TimeoutExpired:
        simctl("terminate", args.simulator, bundle_id, check=False)
        listing = None
        apps = []
        capabilities = set()
        listing_timed_out = True

    supports_ready = READY_CAPABILITY in capabilities
    settle_wait = args.wait if args.wait is not None else (DEFAULT_WAIT if supports_ready else LEGACY_WAIT)
    results, crashed_launch = [], None
    # PNG から JPEG への変換はバックグラウンドで並列実行し、ミニアプリ切り替え間の待ちを減らす。
    conversion_futures = []
    current_appearance = None
    changed_appearance = False
    try:
        with ThreadPoolExecutor(max_workers=2) as image_pool:
            if not apps:
                if listing_timed_out:
                    crashed_launch = ["JibunKit did not finish listing its mini apps within 90s."]
                else:
                    time.sleep(3)
                    crashed_launch = new_crash(bundle_id, start, seen) or [
                        f"No mini apps were listed (exit status {listing.returncode}).",
                        *[line for line in (listing.stdout + listing.stderr).strip().splitlines()[-10:]]]
            else:
                targets = filter_targets(apps, only=args.only)
                for variant in variants:
                    if current_appearance != variant.appearance:
                        simctl("ui", args.simulator, "appearance", variant.appearance)
                        current_appearance = variant.appearance
                        changed_appearance = True
                    for app_id, title in targets:
                        results.append(check_target(
                            simulator=args.simulator,
                            bundle_id=bundle_id,
                            app_name=app_name,
                            target_id=app_id,
                            title=title,
                            variant=variant,
                            variants=variants,
                            output_dir=args.output,
                            seen=seen,
                            supports_ready=supports_ready,
                            settle_wait=settle_wait,
                            hang_timeout=args.hang_timeout,
                            image_pool=image_pool,
                            conversion_futures=conversion_futures,
                        ))
            for future in conversion_futures:
                if future is not None:
                    future.result()
    finally:
        if changed_appearance and current_appearance != "light":
            simctl("ui", args.simulator, "appearance", "light", check=False)

    report = format_report(
        device,
        results,
        crashed_launch,
        args.screenshot_url,
        variants=variants,
        skip_note=args.skip_note,
    )
    (args.output / "report.txt").write_text(report + "\n", encoding="utf-8")
    print(report)
    stamp = datetime.now().strftime("%H:%M:%S")
    ok_count = sum(1 for result in results if result[2] == "OK")
    crashed_count = sum(1 for result in results if result[2] == "CRASHED")
    hung_count = sum(1 for result in results if result[2] == "HUNG")
    print(f"[{stamp}] {ok_count} OK, {crashed_count} crashed, {hung_count} hung", file=sys.stderr)
    return 1 if crashed_launch is not None or any(result[2] != "OK" for result in results) else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Failure as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(2)
