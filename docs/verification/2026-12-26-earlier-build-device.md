# Returning to an earlier build: device check (R15-7)

Function: **Build → Choose Another Build** ([guide](../../Modules/Builder/README.md#returning-to-an-earlier-build)), source `aa54314`.

## Before the device check

- `BuilderFeatureTests`: 62 tests, 0 failures (Swift 6.4.3, Linux).
- `compile-check.yml` run [51792380070](https://github.com/y-aplus/JibunKit/actions/runs/51792380070): passed.
- `smoke-test.yml` run [51792781154](https://github.com/y-aplus/JibunKit/actions/runs/51792781154): the home and Build screens opened (iPhone 17, iOS 27.2 Simulator, light, en/ja). Build was not configured there, so the list of builds was not shown.

## Device check (2026-12-26)

The owner merged `aa54314` into their derived host and built it twice from one commit with the same excluded Features. Build numbers and run IDs were read from the IPAs:

| Build | `CFBundleVersion` | Run ID |
| --- | --- | --- |
| Newer, installed first | 20.40 | 51878882504 |
| Earlier, chosen afterwards | 20.39 | 51878871780 |

On their iPhone the owner installed the newer build, changed data in a mini app, chose the earlier build and installed it with SideStore over the app.

- The changed data remained.
- Build showed **Earlier build selected**.
- The owner was asked to approve the merge only if the list marked the earlier build **Installed** and Build did not offer the newer one, and approved it. They did not describe those two points separately.

## Not covered

- Both builds had the same code, so this does not show that an earlier build can read data in a newer format.
- The iPhone model and the iOS and SideStore versions were not recorded.
- Choosing a build that GitHub deletes before the download was checked only by unit test.
