# Build, sign, and install

The supported path is **source configuration → Tuist/Xcode build → signing → installation**. JibunKit does not depend on one installer.

The verified build configuration uses Swift 6, Tuist 4.207.0, Xcode 27.3 on the GA `xcode-27` GitHub Actions runner (iOS 27.3 SDK), and an iOS 26.0 deployment target for Feature package compatibility. Generated Xcode projects, workspaces, and Derived Data are outputs; do not edit or commit them.

## Source ownership

- `Package.swift` defines shared libraries, feature products, integrations, and package tests.
- `Project.swift` composes the app, extensions, examples, UI tests, Info.plist values, and build settings.
- `Tuist/Templates/feature` contains the standalone feature template.
- Entitlement files declare App Groups and capabilities for each executable target.

Read [Adding a feature](mini-apps.md) before changing package products or host registration.

## Create a private derived host

The fastest way (with Git, Python 3, and signed-in `gh`) is one command:

```bash
python3 Tools/init-host.py --repo OWNER/PRIVATE_HOST --build
```

It creates the private repository, sets `upstream` and `origin`, pushes `main`, runs `gh repo set-default`, optionally starts the first quick IPA build, and prints the Builder token URL. Add `--dry-run` to preview commands first or `--existing` to use an empty repository you already created.

Manual setup is equivalent:

```bash
git clone https://github.com/y-aplus/JibunKit.git PRIVATE_HOST
cd PRIVATE_HOST
git remote rename origin upstream
git remote add origin git@github.com:OWNER/PRIVATE_HOST.git
git push -u origin main
gh repo set-default OWNER/PRIVATE_HOST
```

Create `OWNER/PRIVATE_HOST` as a private repository before the push. Replace the example branch if your derived host uses another default branch. Do not use a public fork when the repository will contain private features or configuration.

Before the first install, choose the identity strategy deliberately:

- To update an existing JibunKit installation in place and retain its shared data, preserve its bundle IDs and App Group and use the same compatible signing account.
- To install an independent app alongside it, assign new bundle IDs and a new App Group consistently to the app and every extension. It will not share the existing app's container.

Changing these values later is a compatibility and data-migration decision, not cosmetic renaming.

The app icon is `Sources/JibunKit/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png`, one opaque 1024×1024 PNG. To use your own icon, replace that file in the derived host and keep the file name. A different icon also tells an independently identified app apart from an existing JibunKit installation. JibunKit rarely changes its icon; if a merge conflicts on it, keep your own file.

## Local macOS build

Select the verified Xcode version and install the pinned Tuist version, then run:

```bash
swift test
tuist generate --no-open
xcodebuild build \
  -workspace JibunKit.xcworkspace \
  -scheme JibunKit-App \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO
```

`CODE_SIGNING_ALLOWED=NO` verifies the unsigned build. To run on a device, configure a development team and valid capabilities in Xcode, build the app, and let Xcode sign and install it. App Groups, extensions, background modes, CloudKit, APNs, and similar services require matching identifiers, entitlements, profiles, and account capabilities.

The `CounterExample` scheme is a small standalone reference. A generated feature has its own example workspace and scheme; develop there before integrating it into the host.

## Build an IPA with one command

From any machine with Git, Python 3 and a signed-in GitHub CLI, commit your changes and run:

```bash
python3 Tools/build-ipa.py
```

It runs the Feature connection and string checks locally, pushes the current branch to `origin`, starts the **Build IPA (quick)** workflow (`quick-ipa.yml`) there, and waits for it. Once JibunKit is installed on your phone, the **Build** mini app detects the newer build automatically and hands it to SideStore or BariStore; for a first-time install, the command also prints a direct IPA link. It always builds in the repository named by `origin`, never `upstream`; `--repo OWNER/REPO` chooses another one and `--download` saves the IPA under `build/` instead of creating a prerelease. It pushes with the GitHub CLI's sign-in; a push that includes a changed workflow file, as a merged upstream update can, needs its `workflow` scope once: `gh auth refresh -h github.com -s workflow`.

The quick build repeats the checks, generates the project, builds the app and its extensions in Release, checks what every IPA needs (arm64 executables, extension IDs and versions, InfoPlist translations, the App Group in the signed entitlements), ad-hoc signs and packages the IPA. It runs no tests, so it proves that the selected Features compile and package, not that they behave correctly. The job that builds the code has read-only access and no secrets; a separate job that runs no repository code creates the `build-RUN_ID` prerelease and deletes all but the five newest `build-` prereleases with their tags; named releases and prereleases are kept. A prerelease asset in a private repository requires signing in to GitHub in the device's browser.

### From the phone

The **Build** mini app starts the same quick build from JibunKit itself, then hands the IPA to SideStore (through a Shortcut), to BariStore (through an `ashell://` link), or to another app through the share sheet. It needs a fine-grained GitHub token for the repository; see its [README](../Modules/Builder/README.md).

