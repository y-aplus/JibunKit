# AI & Vibe-Coding Guide

JibunKit is designed to work smoothly with AI coding agents (Claude Code, Codex, Cursor, Antigravity, etc.) so you can build, migrate, and maintain personal iOS mini apps without breaking the rest of your host.

## The GUI + AI Loop (No Mac Required)

1. **Create a starter from your phone**: In JibunKit, open **Build → Apps & Features → Create a New Mini App**, pick a name (e.g. `HabitTracker`) and a starter template (`Blank`, `SwiftData Storage`, or `API Client`). Builder generates `Modules/HabitTracker` on GitHub and wires it cleanly.
2. **Ask your AI agent to implement the feature**: Open your private derived host repository in your AI tool. The repository already includes [AGENTS.md](../AGENTS.md) so the agent automatically knows JibunKit's boundaries (stay inside `Modules/<Name>/`, keep host files untouched, use owner-scoped storage).
3. **Verify before building an IPA**:
   - Fast local checks (any OS with Python 3):
     ```bash
     python3 Tools/jibunkit-feature.py sync --check
     python3 Tools/jibunkit-feature.py check Modules/HabitTracker
     ```
   - Cloud iOS compile check without committing:
     ```bash
     python3 Tools/compile-check.py
     ```
   - Or from your phone: **Build → Apps & Features → Open Changed Mini Apps in the Simulator**.
4. **Fix errors with one tap**: When a migration or launch check reports errors, tap **Copy for AI** on the report card in Builder and paste it directly into your AI chat.
5. **Build and install**: Tap **Build the IPA** in Builder, watch step-by-step progress, and tap **Install with SideStore**.

## Ready-to-Use Prompts

### Build a new mini app from scratch

```text
Read AGENTS.md and docs/mini-apps.md first.
Create a new JibunKit mini app under Modules/HabitTracker (or edit the scaffolded one) using the swiftdata template pattern:
- Store all data under MiniAppFiles.shared(context:) so it stays isolated from other mini apps.
- Wrap iOS-only SwiftUI files in #if os(iOS) so macOS CI builds cleanly.
- Provide a clean SwiftUI UI for adding, checking off, and viewing daily habits.
- Keep host files untouched; run `python3 Tools/jibunkit-feature.py sync --check` and `python3 Tools/jibunkit-feature.py check Modules/HabitTracker` when done.
```

### Finish migrating an existing iOS app draft

```text
Read AGENTS.md and Modules/<Name>/MIGRATION.md.
Resolve every remaining item in MIGRATION.md and any findings reported by `python3 Tools/jibunkit-feature.py check Modules/<Name>`.
Then run `python3 Tools/compile-check.py --draft <Name>` to verify iOS compilation.
Once compilation and `check` both pass cleanly, run `python3 Tools/jibunkit-feature.py connect <Name>`.
```

### Add a widget or App Intent to a mini app

```text
Read AGENTS.md, docs/guides/package-static-widgets.md, and docs/guides/package-app-intents.md.
Add a standalone widget product `<Name>Widgets` and shared model target `<Name>Shared` to Modules/<Name>/Package.swift, declare it in Modules/<Name>/JibunKitFeature.json, and run `python3 Tools/jibunkit-feature.py sync`.
```

## Saving GitHub Actions Free-Tier Minutes (Private Repos)

On private repositories, GitHub Actions deducts each job's cost from a monthly included amount. As of December 2026 that is **$12 on GitHub Free** and $18 on GitHub Pro ([included usage](https://docs.github.com/en/billing/concepts/product-billing/github-actions)). A standard macOS runner costs $0.062 per minute and a standard Linux runner $0.006 ([runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing)), so $12 covers about 193 macOS minutes, or roughly 21–32 IPA builds of 6–9 minutes if nothing else runs. Each job is rounded up to a whole minute. Public repositories use standard runners for free. To stay comfortably within the included amount:

| Action | Runner | Typical Cost | When to use |
| --- | --- | --- | --- |
| `jibunkit-feature.py check` / `sync --check` | Local (0 CI min) | Free | After every edit |
| `Import Feature` / `New Feature` / `Check Compatibility` | `ubuntu-latest` (Linux) | ~1 min | Anytime |
| `Compile check` (`Tools/compile-check.py`) | `xcode-27` (macOS) | ~4–6 min | Check Swift compiler errors before building an IPA |
| `Open Changed Mini Apps in the Simulator` (Light only) | `xcode-27` (macOS) | ~5–8 min | Verify changed screens quickly |
| `Build the IPA` (`quick-ipa.yml`) | `xcode-27` (macOS) | ~6–9 min | When ready to install on your iPhone |
| Full matrix (Dark + EN/JA + All apps) | `xcode-27` (macOS) | ~10–15 min | Before a milestone or big UI change |

Tips:
- Run `python3 Tools/jibunkit-feature.py check` locally before every cloud run.
- Keep **Include Dark Mode** and **Include Japanese and English** off for everyday Simulator previews; enable them when verifying visual polish.
- Exclude unused sample Features (`counter`, `reminder`) in **Build → Apps & Features** to shrink builds and Simulator runs.
- Batch multiple small feature tweaks into one IPA build instead of building after every single commit.
