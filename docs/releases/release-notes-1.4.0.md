# JibunKit 1.4.0

Previous stable release: 1.3.0. This release brings phone-driven derived-host upstream auto-sync, deeper mechanical migration for SwiftData/Core Data/WidgetKit/App Intents apps, faster and deeper Simulator **Launch check** diagnostics (including appearance/locale matrices and launch-hang detection), and fixes for bundled Feature exclusion (`#25`), worker issue claiming (`#26`), and **Build** SideStore installation and polling.

## Syncing upstream from the phone

- **Derived-host upstream auto-sync (`Tools/sync-upstream.py`, `.github/workflows/sync-upstream.yml`)**: Derived hosts can fetch and merge `y-aplus/JibunKit` automatically from GitHub Actions or the command line. The workflow runs a fast trial merge first, regenerates `Tuist/ProjectDescriptionHelpers/ModuleFeatures.swift`, validates `sync --check`, localization, doc links, and optional iOS compile or Simulator launch checks in a read-only job, and pushes the merge commit to the branch only when verification passes. Clean CI runners supply per-command Git author/committer identity automatically without mutating user config.
- **Builder **Sync Upstream** trigger**: When **Build** detects unmerged upstream commits in a derived host, tapping **Sync Upstream** starts `sync-upstream.yml`, displays the report in-app (including categorized conflict guidance when a manual merge is needed), and refreshes the upstream status to up to date upon completion.
- **Workflow-file safety boundary**: When an upstream update modifies files under `.github/workflows/`, GitHub Actions' default `GITHUB_TOKEN` cannot push workflow changes; configure repository secret `JIBUNKIT_WORKFLOW_TOKEN` (with Contents & Workflows read/write) or run `python3 Tools/sync-upstream.py --push` from a computer. See [Updating](../updating.md#syncing-upstream-automatically-toolssync-upstreampy-and-actions).

## Deeper app inspection and migration

- **SwiftData and Core Data store isolation**: `python3 Tools/jibunkit-feature.py inspect` and `migrate` detect SwiftData (`.modelContainer(...)` / default `ModelConfiguration`) and Core Data (`NSPersistentContainer`) stores and mechanically route persistent stores into the Feature's isolated `MiniAppFiles` directory.
- **WidgetKit target splitting**: `migrate` splits WidgetKit extension targets into `<Name>Widgets` alongside a shared `<Name>Shared` product for types referenced by both the app and widget targets, automatically inserts `import <Name>Shared` where needed, and wires `widget` entries in `JibunKitFeature.json`.
- **App Intents & App Shortcuts extraction**: `migrate` detects `AppIntent` and `AppShortcutsProvider` targets, generates an `AppIntentsPackage`, extracts shortcut definitions into `Integration/AppShortcuts.swift.fragment`, and connects them in `JibunKitFeature.json`. See [Mini apps](../mini-apps.md).

## Faster, deeper Simulator Launch checks

- **Targeted and fast default runs (`Tools/smoke-test.py`, `.github/workflows/smoke-test.yml`)**: **Launch check** now honors `exclude_features` (`TUIST_EXCLUDED_FEATURES`), supports Git-diff changed-only runs (`changed_only=true`, `--plan-targets`), single-draft runs (`draft=<Name>` checks only `home` and that draft), and explicit feature lists (`only_features`, `--only`), with a fast single-variant default (`appearances=light`, empty `locales`).
- **Multi-variant appearance & locale matrix**: Optional `--appearances light,dark` and `--locales en,ja` (or `--variants`) capture labeled multi-variant screenshots without rebooting the Simulator. **Build** adds **Open Changed Mini Apps in the Simulator** alongside **Open All Included Mini Apps in the Simulator** (both honoring excluded Features) and orders `home-*` screenshots first with variant labels.
- **Main-thread launch hang detection**: Debug builds emit `-JibunKitSmokeReady` once the requested mini app renders; **Launch check** marks mini apps that block launch past `--hang-timeout` (default `30s`) as `HUNG` and attaches `/usr/bin/sample` main-thread stack frames.

## Fixes

- **Bundled Feature exclusion (`#25`)**: `Project.swift` now constructs the Tuist `Project` once through `ModuleFeatures.makeProject(...)` after applying bundled exclusions (`exclude_features=counter,reminder`) to `targets`, fixing the corrupted manifest JSON error during `tuist generate`. Adds `Tools/verify-excluded-features.py` and `.github/workflows/excluded-features.yml` for continuous verification.
- **Deferred worker claiming (`#26`)**: `Tools/dispatch-worker.py --auto-next` now verifies `agy` availability and worktree creation before claiming an issue (`auto:ready` → `auto:in-progress`).
- **Builder foreground IPA download before SideStore install**: Tapping **Install with SideStore** downloads an uncached IPA in Builder's foreground UI before launching Shortcuts, avoiding background AppIntent timeouts on larger derived-host IPAs while keeping `BuiltIPA.latest` fallback for direct Shortcuts runs.
- **Native Shortcuts / SideStore error dialogs**: **Build** opens `shortcuts://run-shortcut` without `x-error` so Shortcuts and SideStore stay on screen to display native errors (such as VPN conflicts or expired Apple sessions), while retaining automatic setup-sheet detection when the shortcut is missing.
- **Polling cancellation noise suppressed**: Completing a **Sync Upstream** or Simulator check poll in **Build** no longer cancels its post-completion reload or paints a spurious cancellation error when SwiftUI cancels `.task(id: model.isImporting)`.

## Verification and limits

Release IPA: 6,017,269 bytes, SHA-256 `03577a859fc487e9c31e9d2c7a25cc7bf3faea2ac6913c29936471b803ed8c57`, built from `2143a91`.

See the [verification record](../verification/2026-12-18-1.4-release.md).

- **Verified on CI and Simulator**: Core (`476` executed, `2` existing Keychain skips, `0` failures), `BuilderFeatureTests` (`49/49`), `RecordsFeatureTests` (`11/11`), Python tooling tests (`260/260`), `excluded-features.yml` (`49230030999`), migrated multi-surface `SampleNotes` Xcode compile check (`50026575682`), 4-variant `16/16` Simulator matrix (`50028143065`), fast 1-variant Simulator pass (`50135404451`), and Release iOS IPA checks.
- **Checked on a physical iPhone (2026-12-18)**: Verified in the owner's derived host on `1.4.0` candidate builds (`a149cb4` / `cbd698a`): 1-tap **Sync Upstream** from **Build** running `sync-upstream.yml` through Simulator verification and clean merge into `main`; excluding bundled sample Features via **Build → Apps & Features** (`#25`) and installing the resulting IPA cleanly while preserving personal Features; rendering all 4 `light/dark` × `en/ja` Simulator screenshots per mini app inside **Build**; and restoring native Shortcuts / SideStore error dialogs when VPN or SideStore session errors occur.
- **Not checked on a device**: Standalone upstream-only IPA install for `1.4.0/build20` (device verification ran on the owner's derived host, and the polling cancellation fix is verified by unit tests and Release CI compilation); `MiniAppLocationService` one-time fix, significant-change monitoring, and visit monitoring (`#20`, unit-tested `33/33` only); Core Motion concurrent raw sensors (`D42`); notification silencing by the Focus filter (`D39`); and the optional notification Service and Content extensions (`D37`).