## GitHub Actions build

The **Build JibunKit IPA** workflow tests JibunKit itself as well as building an IPA. From any machine with Git and GitHub CLI access, push a branch and run:

```bash
gh workflow run build-ios.yml \
  --repo OWNER/PRIVATE_HOST \
  --ref YOUR_BRANCH \
  -f simulator_tests=true \
  -f feature_validation=true
```

Always pass `--repo OWNER/PRIVATE_HOST` (or first set that repository with `gh repo set-default`). With both `origin` and `upstream`, an implicit selection can target the public upstream repository.

The workflow installs the pinned Tuist binary, runs the selected Swift and Simulator checks, builds the app and extensions with Xcode, validates metadata and identifiers, and packages an ad-hoc IPA. Download the `JibunKit-ad-hoc` artifact from that run.

In one derived-host experiment, the default workflow inputs completed as run `35237198657` (`Xcode 26.6 (combined)`), including IPA packaging and inspection. That run used no repository secrets and only `permissions: contents: read`. It did **not** run the additional `simulator_tests`, `feature_validation`, or native-comparison inputs, so it is not evidence for those paths or for every derived repository.

The flags select additional work; they are not universal proof of every surface:

- `feature_validation=true` checks the generated template, its standalone app, host composition, and, when `records_validation=true`, the Records reference feature.
- `simulator_tests=true` enables the configured Simulator UI checks.
- Focused and native-surface workflows are diagnostics for named boundaries. Their success does not imply that the full release suite ran.

Use the workflow inputs, completed steps, test summaries, and artifacts as the exact record of what was verified. The CI policy and evidence grouping are documented in [CI boundaries](ci-boundaries.md).

## What can run locally

| Environment | Supported local work | Important limit |
| --- | --- | --- |
| macOS with Xcode and Tuist 4.207.0 | Root tests, feature tests, scaffold, project generation, Xcode build, Simulator, and local signing/install | Capabilities still depend on the signing account, profiles, device, and services. |
| Windows | Source editing, Git/GitHub CLI operations, `python3 Tools/jibunkit-feature.py` (create, connect and check features) and `python3 Tools/build-ipa.py` (build an IPA in Actions) | Use macOS or Actions for project generation, Xcode builds, and IPA packaging. |
| Linux/WSL with Swift | Tests for a portable independent package, for example `swift test --package-path Modules/Notes` | The root package does not currently build on Linux/WSL. |
| Linux/WSL with the tested Tuist 4.207.0 binary | Installation and `tuist version` worked in the reported experiment | In that experiment, its command set did not provide the local `tuist scaffold` or Xcode-project `tuist generate` path used by this repository. Do not generalize this result to other Tuist versions. |

An additional, environment-specific compile-only path was measured on WSL where a Darwin Swift SDK was already installed: `swift build --package-path Modules/Zaiko --swift-sdk arm64-apple-ios` compiled the feature's iOS-gated code. This can catch type errors, but it neither generates an Xcode project nor creates an IPA. JibunKit does not bundle or install that SDK, and this observation does not imply that a standard WSL Swift installation has it. Check `swift sdk list` first and treat SDK setup as outside the supported first-use path.

### Compile check in Actions

Without a Mac, run the **Compile check** workflow on your branch to find compiler errors quickly:

```bash
gh workflow run compile-check.yml --ref <branch>
```

It checks the module feature connections, generates the project, and compiles the app and its extensions for iOS in Debug without signing. It runs no tests and produces no IPA, and a pass proves only compilation. Compiler errors appear as annotations in `gh run view <id>` and in `gh run view <id> --log-failed`, so they can be read without a browser. Use `python3 Tools/build-ipa.py` for an installable IPA and the full **Build JibunKit IPA** workflow for tests.

From a computer, `python3 Tools/compile-check.py` does all of this with one command and needs no commit: it snapshots the working tree, uncommitted and untracked files included, as a commit on a temporary `compile-check/...` branch of `origin`, runs the workflow there, waits, prints the report with the compiler errors as `file:line:col`, and deletes the branch, whether the check passed or not. Your branch and index are not changed. `--draft Notes` (with `--ignore-check`) compiles a draft as below; `--repo OWNER/REPO` chooses another repository.

