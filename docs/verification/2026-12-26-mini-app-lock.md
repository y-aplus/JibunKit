# Mini-app lock: checks (R15-9)

Function: **Manage Mini Apps → Lock** ([guide](../guides/mini-app-lock.md)). Source `1f02e13`; its last commit changes only the UI test.

## Automated

- `build-ios.yml` run [51899368230](https://github.com/y-aplus/JibunKit/actions/runs/51899368230): the package tests passed on macOS, including 8 in `MiniAppLockTests` for unlock, cancel, failure, locking again and a late answer.
- `smoke-test.yml` run [51899370461](https://github.com/y-aplus/JibunKit/actions/runs/51899370461): the bundled mini apps still opened (light, ja).
- `MiniAppLockUITests` run [51901453920](https://github.com/y-aplus/JibunKit/actions/runs/51901453920), iOS Simulator: passed. It turns the lock on and off and opens Counter from the list, after leaving it, after JibunKit was in the background, from a link that starts the app, and after a restart. Counter's content was absent each time before the unlock, and the app switcher showed the cover. **A Debug build answered in place of Face ID.** After the cold link nobody answered, so opening the linked page after an unlock was not covered.

## Device check (2026-12-26)

The owner merged the source into their derived host, signed it with SideStore and installed it over the previous build. They were asked to turn the lock on, open the mini app with Face ID, look at the app switcher, return from the Home Screen, fail Face ID on purpose and use the passcode, and look at the `Migration` line of [the shared folder](2026-12-26-shared-folder-device.md). They reported the check as OK, without describing each step.

## Not covered

- Opening from a notification, a Spotlight result, a widget, a quick action or a shortcut. They select the mini app through the same code as a link.
- The cover over a sheet that a mini app presents, several iPad windows, Touch ID, and a device without a passcode.
- The question before exporting a backup.
