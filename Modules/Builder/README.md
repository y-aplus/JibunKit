# Build

A mini app that builds this JibunKit's IPA from the phone. It starts the repository's **Build IPA (quick)** workflow (`.github/workflows/quick-ipa.yml`) through the GitHub API, follows the run and hands the IPA to SideStore (through a shortcut), to BariStore (through an `ashell://` link), or to another app through the share sheet. It never opens GitHub in a browser.

## Set up

When unconfigured, **Build** displays a guided setup checklist:

1. Create your private derived repository (for example with `python3 Tools/init-host.py --repo OWNER/REPO`).
2. Enter `OWNER/REPO` and branch (default `main`), then tap **Create a Token on GitHub** (**Actions: Read and write**, **Contents: Read-only**, scoped to that repository only).
3. Paste the token and tap **Save**. Open **Settings → Test Connection & Workflows** to verify branch access and workflow presence.

To create the token on another device, open `https://github.com/settings/personal-access-tokens/new?name=JibunKit+Build&actions=write&contents=read` and choose the same settings.

The token is kept in the Keychain under this Feature's own service; the repository and the last build in the host's shared defaults under its own key. Deleting the Feature's data in **Manage Mini Apps** removes both, the downloaded IPA and its notification.

## Use

Tap **Build the IPA**. While running, Builder shows live GitHub Actions step progress (for example `3/6 · Generate and build`) alongside the elapsed timer. The app may be closed while GitHub builds, which usually takes a few minutes. If you allow it, a notification a few minutes later reminds you to come back; it is sent at the expected time, not when GitHub finishes, so the build may still be running.

Choose your signing tool in **Settings → Installer**:

### SideStore (default)

When the run has finished, tap **Install with SideStore**. If this phone has not downloaded the build's IPA yet, Build downloads it in the foreground first and then hands off to Shortcuts.

**Install with SideStore** runs a shortcut named **Install JibunKit** (in Japanese, **JibunKitをインストール**), which you make once in the Shortcuts app:

1. Make a new shortcut with that name.
2. In the search field at the bottom, search for JibunKit and add **Get the Built JibunKit IPA**. It returns the downloaded IPA of the last build requested in Build (or follows the build and downloads it as a fallback when the shortcut is started directly without opening Build first). It stops with a message when nothing is set up, the build has not finished or it failed. Its text is English in every language.
3. Search for SideStore and add its **Install** action (**Install IPA File**). Touch and hold its IPA File and choose the first action's result; tapping IPA File only opens the Files picker. When connected, the Install action shows **Get the Built JibunKit IPA** under it.

The shortcut can also be run on its own, from the Home Screen or Siri, once a build has been requested. Because Build launches `shortcuts://run-shortcut` without `x-error`, Shortcuts and SideStore stay on screen to show native errors (such as VPN errors); if the shortcut has not been created yet, returning to Build opens the setup guide automatically (it is also available from **Settings**).

### BariStore (a-Shell)

Select **BariStore** under **Settings → Installer** (and optionally choose **a-Shell App**: `Auto` uses `ashell://`, `a-Shell` uses `ashellplus://`, and `a-Shell mini` uses `ashellmini://`).

When the run has finished, tap **Install with BariStore**. Build requests the release asset's short-lived, token-free HTTPS redirect URL from GitHub and opens `ashell://baristore%20open%20ipa.<base64url>`. BariStore downloads the IPA directly and shows its install screen—no Shortcut is needed, and your GitHub token is never sent to BariStore. See [docs/baristore.md](../../docs/baristore.md).

### Share sheet

Without either handoff, tap **Download the IPA**, then **Share the IPA**. In the 2026-10-12 device check SideStore was listed in the share sheet but tapping it did nothing; choosing **Save to Files** and adding the IPA with SideStore's **+** button (or BariStore's Files picker) installed it.

The quick build runs no tests. A failed run shows a link to its page on GitHub.

## Newer builds

An IPA built on GitHub records the run that built it and its commit in the app's Info.plist (`JibunKitBuildRunID` and `JibunKitBuildCommit`, written by `Tools/package-ipa.sh`). Each time the screen opens, Build looks for a `build-RUN_ID` prerelease with an IPA that a later successful run of the branch in the settings published, for example a build started from a computer with `python3 Tools/build-ipa.py`. When it finds one, **Install with SideStore** / **Install with BariStore** and **Download the IPA** use it directly.

