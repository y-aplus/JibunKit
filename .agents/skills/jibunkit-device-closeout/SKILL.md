---
name: jibunkit-device-closeout
description: >-
  Runbook for closing the loop after physical iPhone verification of a JibunKit
  candidate IPA: recording passing evidence and cutting releases on pass, or
  symbolicating MetricKit crash reports and dispatching a fix wave on failure.
---

# JibunKit Physical-Device Closeout Runbook

Use this procedure once the owner reports physical iPhone test results (`実機OK` or crash/failure) for a `device:pending` batch.

## Path A: Device Verification Passed (`実機OK`)

1. **Record dated verification evidence**
   - Create `docs/verification/YYYY-MM-DD-<topic>.md` recording:
     - exact 40-character build commit SHA and CI run ID(s);
     - IPA filename, byte size, and SHA-256 digest (for release candidates);
     - device model, iOS version, signing/install method (e.g., SideStore), and exact observed steps;
     - explicitly unobserved conditions (never broaden claims beyond what was measured).
2. **Update tracking records**
   - Update affected rows in `docs/coexistence-ledger.md` with the commit SHA and link to the verification record.
   - Update unit states in `docs/delivery/roadmap.json`.
   - Keep `docs/delivery/plan.json` untouched.
3. **Transition and close GitHub Issues**
   - For each verified Issue:
     ```bash
     gh issue comment <N> --repo y-aplus/JibunKit --body "<concise verification summary + link>"
     gh issue edit <N> --repo y-aplus/JibunKit --remove-label device:pending --add-label device:verified
     gh issue close <N> --repo y-aplus/JibunKit
     ```
4. **Release publication (when cutting a release)**
   - Follow `docs/releasing.md` strictly:
     1. Update `docs/status.md` (the only status file stating the current stable version) and `CHANGELOG.md` (move `[Unreleased]` items under `[X.Y.Z] — YYYY-MM-DD` and update comparison links).
     2. Add `docs/releases/release-notes-X.Y.Z.md`.
     3. Verify all current documents and local gates:
        ```bash
        python3 Tools/check-doc-links.py
        python3 Tools/check-localization.py
        python3 Tools/jibunkit-feature.py sync --check
        python3 -m unittest discover -s Tools/tests
        ```
     4. Create an immutable annotated tag on the verified commit, push it, and publish the verified plain IPA:
        ```bash
        git tag -a X.Y.Z <VERIFIED_COMMIT> -m "JibunKit X.Y.Z"
        git push origin X.Y.Z
        gh release create X.Y.Z <PATH_TO_IPA> --repo y-aplus/JibunKit --verify-tag \
          --title "JibunKit X.Y.Z" --notes-file docs/releases/release-notes-X.Y.Z.md
        ```
     5. Never move an existing tag or replace an existing release asset.

## Path B: Crash or Failure on Device

1. **Symbolicate MetricKit crash/hang reports**
   - If the owner shared a MetricKit JSON report from **Manage Mini Apps -> Crash Reports**, symbolicate it against the build's `JibunKit-dSYMs.zip`:
     ```bash
     python3 Tools/symbolicate-crash.py REPORT.json
     ```
2. **File or update the GitHub Issue**
   - Attach the symbolicated stack frames, build commit SHA / run ID, device & iOS version, and minimal reproduction steps.
   - Transition labels so the autonomous pipeline picks up the fix:
     ```bash
     gh issue edit <N> --repo y-aplus/JibunKit --remove-label device:pending --add-label auto:ready
     ```
     (Or create a new Issue with `--label auto:ready`.)
3. **Trigger a fix wave**
   - Dispatch the next worker cleanly:
     ```bash
     python3 Tools/dispatch-worker.py --auto-next --repo y-aplus/JibunKit
     ```
