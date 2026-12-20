---
name: jibunkit-auto-wave
description: >-
  Runbook for an autonomous JibunKit worker executing a GitHub Issue or milestone wave
  from triage through isolated worktree implementation, self-review, local and cloud
  verification gates, and transition to batched physical-device testing.
---

# JibunKit Autonomous Wave Runbook

Use this procedure when executing an `auto:ready` Issue or milestone unit inside an isolated worktree without parent code-diff review.

## 1. Triage and Compatibility Boundary Check

1. Read `CONTRIBUTING.md`, `docs/compatibility.md`, `docs/coexistence-boundaries.md`, and the relevant guide(s) under `docs/guides/`.
2. Check whether the requested change would:
   - alter persisted Feature IDs, storage namespaces, bundle identifiers, App Groups, notification routes, widget kinds, App Intent identities, or backup schemas without an approved migration;
   - require paid Apple signing, live CloudKit/APNs services, or an unapproved product scope decision.
3. If any boundary above is crossed, **stop immediately**: post a concise diagnostic comment on the Issue, switch its label to `auto:blocked` (`gh issue edit <N> --remove-label auto:in-progress --add-label auto:blocked`), and exit without pushing product code.

## 2. Isolated `git worktree` Workflow

1. Work exclusively inside a dedicated worktree under `~/.cache/jibunkit-worktrees/<name>` branched from `main`. Never edit the main checkout directly during development.
2. Preserve repository invariants:
   - Never modify `docs/delivery/plan.json` (immutable v1.0 delivery record).
   - Never repeat the current stable release version number outside `docs/status.md` and `CHANGELOG.md`; link to `docs/status.md` instead.
   - Follow language rules: English for user/contributor docs (`README.md`, `docs/roadmap.md`, `docs/guides/`); Japanese permitted for maintainer process docs and Issue comments.
   - Never commit credentials, signing material, temp files, `__pycache__`, or `.build` artifacts.

## 3. Implementation and Documentation Sync

1. Keep APIs owner-scoped and cancellation/shutdown clean; stopping or deleting one Feature must not disturb another Feature.
2. Add or update unit tests covering ownership, failure/cancellation paths, and multi-owner isolation.
3. Keep `en` and `ja` localization tables synchronized (`Sources/*/Resources` and bundled Features).
4. Synchronize documentation in the same change:
   - Relevant `docs/guides/` contract and `docs/coexistence-ledger.md` (strictly distinguishing `unit`, `simulator`, `inspection`, and `device` evidence).
   - `CHANGELOG.md` under `## [Unreleased]`.
   - `docs/delivery/roadmap.json` unit state when milestone progress changes.

## 4. Mandatory Self-Review Checklist and Local Fast Gate

Before any push or cloud CI run, inspect `git status` and `git diff` completely:

- [ ] No unintended edits outside the task scope (`docs/delivery/plan.json` untouched).
- [ ] No hardcoded release version outside `docs/status.md` and `CHANGELOG.md`.
- [ ] No weakened test assertions or skipped checks.
- [ ] No credentials, build artifacts, or untracked scratch files.

Run all local fast checks until every command exits `0`:

```bash
python3 -m unittest discover -s Tools/tests
python3 Tools/check-doc-links.py
python3 Tools/check-localization.py
python3 Tools/jibunkit-feature.py sync --check
python3 Tools/jibunkit-feature.py check Modules/<Name>   # for each touched Module
python3 Tools/check-delivery.py
swift test --package-path Modules/<Name>                # Linux Ubuntu 26.04: swiftly run +6.4.3 swift test --package-path Modules/<Name>
```

## 5. Cloud Verification Gate

For changes affecting Swift/iOS code, Tuist manifests, or workflows:

1. Run `python3 Tools/compile-check.py` to verify iOS compilation on GitHub without polluting `main`.
2. Run **Launch check** (`smoke-test.yml`) when UI or Feature wiring changes, and targeted `build-ios.yml` / `native-surface.yml` jobs for Core/native surface changes.
3. Strictly follow `docs/ci-boundaries.md`:
   - Keep cloud runs within the 30-minute wall-clock target.
   - Do **not** busy-poll in model loops.
   - After at most **3 failures** on the same acceptance criterion, stop retrying, summarize the failing step, observed logs, and candidate root causes on the Issue, and apply `auto:blocked`.

## 6. Issue Transition and Batched Device Prep

1. Merge fast-forward into `main` and push only after all required local and cloud gates pass (the `.agents/hooks.json` `PreToolUse` gate also validates doc links, localization, and feature sync before `git push` or `build-ipa.py`).
2. Update the GitHub Issue:
   - If physical iPhone verification is required, comment with the commit SHA, automated evidence summary, and remaining device check, then switch labels:
     `gh issue edit <N> --remove-label auto:in-progress --add-label device:pending`
   - If the change is tooling/documentation-only with no device criterion, summarize the verified checks and close the Issue.
3. When preparing a milestone device batch for all `device:pending` items:
   - Build a candidate IPA with `python3 Tools/build-ipa.py` (the in-app **Build** mini app detects the newer build automatically for SideStore installation, so do not paste raw IPA download links unless doing a first-time install).
   - Produce a concise, smartphone-friendly 3-5 step checklist covering only new OS/device behaviors and representative cross-Feature retention (reusing automated test evidence for storage/generation/restore permutations per `docs/ci-boundaries.md`).
