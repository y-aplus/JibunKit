# Installing and updating with BariStore

[BariStore](https://barismd.github.io/BariStore/) is an optional on-device signing and installation tool that runs inside [a-Shell](https://apps.apple.com/app/id1473805438) or [a-Shell mini](https://apps.apple.com/app/id1543537943) with a loopback VPN. Like [SideStore](sidestore.md), it is not provided by Apple or JibunKit, and JibunKit does not depend on a single installer.

Release status and verified boundaries are tracked in [status.md](status.md). A physical-device check of **Build → Install with BariStore** and Shared Storage under BariStore was recorded on 2026-12-31 in [2026-12-31-baristore-builder-device.md](verification/2026-12-31-baristore-builder-device.md); read that record for exact boundaries and unobserved conditions.

## Prerequisites

Follow the [official BariStore installation instructions](https://barismd.github.io/BariStore/) to set up:

1. **a-Shell** or **a-Shell mini** from the App Store.
2. A **loopback VPN** configured per the BariStore guide (currently **Clash Mi**, or **LocalDevVPN** if you already have it installed; LocalDevVPN is no longer on the App Store).
3. **BariStore** installed inside a-Shell and paired with your device. On iOS versions below iOS 27, BariStore's docs note that initial pairing requires a pairing file created once on a computer.

## First installation

1. Obtain `JibunKit.ipa` from a GitHub Release or from `python3 Tools/build-ipa.py` ([build guide](build.md#build-an-ipa-with-one-command)). Do not use an outer Actions artifact ZIP directly.
2. Connect your loopback VPN on the iPhone.
3. Open BariStore in a-Shell, import `JibunKit.ipa` from Files (or via link), and sign/install it with your Apple Account.
4. Launch JibunKit and check **Manage Mini Apps → Shared Storage** to confirm that iOS opened the App Group container for the app and its extensions.

BariStore preserves `com.apple.security.application-groups` with your team suffix and records `ALTAppGroups` in `Info.plist`, which matches JibunKit's `SharedGroupResolver` (and JibunKit 1.5.0+ also reads the signed group directly from the app's code signature). Never commit a device- or account-specific Team ID.

## Updating from the Build mini app

Once JibunKit is installed and **Build** is configured:

1. Open **Build → Settings → Installer** and choose **BariStore**.
2. If you have both **a-Shell** and **a-Shell mini** installed, set **a-Shell App** to the one running BariStore (`ashellplus://` for a-Shell, `ashellmini://` for a-Shell mini); otherwise leave it on **Auto** (`ashell://`).
3. After a build finishes (or when **Build** detects a newer build on your branch), connect your loopback VPN and tap **Install with BariStore**.

**Build** asks GitHub for the release asset's short-lived storage redirect URL (without forwarding your GitHub token) and opens:

```text
ashell://baristore%20open%20ipa.<base64url>
```

BariStore downloads the IPA directly and shows its confirmation/install screen. No Shortcuts workflow is needed, and your GitHub token is never sent to BariStore.

If you prefer passing a local file instead, tap **Download the IPA** → **Share the IPA** → **Save to Files**, then open the saved `JibunKit.ipa` inside BariStore.

## Overwrite update

To preserve feature data, do not delete JibunKit before installing an update. Install the new IPA over the existing app and keep:

- app bundle ID: `com.jibunkit.app`
- widget bundle ID: `com.jibunkit.app.Widget`
- App Group: `group.com.jibunkit.shared`

Before rolling back to an earlier build with **Build → Choose Another Build**, export a backup from **Backup** in the mini app list first.

## Refresh signing

Free Apple Account signatures expire after 7 days. With the loopback VPN connected on Wi-Fi, refresh JibunKit from BariStore's **My Apps**, or run `baristore refresh` in a-Shell (which can be automated with iOS Shortcuts per [BariStore's Shortcuts guide](https://github.com/barismd/BariStore/blob/main/docs/shortcut.md)). If you normally keep another VPN connected (such as Tailscale), add a **Set VPN: Connect** action at the end of the Shortcut to reconnect it after `baristore refresh` finishes.

## App slots, identifiers, and extensions

Because BariStore runs inside a-Shell (an App Store app), it does not consume one of a free Apple Account's three active sideloaded app slots; JibunKit consumes one active-app slot regardless of how many mini apps are built into it. Apple's free-account limits (active apps, weekly App IDs, and 7-day signing) still apply.

The normal IPA includes the main app plus Widget and Share extensions. BariStore offers profile options for extensions; inspect BariStore's own UI and **Manage Mini Apps → Shared Storage** after installation to verify that extensions share the same App Group.

## Boundaries

- Do not assume SideStore device evidence proves identical behavior under BariStore. Verify first install, overwrite update, refresh, Shared Storage, widgets, Share sheet, and notifications on your device after migrating.
- Never commit certificates, pairing files, Team IDs, or GitHub tokens to the repository.
