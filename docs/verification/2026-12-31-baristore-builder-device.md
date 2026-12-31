# Builder BariStore handoff: device check

Function: **Build → Settings → Installer → BariStore** and **Install with BariStore** ([BariStore guide](../baristore.md), [Builder README](../../Modules/Builder/README.md)), source `95205f3`.

## Before the device check

- `BuilderFeatureTests`: 65 tests, 0 failures (Swift 6.4.3, Linux), including `ashell://` / `ashellplus://` / `ashellmini://` Base64url encoding, GitHub 302 redirect resolution without forwarding the token, and `BuilderState` backward compatibility.
- `Tools/tests`: 266 tests, 0 failures.
- `compile-check.yml` run [52886114441](https://github.com/y-aplus/JibunKit/actions/runs/52886114441): passed (iOS Debug, unsigned).

## Device check (2026-12-31)

The owner merged `95205f3` into their private derived host (`build-52886612335`) and tested on their physical iPhone using a-Shell, BariStore, and LocalDevVPN:

- Before updating, the owner confirmed that JibunKit installed via BariStore (keeping extensions with the main profile; 3 App IDs consumed for the app plus Widget and Share extensions) had working Shared Storage.
- After installing `build-52886612335` via BariStore, the owner set **Build → Settings → Installer** to **BariStore** (with **a-Shell App** on **Auto**) and tapped **Install with BariStore**.
- BariStore opened with the temporary `https://release-assets.githubusercontent.com/...` URL resolved from the private repository's release asset and completed reinstalling the IPA over the app without a Shortcuts workflow.

## Not covered

- The iPhone model and exact iOS, a-Shell, and BariStore versions were not recorded.
- Post-reinstall checks of Shared Storage, widgets, Share sheet, notifications, and `baristore refresh` were not separately recorded in this run.
- Only the **Auto** (`ashell://`) scheme and LocalDevVPN were exercised; explicit `ashellplus://` / `ashellmini://` schemes and Clash Mi were not tested here.
