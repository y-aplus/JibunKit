#!/usr/bin/env python3
"""Antigravity PreToolUse gate for git push and build-ipa.py commands."""
import json
from pathlib import Path
import re
import shlex
import subprocess
import sys

SEGMENT_SPLIT = re.compile(r"(?:&&|\|\||[;|\n])")
GIT_VALUE_FLAGS = {
    "-C", "-c", "--git-dir", "--work-tree", "--namespace",
    "--super-prefix", "--config-env", "--exec-path",
}
CHECKS = (
    ("Tools/check-doc-links.py", ["Tools/check-doc-links.py"]),
    ("Tools/check-localization.py", ["Tools/check-localization.py"]),
    ("Tools/jibunkit-feature.py", ["Tools/jibunkit-feature.py", "sync", "--check"]),
)


def _strip_env_prefix(tokens):
    index = 0
    while index < len(tokens) and re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", tokens[index]):
        index += 1
    if index < len(tokens) and Path(tokens[index]).name == "env":
        index += 1
        while index < len(tokens) and (
            tokens[index].startswith("-")
            or re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*=.*", tokens[index])
        ):
            index += 1
    return tokens[index:]


def _tokenize(segment):
    try:
        return shlex.split(segment)
    except ValueError:
        return segment.split()


def _is_git_push(tokens):
    """Return (matched, target_dir) if tokens invoke a commit-pushing `git push`."""
    if not tokens or Path(tokens[0]).name != "git":
        return False, None
    target_dir = None
    index = 1
    while index < len(tokens):
        token = tokens[index]
        if token in GIT_VALUE_FLAGS:
            if token == "-C" and index + 1 < len(tokens):
                target_dir = tokens[index + 1]
            index += 2
            continue
        if token.startswith("-"):
            if token.startswith("-C") and len(token) > 2:
                target_dir = token[2:]
            index += 1
            continue
        break
    if index >= len(tokens) or tokens[index] != "push":
        return False, None
    push_args = tokens[index + 1:]
    if any(arg in {"--delete", "-d"} for arg in push_args):
        return False, None
    # Collect positional args after `git push` (skipping flags) to detect `:refs/...` deletions.
    positionals = []
    arg_idx = 0
    while arg_idx < len(push_args):
        arg = push_args[arg_idx]
        if arg in {"--repo", "-o", "--push-option", "--receive-pack", "--exec"}:
            arg_idx += 2
            continue
        if arg.startswith("-"):
            arg_idx += 1
            continue
        positionals.append(arg)
        arg_idx += 1
    refspecs = positionals[1:] if len(positionals) >= 2 else []
    if refspecs and all(spec.startswith(":") for spec in refspecs):
        return False, None
    return True, target_dir


def _is_build_ipa(tokens):
    if not tokens:
        return False
    first = Path(tokens[0]).name
    if first == "build-ipa.py":
        return True
    if first.startswith("python"):
        for token in tokens[1:]:
            if token.startswith("-"):
                continue
            return Path(token).name == "build-ipa.py"
    return False


def _is_compile_check(tokens):
    if not tokens:
        return False
    first = Path(tokens[0]).name
    if first == "compile-check.py":
        return True
    if first.startswith("python"):
        for token in tokens[1:]:
            if token.startswith("-"):
                continue
            return Path(token).name == "compile-check.py"
    return False


def inspect_command(command_line):
    """Return (should_gate, git_target_dir) for a shell command string."""
    if not isinstance(command_line, str) or not command_line.strip():
        return False, None
    for raw_segment in SEGMENT_SPLIT.split(command_line):
        tokens = _strip_env_prefix(_tokenize(raw_segment.strip()))
        if not tokens or _is_compile_check(tokens):
            continue
        if _is_build_ipa(tokens):
            return True, None
        matched_push, target_dir = _is_git_push(tokens)
        if matched_push:
            return True, target_dir
    return False, None


def run_checks(repo_dir):
    """Run available repository checks inside repo_dir. Return (ran_any, failures)."""
    ran_any = False
    failures = []
    for script_rel, args in CHECKS:
        script_path = repo_dir / script_rel
        if not script_path.is_file():
            continue
        ran_any = True
        try:
            result = subprocess.run(
                [sys.executable, *args],
                cwd=str(repo_dir),
                capture_output=True,
                text=True,
                encoding="utf-8",
                timeout=20,
            )
        except subprocess.TimeoutExpired:
            failures.append(f"{' '.join(args)}: timed out")
            continue
        if result.returncode != 0:
            output = (result.stderr or result.stdout or "").strip().splitlines()
            summary = " | ".join(line.strip() for line in output[:3] if line.strip())
            failures.append(f"{' '.join(args)} exited {result.returncode}"
                            + (f": {summary}" if summary else ""))
    return ran_any, failures


def evaluate_payload(payload):
    """Evaluate a PreToolUse protojson payload and return the hook output dict."""
    if not isinstance(payload, dict):
        return {}
    tool_call = payload.get("toolCall")
    if not isinstance(tool_call, dict):
        return {}
    args = tool_call.get("args")
    if not isinstance(args, dict):
        return {}
    command_line = args.get("CommandLine") or args.get("commandLine") or ""
    should_gate, target_dir = inspect_command(command_line)
    if not should_gate:
        return {"decision": "allow"}

    cwd_value = payload.get("cwd")
    if not isinstance(cwd_value, str) or not cwd_value.strip():
        return {}
    cwd_path = Path(cwd_value)
    if not cwd_path.is_dir():
        return {}

    repo_dir = cwd_path
    if not any((repo_dir / rel).is_file() for rel, _ in CHECKS) and target_dir:
        candidate = Path(target_dir)
        if not candidate.is_absolute():
            candidate = (cwd_path / candidate).resolve()
        if candidate.is_dir():
            repo_dir = candidate

    ran_any, failures = run_checks(repo_dir)
    if not ran_any:
        return {}
    if failures:
        return {
            "decision": "deny",
            "reason": "Pre-push gate failed: " + "; ".join(failures),
        }
    return {"decision": "allow"}


def main():
    raw = sys.stdin.read()
    try:
        payload = json.loads(raw)
    except ValueError:
        print("{}")
        return 0
    response = evaluate_payload(payload)
    print(json.dumps(response, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
