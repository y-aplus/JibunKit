# Shared folder with SideStore 0.7: device check

Function: finding the App Group by its signed name and moving data into the shared folder ([behavior](../sidestore.md#first-installation)), and **Manage Mini Apps → Shared Storage**. Source `6965cd9`.

## Before the device check

- `build-ios.yml` run [51885413959](https://github.com/y-aplus/JibunKit/actions/runs/51885413959): 465 tests, 2 skipped, 0 failures.
- `smoke-test.yml` run [51885416561](https://github.com/y-aplus/JibunKit/actions/runs/51885416561): the home, Build, Counter and Reminder screens opened in the Simulator (light, ja).

## Device check (2026-12-26)

The owner merged the source into their derived host, signed it with SideStore and installed it over a build that couldn't open the shared folder. **Shared Storage** reported, before and after:

| Line | Before | After |
| --- | --- | --- |
| Group | the logical name | the logical name plus the suffix |
| Available | no | yes |
| Info.plist groups | none | none |
| Settings in the app's own folder | 142,560 bytes | 145,893 bytes |
| Settings in the shared folder | no file | 25,260 bytes |
| Migration | (not shown yet) | done |

The app and both extensions were signed with the same renamed group. `done` is reported only after every copied setting was read back and matched the original.

The shared settings are smaller than the original. The likely cause is that two Features of that host keep a history in the settings only while the shared folder is unavailable, and move it to a file there at their next save. The contents of the files were not inspected.

## Not covered

- The owner reported the result as OK, without listing which mini apps' data they looked at.
- The next launch, which should report `already done`, was not reported.
- The share sheet and widget data were not tried.
- A failed copy, older data in the shared settings, and going back to an earlier build and updating again were checked only by unit test.
