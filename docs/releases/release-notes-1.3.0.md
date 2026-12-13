# JibunKit 1.3.0

Previous stable release: 1.2.0. This release brings phone-first IPA building and Feature management through the **Build** mini app, external Feature import and app migration tooling, cloud compile/Simulator/crash diagnostics without a Mac, localized bundled Features, foreground-only BLE without `bluetooth-central`, and `MiniAppLocationService` one-time fix and background monitor APIs.

## Building and managing from the phone

- **Build mini app (`Modules/Builder`)**: The first Feature connected through `JibunKitFeature.json`. With a fine-grained GitHub token it starts **Build IPA (quick)** from the phone, tracks the run, downloads the IPA, and installs it in SideStore through the **Get the Built JibunKit IPA** (`GetBuiltIPAIntent`) shortcut or shares the IPA through the share sheet. On-demand shortcut setup guides you through wiring the SideStore action.
- **Newer-build detection (`#19`)**: IPAs built on GitHub embed `JibunKitBuildRunID` and `JibunKitBuildCommit` in `Info.plist`. Each time **Build** opens, it checks for a newer published `build-RUN_ID` prerelease on the configured branch (for example, one started from a computer) and lets **Install with SideStore** / **Download the IPA** use it directly without adding any background mode.
- **Build-time feature selection (`exclude_features`)**: Choose which bundled and Module Features to include under **Apps & Features** in **Build** (or via `python3 Tools/build-ipa.py --exclude counter,reminder`) without committing changes to the repository.
- **Upstream comparison**: Derived hosts see how many commits behind upstream `main` they are, the latest upstream release, and a direct GitHub comparison link each time **Build** opens.
- **One-command CLI build & prerelease retention**: `python3 Tools/build-ipa.py` runs Feature checks, pushes the current branch to `origin`, runs **Build IPA (quick)**, and prints a direct IPA link. Both **Build IPA (quick)** and **Publish IPA prerelease** now keep the five newest `build-RUN_ID` prereleases and prune older ones with their tags while preserving all other releases.

## Importing and migrating Features

- **External Feature management**: `python3 Tools/jibunkit-feature.py add URL`, `update <Name>`, and `remove <Name>` copy Features from other Git repositories into `Modules/<Name>`, track source repo and commit in `JibunKitImports.json`, merge updates cleanly, and inspect brought dependencies and `check` findings without executing repository code. **Build** triggers these via the **Import Feature** workflow.
- **Compatibility inspection and draft migration**: `jibunkit-feature.py inspect URL` evaluates ordinary iOS app repositories without writing files, and `migrate URL --name <Name>` moves an Xcode or Swift Playgrounds app into `Modules/<Name>` as a draft (`"draft": true`) with mechanical rewrites and a `MIGRATION.md` report. **Build** exposes **Check Compatibility**, **Migrate App**, and **Connect Draft** workflows.
- **Private repositories**: The **Import Feature**, **Check Compatibility**, and **Migrate App** workflows read private GitHub repositories when the Actions secret `JIBUNKIT_READ_TOKEN` is configured, and report clear errors when a repository is private or missing.
- **Pre-build collision checks**: `jibunkit-feature.py sync` now catches duplicate Swift file names and non-private file-scope types/`let`/`var` collisions before the macOS build, and build-requirement composition rejects unresolvable duplicate `BGTaskSchedulerPermittedIdentifiers` and `NSUserActivityTypes` entries across Features.

## Diagnostics without a Mac

- **One-command cloud compile check**: `python3 Tools/compile-check.py` snapshots the working tree (including uncommitted changes) to a temporary branch on `origin`, runs **Compile check**, prints `file:line:col` diagnostics, and cleans up the temporary branch. Supports `--draft <Name>`.
- **Launch check in the Simulator (`smoke-test.yml`)**: Builds the Debug app for the iOS Simulator, opens every mini app (using Debug launch arguments `-JibunKitListMiniApps` and `-JibunKitOpenMiniApp`), captures screenshots to a `launch-RUN_ID` prerelease (retaining the five newest), and reports crashes with symbolicated app frames. Accessible from **Build** (**Open Every Mini App in the Simulator** / **Open in the Simulator**) and used by **Migrate App**.
- **MetricKit Crash Reports & symbolication**: **Manage Mini Apps → Crash Reports** retains the 20 newest MetricKit crash and hang reports with the active mini app and shares them as JSON. **Build IPA (quick)** attaches `JibunKit-dSYMs.zip` to its prerelease, and `python3 Tools/symbolicate-crash.py REPORT.json` resolves stack frames to function names, files, and line numbers.

## Host, Features and agents

- **Localized bundled Features**: The bundled **Counter** and **Reminder** Features now follow the device language (English source with Japanese translations), checked by `Tools/check-localization.py`.
- **Foreground-only BLE without `bluetooth-central` (`#24`)**: `MiniAppCoreBluetoothCentral` now passes `CBCentralManagerOptionRestoreIdentifierKey` only when the host's `Info.plist` declares `bluetooth-central` in `UIBackgroundModes`, preventing `NSInternalInconsistencyException` crashes in foreground-only hosts. Without `bluetooth-central`, `supportsStateRestoration` is `false` and `prepareRestoration` skips manager creation while foreground scanning and GATT connections work normally.
- **Location one-time fix & monitors (`#20`)**: `MiniAppLocationService` adds `requestLocation(desiredAccuracy:)` and shared persisted `startMonitoring(.significantChanges)` / `startMonitoring(.visits)` reconnected via `reconnectPersistedMonitoring()` on launch and stopped on Feature removal or consent revocation.
- **Core Motion guide**: [Motion activity and sensors](../guides/core-motion.md) documents `CMMotionActivityManager` consent checks, `NSMotionUsageDescription`, history queries, macOS testability, and raw-sensor limits (`D42`).
- **Coding-agent boundaries & roadmap**: Adds [AGENTS.md](../../AGENTS.md) (imported by `CLAUDE.md`) for derived-host ownership rules and upstream bug reporting, the post-1.2 [Roadmap](../roadmap.md) (`docs/delivery/roadmap.json`), and `.agents/` autonomous wave/closeout tooling.

## Verification and limits

Release IPA: 5,993,241 bytes, SHA-256 `adac899e8fd033a507a4077bb06d7d31ef1168079caecbb81f875f6e2000c781`, built from `1dc9eb6`.

See the [verification record](../verification/2026-12-13-1.3-release.md).

- **Verified on CI and Simulator**: Core (`476` executed, `2` existing Keychain skips, `0` failures), `BuilderFeatureTests` (`43/43`), `RecordsFeatureTests` (`11/11`), native checks, Release iOS IPA checks, and Simulator **Launch check** (`home`, `counter`, `reminder`, `builder` all `OK`).
- **Checked on a physical iPhone (2026-12-13)**: Verified in the owner's derived host built at upstream `0549ed6` (product source `b70b282`): Builder newer-build detection (`#19`), SideStore in-place update preserving existing mini-app data, refined Builder UI, shortcut setup flow and **Apps & Features** selection list; foreground-only `MiniAppBluetoothService` scanning/connection without `bluetooth-central` in `UIBackgroundModes` (`#24`); and **Manage Mini Apps → Crash Reports** opening cleanly with no unexpected crash reports.
- **Not checked on a device**: `MiniAppLocationService` one-time fix, significant-change monitoring, and visit monitoring (`#20`, unit-tested `33/33` in `MiniAppLocationCoordinatorTests` on macOS CI only); Core Motion concurrent raw sensors (`D42`); notification silencing by the Focus filter (`D39`); and the optional notification Service and Content extensions (`D37`).
