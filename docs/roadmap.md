# Roadmap

For the current stable release, verified boundaries, and explicitly unobserved conditions, see [Current status](status.md). The machine-readable milestone and acceptance criteria record lives in [delivery/roadmap.json](delivery/roadmap.json). The v1.0 P0/P1/P2 delivery record remains preserved unchanged in [delivery/plan.json](delivery/plan.json).

## Guiding principles

1. **Demand-driven expansion over speculative abstraction.** JibunKit does not add shared host coordinators for Apple frameworks until real Features in derived hosts show an actual conflict or ownership boundary problem (for example, issues reported through the [AGENTS.md](../AGENTS.md) upstream-bug workflow). Speculative P3 infrastructure remains out of scope unless demanded by real usage.
2. **Compatibility of persisted identities.** All milestones preserve Feature IDs, storage namespaces, bundle identifiers, App Groups, notification routes, widget kinds, App Intent identities, and backup schemas per [Compatibility](compatibility.md).
3. **Distinct verification evidence.** Unit tests, Simulator checks, static inspections, and physical-device runs are tracked separately and never substituted for one another.
4. **Autonomous delivery up to batched device verification.** Code, documentation, local checks, and cloud compile/Simulator verification run in isolated worktrees under the [autonomous pipeline](parallel-implementation.md), queuing verified work into `device:pending` batches so physical iPhone verification happens once per milestone instead of per commit.

## Post-1.2 milestones

### 1.3.0 — Self-Hosted Builder, Cloud Diagnostics, and Post-1.2 Stabilization

Consolidates the unreleased developer and phone-first tooling on `main` into a device-verified minor release:

- **Phone-first build & diagnostics**: `Modules/Builder`, `Tools/build-ipa.py`, `Tools/compile-check.py`, **Launch check** (`smoke-test.yml`), MetricKit Crash Reports + `Tools/symbolicate-crash.py`, external Feature `add`/`update`/`remove`/`inspect`/`migrate` and draft workflows, `AGENTS.md`, localized bundled Counter/Reminder, and build-time feature selection (`exclude_features`).
- **Issue closures**:
  - `#19`: Foreground newer-build detection in `Modules/Builder` (`JibunKitBuildRunID` / `JibunKitBuildCommit`). Background polling/prefetch is intentionally not adopted so Builder stays zero-capability and zero-background-mode.
  - `#20`: `MiniAppLocationService` one-time fixes (`requestLocation`), significant-change monitoring, and visit monitoring with persisted launch reconnection (`D25`).
  - `#24`: Foreground-only `MiniAppBluetoothService` support when `UIBackgroundModes` omits `bluetooth-central` (`D24`).
- **Automation foundation**: Antigravity `.agents/` wave/closeout skills, pre-push guardrail hook, headless worker dispatcher (`Tools/dispatch-worker.py`), and GitHub Issue label workflow.
- **Release gate**: Batched physical iPhone verification covering Builder newer-build/install, `exclude_features`, foreground-only BLE, Location monitors, Crash Reports UI, and Counter/Reminder localization.

### 1.4.0 — Derived-Host Upstream Auto-Sync & App Migration Maturity

Reduces manual maintenance for derived hosts and strengthens real-app onboarding:

- **Upstream auto-sync**: Reusable `sync-upstream.yml` workflow plus CLI/Builder trigger to merge upstream `main` and automatically validate `sync --check`, `compile-check`, and `smoke-test` without a PC merge.
- **Migration maturity**: Deeper mechanical rewrites and diagnostics in `jibunkit-feature.py inspect` and `migrate` for SwiftData/CoreData store placement via `MiniAppFiles`, Widget product splitting, and App Intents package wiring (`D06`, `D26`, `D27`).
- **Simulator diagnostics**: Light/dark appearance and `en`/`ja` localization matrix plus launch hang detection in `smoke-test.yml` (`D03`, `D38`).

### 1.5.0 — Shared Folder Fix, Mini-App Lock & Return to an Earlier Build

Works with SideStore 0.7 again ([record](verification/2026-12-26-shared-folder-device.md)) and adds:

- **Return to an earlier build** (`R15-7`): choose one of the retained builds and hand it to SideStore, with a backup reminder and a warning about newer data. Done and [checked on a device](verification/2026-12-26-earlier-build-device.md).
- **Per-Feature app lock** (`R15-9`): Face ID, Touch ID or passcode before a mini app opens, with stated behavior for widgets, notifications, Spotlight, App Intents and backups. Done and [checked on a device](verification/2026-12-26-mini-app-lock.md).

### 1.6.0 — Phone-Driven Change Loop & Demand-Driven Coexistence

Lets the owner request a change and review it from the phone. Units keep the IDs they had when they were planned for 1.5.0:

- **Provider-neutral change requests** (`R15-6`): Build sends a request for one Feature to the coding agent the owner chose. Providers are adapters behind one request and result format. Changes go to a separate branch and reach the configured branch only after the checks pass and the owner merges.
- **Shared shortcuts** (`R15-8`): iCloud links for the install shortcut and a refresh shortcut. iOS 27 can share a shortcut together with its automation, which arrives turned off. Publishing depends on a device check that the actions resolve under another signing account.

Coexistence candidates (`R15-1` to `R15-5`) stay in this milestone but do not block its release. They are tied to open entries in the [coexistence ledger](coexistence-ledger.md), activated only when real derived-host Features need them:

- Multi-process App + Widget/Extension SQLite/SwiftData access helpers (`D06`, `D07`).
- Shared `CMMotionManager` coordinator if concurrent raw-sensor Features exhibit delivery-rate interference (`D42`).
- `FoundationModels` rate-limit arbitration if app-wide quota contention is observed across Features (`D41`).
- Focus filter stale-feature cleanup for removed or excluded Features (`D39`).
- Focused integration guides and consent patterns for HealthKit, MapKit, and PhotosUI (`D19`).

### 2.0.0 — Next-Generation iOS/Xcode Baseline & Feature Manifest Stabilization

- **Toolchain & SDK baseline**: Update to the next major Xcode, iOS 27+ SDK, and Swift 6.4+ baseline while keeping persisted identities backward-compatible.
- **OS API re-evaluation**: Re-verify v1.0 `approved-unverified` OS surfaces (such as `BGContinuedProcessingTask`) on the updated SDK and hardware (`D15`, `D17`, `D23`, `D25`).
- **Manifest contract**: Stabilize the `JibunKitFeature.json` schema with explicit versioning and diagnostics (`D20`).

## How work moves from issue to release

1. Approved work is labeled `auto:ready` on GitHub Issues.
2. An autonomous worker (`Tools/dispatch-worker.py`) claims an issue (`auto:in-progress`), implements and self-reviews it in an isolated worktree, runs local gates and cloud compile/Simulator checks (respecting the [CI boundaries](ci-boundaries.md) 30-minute target and 3-failure diagnostic stop), and moves the issue to `device:pending` (or `auto:blocked` if an owner decision is required).
3. When a milestone's `device:pending` batch is ready, a candidate IPA is built and verified on a physical iPhone with a concise checklist.
4. Passing device checks transition issues to `device:verified`, record dated evidence under `docs/verification/`, and follow the [release procedure](releasing.md).
