# JibunKit

**Put all your personal iOS apps inside one native SwiftUI host—no Mac required for daily builds.**

[日本語クイックスタート (README.ja.md)](README.ja.md) · [AI / Vibe-Coding Guide](docs/ai-vibe-coding.md) · [Current Status](docs/status.md) · [Latest Release IPA](https://github.com/y-aplus/JibunKit/releases/latest)

---

## Why JibunKit?

If you build personal iOS apps—especially with AI coding agents like Claude Code, Codex, Cursor, or Antigravity—you hit the same walls quickly:

- **Free Apple Account / SideStore 3-app slot limit**: Combine as many personal SwiftUI mini apps as you want inside **one** app slot.
- **No Mac needed for builds or updates**: Build your IPA in GitHub Actions directly from the in-app **Build** GUI on your iPhone, preview every mini app in the cloud iOS Simulator, and install with one tap via SideStore.
- **Keep real iOS capabilities without collisions**: Widgets, Shortcuts, App Intents, Spotlight, Focus filters, Share/Action extensions, notifications, camera, audio, location, BLE, and selective backup/restore stay cleanly isolated per mini app.
- **Bring existing apps or start from templates**: Import community Features from a catalog, convert ordinary Xcode/SwiftUI repos automatically with **Migrate**, or scaffold a new Blank / SwiftData / API starter right from the phone.

```mermaid
flowchart LR
    A["Build or Generate a Feature<br/>(Builder GUI / AI Agent / Xcode)"] --> B["Your Private GitHub Repo<br/>(Modules/&lt;Name&gt;)"]
    B --> C["GitHub Actions (xcode-27)<br/>Simulator Preview &amp; Release IPA"]
    C --> D["JibunKit on iPhone<br/>(One SideStore Slot + Launcher Widgets)"]
```

JibunKit is intended for people who own the source of the features they add. It compiles normal Swift packages at build time—it is not a runtime plug-in loader or an IPA store.

---

## Quick Start

### 1. Create your private host repository (one command)

With Git, Python 3, and [GitHub CLI (`gh`)](https://cli.github.com/) signed in:

```bash
python3 Tools/init-host.py --repo OWNER/my-jibunkit --build
```

This creates a private repository `OWNER/my-jibunkit`, configures `upstream` (`y-aplus/JibunKit`) and `origin`, pushes `main`, triggers your first IPA build in GitHub Actions, and prints a direct link to create your fine-grained GitHub token.

Prefer manual Git setup? See [Build, sign, and install](docs/build.md#create-a-private-derived-host).

### 2. Install on iPhone and connect **Build**

1. Install the built `JibunKit.ipa` (or start with the [latest release IPA](https://github.com/y-aplus/JibunKit/releases/latest)) using SideStore, AltStore, or Xcode ([SideStore guide](docs/sidestore.md)).
2. Open the **Build** mini app in JibunKit and follow the in-app setup steps: enter `OWNER/REPO`, tap **Create a Token on GitHub**, paste the token, and tap **Save**.
3. Run **Test Connection & Workflows** in **Settings** to confirm everything is green.

### 3. Add, migrate, or create mini apps from the GUI

Inside **Build → Apps & Features**:

- **Add an App or Feature**: Browse the [curated catalog](docs/catalog.json), pick from **My Repos**, or paste any Git URL—Builder detects whether it is already a JibunKit Feature or a standard iOS app to migrate as a safe draft.
- **Create a New Mini App**: Pick a name and starter template (`Blank`, `SwiftData`, or `API Client`) to generate `Modules/<Name>` on GitHub—ready for AI coding right away.
- **Simulator Preview**: Preview changed or all mini apps (with optional Dark Mode and English/Japanese variants) and zoom into screenshots before installing.
- **Copy for AI**: If a migration or build reports an issue, tap **Copy for AI** on the report card to paste a ready-made fix prompt into your coding agent.

From a computer (Windows, Linux, or macOS):

```bash
python3 Tools/jibunkit-feature.py new --name Notes --template swiftdata
python3 Tools/compile-check.py   # fast cloud compile check without committing
python3 Tools/build-ipa.py       # build IPA in Actions (auto-detected in the Build mini app)
```

See [Adding a feature](docs/mini-apps.md) and [AI & Vibe-Coding Guide](docs/ai-vibe-coding.md) for the full workflow.

---

## Daily Launcher Experience

- **Customizable Home Screen**: Switch between List and Grid views, pin favorites, drag to reorder, or sort by Recently Used / Name.
- **One-Tap Launch Anywhere**: Use the built-in **Open Mini App** App Intent (Shortcuts, Siri, Action Button, Home Screen bookmarks) and the configurable **Mini App Launcher** widget on your Home Screen or Lock Screen.
- **Per-Feature Management & Backup**: Enable, disable, delete data, manage per-feature consent, view MetricKit crash reports, and export/restore backups selectively or all at once.

---

## What the Host Provides

- Stable feature IDs and owner-scoped storage, files, notifications, routes, and system registrations.
- Feature lifecycle and shutdown boundaries for tasks and shared native resources.
- Per-feature management, consent, removal, backup, and restore integration.
- Host composition for navigation, widgets, App Intents, Spotlight, quick actions, icon badges, incoming files, background work, media, location, Bluetooth, multiple windows, and other adopted system surfaces.
- Phone-driven upstream sync (**Sync Upstream**) and automated validation workflows.

These are cooperative APIs, not a security sandbox for arbitrary Swift code. Read [Compatibility and stable identities](docs/compatibility.md) before changing IDs, bundle identifiers, App Groups, storage keys, routes, or backup schemas.

---

## Release Status & Verification Boundaries

The latest release and its IPA are on [GitHub Releases](https://github.com/y-aplus/JibunKit/releases/latest). [Current status](docs/status.md) states the release, its verification, and what remains unobserved; other documents link there instead of repeating the version.

CloudKit and APNs integrations are optional and depend on paid signing and Apple services; their live service paths have not been verified. Absence of a measurement is never reported as success.

English is the primary language for current user and contributor documentation, alongside the [Japanese Quick Start](README.ja.md). Historical evidence and some maintainer process documents remain in Japanese to preserve their original context.

## Documentation

- [Japanese Quick Start](README.ja.md) — 日本語での導入・GUIビルドガイド。
- [AI & Vibe-Coding Guide](docs/ai-vibe-coding.md) — building and fixing mini apps with AI coding agents.
- [Build mini app (Builder)](Modules/Builder/README.md) — phone-first builds, catalog, migration, diagnostics, and upstream sync.
- [Adding a feature](docs/mini-apps.md) — package, definition, registration, ownership, migration, and validation.
- [Build, sign, and install](docs/build.md) — one-command host init, GitHub Actions, local Xcode/Tuist, and Actions-minutes tips.
- [SideStore guide](docs/sidestore.md) — installing, overwriting, and refreshing with SideStore.
- [Current status](docs/status.md) — stable release, verified boundaries, and explicitly unobserved conditions.
- [Roadmap](docs/roadmap.md) — milestones, demand-driven scope, and device verification batches.
- [Feature guides](docs/guides/) — focused integration contracts for Apple system surfaces.
- [Compatibility](docs/compatibility.md) — public API and persisted identity rules.
- [Updating a customized checkout](docs/updating.md) — keeping personal features separate from upstream changes.
- [Contributing](CONTRIBUTING.md) — changes to JibunKit itself.
- [Security policy](SECURITY.md) — private vulnerability reporting.
- [Changelog](CHANGELOG.md) — user-visible history and release state.

## License

JibunKit is available under the [MIT License](LICENSE). Apple SDKs, signing services, and third-party tools keep their own terms. See [third-party notices](THIRD_PARTY_NOTICES.md). This repository does not include Apple SDKs, signing keys, provisioning profiles, or device credentials.
