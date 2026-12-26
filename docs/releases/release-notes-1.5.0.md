# JibunKit 1.5.0

Previous stable release: 1.4.0. This release makes the shared folder work again with SideStore 0.7, and adds a Face ID lock for each mini app, a way back to an earlier build, and a new launcher.

## Before you update

- **Export a backup first.** If SideStore 0.7 signed your current installation, the first launch of 1.5.0 moves the data in use to the shared folder. The original stays, but a build from before 1.5.0 then shows the data as it was at that first launch.
- Install over the existing app. Don't delete it.
- **Derived hosts**: the host now declares `NSFaceIDUsageDescription`. If one of your Features declares different text, the build stops until you state the agreed text in `infoPlistResolutions` and `localizedInfoPlistResolutions`. See [build requirements](../guides/feature-build-requirements.md).

## Shared folder with SideStore 0.7

- SideStore 0.7 stopped recording the renamed App Group in `Info.plist`. JibunKit looked for a folder that doesn't exist, so the share sheet, widget data and mini apps that need the shared folder didn't work. JibunKit now reads the name from its own code signature.
- **Manage Mini Apps → Shared Storage** shows whether the folder opens and what the first launch moved. **Inbox** says so when it can't be read, instead of showing an error number.
- See [SideStore installation](../sidestore.md#first-installation).

## Lock a mini app

- **Manage Mini Apps → Lock** makes a mini app ask for Face ID, Touch ID or the passcode every time it opens, from any route, and hides it in the app switcher. Exporting its backup asks too.
- Its widgets, notifications, search results and shortcut results still show their contents, and the exported file isn't encrypted. See [Locking a mini app](../guides/mini-app-lock.md).

## Launcher

- List and grid views, pinned mini apps, reordering, and sorting by your own order, recent use or name. Mini apps have tinted icons and can show a subtitle or their own SF Symbol.
- The **Open Mini App** shortcut action and the **Mini App Launcher** widget open any mini app. **Add to Home Screen** explains how to make an icon for one mini app with Shortcuts.
- **Backup** can select every mini app at once and shows when you last exported.

## Build from the phone

- **Return to an earlier build**: **Build → Choose Another Build** lists the builds GitHub still keeps and hands the chosen one to SideStore. See [the guide](../../Modules/Builder/README.md#returning-to-an-earlier-build).
- **Build** has a guided setup, a connection test, step progress for running builds, and one sheet for adding a Feature from the catalog, your repositories or a Git URL. It can create a new mini app, copy a failed report for an AI assistant, and show Simulator screenshots full screen.
- Quick builds now raise the build number each time.

## For developers

- `Tools/init-host.py` creates a private derived host with one command. `Tools/jibunkit-feature.py new --template <blank|swiftdata|api>` starts a Feature from a template, and `docs/catalog.json` lists Features to add.
- CI uses Xcode 27.3 with the iOS 27.3 SDK. The deployment target stays iOS 26.0.
- `README.ja.md` and [docs/ai-vibe-coding.md](../ai-vibe-coding.md) are new.

## Verification and limits

Release IPA: 6,617,442 bytes, SHA-256 `bc7cdecb5854b6e8e78ec7eaa90ef72ce3bd01892df6831516caf10ef0ff722b`, built from `4e569a7`.

See the [verification record](../verification/2026-12-26-1.5-release.md).

- **Checked on an iPhone (2026-12-26)** in the owner's derived host, signed with SideStore: the shared folder opens and the data was moved, returning to an earlier build of the same code, and the lock with Face ID. The owner reported the lock and the move as OK without describing each step.
- **Not checked on a device**: this release's own IPA; sharing into JibunKit and widget data after the shared-folder fix; opening a locked mini app from a notification, widget or shortcut; the cover over a sheet; a mini app's own symbol. The launcher and the new Build screens have no separate device record.
- The limits listed for 1.4.0 remain, such as one-time and visit location monitoring, and notification silencing by the Focus filter.