An app built elsewhere, such as from Xcode, has no run ID, and Build does not look. Nothing runs in the background, and iOS does not let the app replace itself: installing stays a step in SideStore, BariStore, or AltStore.

## Returning to an earlier build

When a new build turns out to be broken, tap **Choose Another Build**. It lists the builds of the branch that GitHub still keeps, with the date, the first line of the commit message and the commit, and marks the installed and the selected one. The workflow keeps the five newest `build-` prereleases, so older ones cannot be chosen.

1. Export a backup first, from **Backup** in the mini app list. An earlier build may not read data that a newer one saved, for example after a Feature changed its stored format.
2. Choose the build and tap **Download and Use**. If the download fails, the previous choice and its IPA stay.
3. Tap **Install with SideStore** or **Install with BariStore**. Install over the current app; deleting the app deletes its data.

Build then keeps the chosen build and does not offer the builds you went back from. It offers a build again once one newer than those is published. To return to a skipped build, choose it in the same list. A build made before this function was added does not know about the choice, so its Build screen offers the newest build again.

This changes only the app on this phone. The branch on GitHub still has the change that broke it, so the next build includes it unless you fix or revert it there.

Checked on an iPhone on 2026-12-26: SideStore installed a lower build number over a higher one and the data stayed. Both builds had the same code, so this does not cover data in a changed format ([record](../../docs/verification/2026-12-26-earlier-build-device.md)).

## Choosing apps to include

Open **Apps & Features** to toggle which Features (including the bundled **Counter** and **Reminder** samples, and connected Features under `Modules/`) are included in the next build. **Builder** stays enabled so this device can continue requesting builds. Selections are saved on the device and passed to **Build IPA (quick)** via `exclude_features` (`TUIST_EXCLUDED_FEATURES`) without committing changes to the repository. From a computer, pass `--exclude counter,reminder` to `python3 Tools/build-ipa.py`.

## Upstream changes

When the repository in the settings is not the upstream itself, Build shows under **Upstream** how many of the upstream's commits the repository does not have yet, the upstream's latest release and a link to the changes on GitHub. It compares each time the screen opens, so nothing runs in the background. The upstream is public JibunKit, `y-aplus/JibunKit`, unless **Upstream** in the settings names another `OWNER/REPO`; its `main` branch is compared.

A derived repository is not a GitHub fork, so GitHub cannot compare the two directly. Build lists the upstream's 100 newest commits and asks which of them the repository has, with a binary search over that list; this assumes the upstream's branch only grows, as JibunKit's does. With none of the 100 merged it says more than 100. The token reads the public upstream with the read access every fine-grained token has to public repositories.

When unmerged changes are present, tap **Sync Upstream** to start the repository's **Sync Upstream** workflow (`.github/workflows/sync-upstream.yml`) on the configured branch against the configured upstream. It runs a fast trial merge first, verifies the merged app in the iOS Simulator in a read-only job, and pushes the merge commit only when verification passes; Builder follows the run, shows the **Report** (including any merge conflicts or verification errors), and refreshes the upstream status when it finishes. Then build the IPA to install the update.

When upstream updates files under `.github/workflows/`, GitHub Actions' default token cannot push workflow changes; add a fine-grained token with **Contents: Read and write** and **Workflows: Read and write** as repository secret `JIBUNKIT_WORKFLOW_TOKEN`, or run `python3 Tools/sync-upstream.py --push` from a computer ([Updating](../../docs/updating.md#syncing-upstream-automatically-toolssync-upstreampy-and-actions)).

## Import Features from other repositories

Under **Apps & Features**:

- **Add an App or Feature** opens a three-tab sheet:
  - **Catalog**: Browse curated Features from [docs/catalog.json](../../docs/catalog.json) and import with one tap.
  - **My Repos**: Pick from GitHub repositories accessible to your token.
  - **Git URL**: Enter any `OWNER/REPO` or Git URL and tap **Inspect Repository Type** so Builder detects whether it is already a JibunKit Feature (ready to **Import**) or a standard iOS app (ready to **Migrate the App** as a safe draft or **Check Compatibility**). Branch, subdirectory path, and `Modules/` name stay tucked under **Advanced Options**.