To compile a [draft](mini-apps.md#moving-an-app-in-with-migrate) with the app, name it: `gh workflow run compile-check.yml --ref <branch> -f draft=Notes`. The run connects the draft only for itself and commits nothing. Add `-f ignore_check=true` to compile it while `check` still reports findings; they are listed with the compile result.

### Launch check in the Simulator

A compile check does not show whether a Feature opens. The **Launch check** workflow (`smoke-test.yml`) builds the app in Debug for the iOS Simulator, starts it once per selected mini app across the selected appearances and locales, waits for main-thread launch readiness, and takes a screenshot:

```bash
gh workflow run smoke-test.yml --ref <branch> \
  [-f draft=Notes -f ignore_check=true] \
  [-f exclude_features=counter,reminder] \
  [-f changed_only=true | -f only_features=notes] \
  [-f appearances=light,dark -f locales=en,ja] \
  [-f variants=light-en,dark-ja -f hang_timeout=30]
```

Runs default to a fast single pass (`appearances=light`, empty `locales`, producing `home.jpg` and `<id>.jpg`). Pass `-f appearances=light,dark -f locales=en,ja` for the full 2×2 appearance/locale matrix (switching the Simulator appearance via `simctl ui appearance` and passing `-AppleLanguages` / `-AppleLocale` per launch without rebooting the Simulator), or `-f variants=light-en,dark-ja` for paired snapshots. Pass `-f exclude_features=...` (`TUIST_EXCLUDED_FEATURES`) to omit excluded Features from the Simulator build, `-f only_features=...` to open only `home` plus specific mini app IDs (or `home` alone), or `-f changed_only=true` to check only mini apps changed since the latest `build-*` tag (falling back to all included mini apps when shared host foundation files changed). When `draft` is set (including from **Migrate App**), the run opens only `home` and that draft.

Its report, printed between the `=== JibunKit import report ===` lines and in the run summary, lists each check as `OK`, `CRASHED`, or `HUNG`. A crash includes its reason and the app's own frames from the Simulator's crash report; a main-thread launch hang (`HUNG`, triggered when the app stays alive past `--hang-timeout` without signaling post-mount readiness) terminates the hung process and includes top main-thread frames sampled on macOS when available. A separate job that runs no repository code attaches the screenshots to a `launch-RUN_ID` prerelease, which the report links to, and keeps only the five newest of them. The Build mini app starts it (**Open Changed Mini Apps in the Simulator**, **Open All Included Mini Apps in the Simulator**, or **Open in the Simulator** on a draft) and shows the screenshots, and the **Migrate App** workflow runs it on the new draft. `Tools/smoke-test.py` does the work and can run on any Mac with a booted Simulator (`--appearances`, `--locales`, `--variants`, `--only`, `--skip-note`, `--plan-targets`, `--hang-timeout`). The app lists mini apps, opens a target, and reports post-mount readiness through `-JibunKitListMiniApps`, `-JibunKitOpenMiniApp`, and `-JibunKitSmokeReady`, which exist only in Debug builds.

It proves only that each first screen opens in the Simulator without crashing or hanging the main thread: it taps nothing, and permission prompts, services and hardware behave differently on a device.

## Sign and install

An unsigned app cannot run on a normal device. Choose a signing and installation path that fits your Apple account and environment:

- Xcode can sign and install a local build on a connected device.
- An organization may use its own supported distribution process.
- SideStore can sign and install a compatible IPA and is the path used for some JibunKit device checks. See the [SideStore example](sidestore.md).
- BariStore (running inside a-Shell / a-Shell mini with a loopback VPN) is also supported by the **Build** mini app via `ashell://` links; see the [BariStore guide](baristore.md) and its [device check record](verification/2026-12-31-baristore-builder-device.md).

SideStore is an example, not part of JibunKit and not a prerequisite for the source project. Follow the installer's own current documentation. Do not commit signing material or account credentials to this repository.

### Crash reports from a device

When JibunKit stops unexpectedly or freezes on a device, iOS usually delivers a MetricKit report the next time it opens. JibunKit keeps the newest 20 under **Manage Mini Apps → Crash Reports**, with the reason and the mini app that was open, and shares each as a JSON file. The report names functions only by binary and offset. The quick build attaches the build's symbol files (`JibunKit-dSYMs.zip`) to its prerelease, and

```bash
python3 Tools/symbolicate-crash.py REPORT.json
```

finds the matching symbol files in the newest `build-` prereleases by their UUIDs and prints the stack with function names, files and lines. It needs `llvm-symbolizer`, which a Swift toolchain includes, or `atos` on macOS; `--dsyms DIR` uses symbol files you already have. A report from a build whose prerelease was already deleted cannot be symbolicated.

Free and paid Apple accounts expose different capabilities and provisioning lifetimes. A successful ad-hoc package, Xcode build, or Simulator run does not prove that every entitlement can be signed or used by a chosen account. CloudKit and APNs are optional in JibunKit 1.0 scope and their live service paths remain unverified.

## Verification boundaries

Keep these results separate:

1. Swift/package tests.
2. Xcode compilation and metadata generation.
3. Simulator system behavior.
4. Signing and installation.
5. Physical-device behavior.
6. Live radio, account, or Apple-service behavior.

Consult [current status](status.md) for the current release and its verification, the [remaining observation boundary](verification/2026-09-19-final-observation-boundary.md), and the relevant dated verification record before making a release claim.