- **Create a New Mini App** starts `.github/workflows/new-feature.yml` (`Tools/jibunkit-feature.py new --template <blank|swiftdata|api>`) to scaffold and connect a new starter under `Modules/<Name>` on GitHub—ready for AI coding right away.
- **Structured Reports, Copy for AI, and Fullscreen Screenshots**: Workflow results highlight errors, warnings, and verdicts in a scannable card alongside a **Copy for AI** button (copies a ready-to-paste fix prompt for coding agents) and a direct **Connect** button for successful drafts. Tapping any Simulator screenshot opens a fullscreen swipeable gallery, and **Include Dark Mode** / **Include Japanese and English** toggles control multi-variant Simulator previews.

The imported Features are listed from the branch's `JibunKitImports.json`. Tap one to **Update** it to the newest commit of its recorded branch or tag, or to **Remove** it. To delete the data a Feature saved on the phone, do that in **Manage Mini Apps** before installing a build without it.

When the tool stops, for example because the Feature collides with another one or an update conflicts with your own edits, nothing is committed and the report says why. Resolve it on a computer with the same tool. The import never runs code from the other repository; that code runs when you build.

A private repository can be read only after you add a read-only token as the secret `JIBUNKIT_READ_TOKEN` ([how](../../docs/mini-apps.md#private-repositories)).

To see what a repository that is not a JibunKit Feature yet, such as an ordinary iOS app, would need to become one, enter it in the same form and tap **Check Compatibility**. Builder starts the **Check Compatibility** workflow (`.github/workflows/check-compatibility.yml`), which runs `python3 Tools/jibunkit-feature.py inspect` and commits nothing. Its **Report** gives a verdict and lists what cannot come into JibunKit, what needs manual or mechanical changes, and what may not work with free signing ([details](../../docs/mini-apps.md#checking-a-repository-first)).

To move such an app in, also enter a name under `Modules/` and tap **Migrate the App**. The **Migrate App** workflow runs `python3 Tools/jibunkit-feature.py migrate`, commits the result to the branch as a draft, which does not change builds, and opens it in the iOS Simulator; this takes about fifteen minutes. The **Report** shows what changed, what is still to change and the compile errors, or, when it compiles, whether it opened, with a screenshot. Drafts are listed under the imported Features: **Connect** starts the **Connect Draft** workflow, which compiles the app with the draft and connects it only when that passes and `check` reports nothing; **Open in the Simulator** runs the Launch check with the draft connected for that run only; **Open the Report on GitHub** shows its `MIGRATION.md`; **Remove** deletes it ([details](../../docs/mini-apps.md#moving-an-app-in-with-migrate)).


Under **Apps & Features**, **Open Changed Mini Apps in the Simulator** and **Open All Included Mini Apps in the Simulator** start the **Launch check** workflow (`.github/workflows/smoke-test.yml`) on the branch, passing your active **Included in Build** exclusions (`exclude_features`). **Open Changed Mini Apps in the Simulator** (`changed_only=true`) checks only the mini app list and mini apps whose sources changed since the latest `build-*` tag (falling back to all included mini apps when shared host foundation files changed), while **Open All Included Mini Apps in the Simulator** checks every included mini app; a draft row's **Open in the Simulator** checks only the mini app list and that draft. Builder shows the screenshots under the report so a mini app that stops at launch or shows an empty screen is found before you install the IPA ([details](../../docs/build.md#launch-check-in-the-simulator)). It commits nothing.

## Boundaries

- The token can start workflows in the selected repository. Anyone who can use the unlocked phone can use it through this Feature.
- The build attaches the IPA to a `build-RUN_ID` prerelease. The workflow keeps the five newest `build-` prereleases and deletes older ones, so download an IPA you want to keep.
- Builder needs no capability, entitlement or background mode. It follows a build only while it is open or while the shortcut runs.
- The Shortcuts action works only while Build is turned on in **Manage Mini Apps**.
- The Import Feature, Migrate App, Connect Draft and Sync Upstream workflows can push to the branch they run on. Starting them needs the same token permissions as a build. Code from another repository or upstream is compiled only in read-only jobs.

## Develop

The GitHub client, build tracking and string tables are portable and tested on Linux and macOS:

```bash
swift test --package-path Modules/Builder
```

The example app keeps its settings in memory only: `tuist generate --path Modules/Builder --no-open` on macOS.
