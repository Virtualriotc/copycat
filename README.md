<p align="center">
  <img src="docs/copycat-icon.png" alt="Copycat" width="108" height="108" />
</p>

<h1 align="center">Copycat</h1>

<p align="center">
  <strong>One calm, native macOS inbox for your coding agents, Microsoft Teams, and Outlook.</strong><br/>
  Pure native Swift 6.2+ + SwiftUI + AppKit + SQLite WAL/FTS5 — zero Electron, zero WKWebView, ~7 MB app bundle, ~45–50 MB live physical RAM.
</p>

<p align="center">
  <img src="docs/screenshots/01-inbox-light.png" alt="Copycat All Inbox" width="100%" />
</p>

---

## Why Copycat?

Switching between coding agent terminals, Microsoft Teams chats/channels, and Outlook emails destroys deep focus. **Copycat** puts every high-signal conversation and live coding agent in one translucent, keyboard-first macOS app — and bridges human conversations directly into your coding agents.

- **Human ↔ Coding Agent Handoff (`A` / `⌘⇧A`) — Copycat's Unfair Moat**
  - Hand off any Teams message, Teams channel post, or Outlook email directly into a running **Orca** coding agent session **or spin up a fresh isolated Orca worktree agent** on any repo with pre-filled context.
  - Both threads stay bidirectionally linked (`Handed off to Claude · api-gateway`) — and once the agent finishes, click **Draft reply →** to pre-fill the Teams/Outlook composer with the agent's update (strictly un-sent until you review and hit `⌘↵`).
- **Structured Workspaces — Unified or Dedicated (`⌘1` – `⌘4`)**
  - **All Inbox (`⌘1`):** Groups conversations cleanly **By Source** (`Teams · Outlook · Agents`) with collapsible sections and inline `/` filtering — or toggle **Timeline** in one click.
  - **Teams (`⌘2`):** Native split-pane workspace separating **Direct Messages**, **Group Chats** (with consecutive turn grouping and subtle mineral speaker separation), and **Subscribed Channels (`#`)** with real channel thread replies and **New 1:1 DM** creation (`C` → Teams → New DM).
  - **Outlook (`⌘3`):** Full direct-write email client — **Delete in Outlook (`⌘⌫`)**, **Archive in Outlook (`⇧E`)**, **Move to any Outlook folder**, **Forward (`⌘⇧F`)**, optional **"Mark Done archives in Outlook"** toggle, clickable links, Markdown & code blocks, collapsible quotes, **To / CC**, attachment chips, two-way Read/Unread sync (`U`), and **Reply / Reply all** (every destructive write or external send protected by the **5-second `Undo Z` grace window**).
  - **Orca Coding Agents (`⌘4` / `⌘⇧O`):** Full Orca-class agent command center — **By Project** tree (pinned worktrees, subagent nesting, scheduled **Automations**, **`+ New` worktree launcher `⌘⇧T`**) or **Unified Flow**, plus **`Chat | Diff | Terminal`** (`D` / `T`) with native color-coded git diff review + 1-click file comments back to the agent, live board status (`Todo` / `In progress` / `In review` / `Completed`), editable checkpoint notes, linked PR/Issue pills, and **Orchestration Decision Gate** resolution.
- **Universal Quick Compose (`C` / `⌘N`), Send Later (`⌘⇧↵`) & Time-Based Snooze (`H`)**
  - Compose new Outlook emails (with colleague autocomplete + CC) or jump straight into Teams chats/channels from anywhere — drafts survive closing, crashes, and restarts in SQLite, and every send is protected by the **5-second `Undo Z` safety grace bar** (with quit-safety confirmation so nothing is lost on `⌘Q`).
  - Schedule any reply or composed message with **Send Later (`⌘⇧↵`)** — wake-aware exact scheduling with zero idle polling, Edit / Send now controls, and automatic draft fallback if Copycat was closed >1 hour past send time.
  - Snooze any thread until **Later today (+3h)**, **Tomorrow morning (9:00 AM)**, or **Next Monday** (`1`/`2`/`3`) — automatically waking back into **Needs reply** right on schedule.
  - **Follow-up Reminders:** Automatically surfaces unanswered Teams questions after 3 working days (verified against the server first so answered chats never trigger false reminders).
  - Persistent **20-step Undo stack (`Z` / `⌘Z`)** works even after the toast fades.
- **On-Device Intelligence & Native macOS Attention Loop**
  - **On-Device Reply Drafts (macOS 26+ Apple Intelligence):** Pick **Yes / No / Later / Thanks** above any Teams or Outlook reply box and macOS's local Foundation Model writes a concise draft in the message's language — strictly on-device, never auto-sent.
  - **Catch-Up Summary:** After a 2+ hour break (or anytime via `⌘K → Catch up on the last 24 hours`), surfaces the messages waiting on you in priority order with key-sentence extraction in the sender's own words.
  - Behind-window translucent macOS `.sidebar` vibrancy framing a crisp inset canvas, tactile `scale(0.97)` press physics, and 0ms instant keyboard transitions (`⌘K`, `⌘⇧O`, `⌘⇧D`).
  - Quiet **Up Next Meeting** strip (`Join ↗`) in the sidebar and **Actionable Menu Bar Popover (`cat.fill`)** for instant top-5 triage without leaving your editor.
  - **Interactive macOS Notifications:** High-signal-only alerts (Teams DMs, `@mentions`, human emails, blocked Orca agents) with inline **Reply** (5s Undo), **Done**, and **Snooze** actions (locked behind macOS authentication) + Dock unread badge.
- **Fluid UI & Local Maintainer Agent (`⌘⇧U` / `~/.config/copycat/ui.json`)**
  - Adapt Copycat's **accent color**, **row density**, **font family (`Geist` / `SF Pro` / `Mono`)**, **text scale**, **corner radius**, **sidebar width**, and **vibrancy** live with zero rebuild — via Settings, plain-English prompts (`⌘⇧U`), or by letting any local AI agent edit `~/.config/copycat/ui.json`.
  - For deeper structural tweaks, click **Ask Maintainer Agent** to spin up a local Orca worktree agent on your Copycat clone (or copy a self-contained prompt for Claude Code / Codex / Cursor / Antigravity). See [`docs/FLUID_UI.md`](./docs/FLUID_UI.md).
- **Gmail-Speed Labeling & Standards-Based OAuth 2.1 MCP**
  - Press `F` to label, create on `Enter`, pick smart local suggestions, and auto-label future messages from that sender, channel, or project.
  - Auto-discovers existing Streamable HTTP MCP servers from **Claude Code**, **Claude Desktop**, **Cursor**, **Codex**, or **Antigravity** (or paste any URL) using RFC 9728 / RFC 8414 PKCE S256 with macOS Keychain storage.

| Outlook split-pane reader | Teams DMs, Group Chats & Channels |
|---|---|
| ![Outlook Split View](docs/screenshots/02-outlook-split-light.png) | ![Teams Split View](docs/screenshots/02b-teams-split-light.png) |

| Agents grouped by project (Dark) | First-run onboarding |
|---|---|
| ![Agents By Project Dark](docs/screenshots/04-agents-by-project-dark.png) | ![Onboarding Guide](docs/screenshots/08-onboarding-light.png) |

---

## Native Efficiency vs Electron Stacks

| Metric | Copycat (Native Swift 6) | Typical Electron / Web Wrapper |
|---|---|---|
| App Bundle Size | **~7 MB** | 180 – 350 MB |
| Physical RAM (Live) | **~39 – 45 MB** (`< 50 MB` idle budget) | 450 – 900 MB |
| Idle CPU | **0.0%** (occlusion-aware backoff) | 2 – 8% |
| Local Search (`⌘K`) | **< 5 ms** (SQLite FTS5) | 80 – 400 ms |
| Dependencies | **0** third-party Swift packages (system `libsqlite3`) | Hundreds of npm packages |

---

## Install & First-Run Onboarding

### Option 1: Download Prebuilt Release (Fastest — No Xcode Required)

1. Download **`Copycat-*-macos-arm64.dmg`** from [**GitHub Releases**](https://github.com/Virtualriotc/copycat/releases/latest) and drag **Copycat.app** into **Applications**.
2. First launch (ad-hoc signed indie release): clear the browser quarantine attribute once in Terminal:
   ```bash
   xattr -cr /Applications/Copycat.app && open /Applications/Copycat.app
   ```
3. After that, Copycat checks GitHub Releases automatically and updates in **1 click (`Update & Relaunch`)** with SHA-256 checksum verification — no Terminal or `git pull` needed.

### Option 2: Build From Source (No Xcode IDE Required)

Requires **macOS 15+** (Apple Silicon or Intel) and **Swift 6.2+** (Command Line Tools for Xcode 26 or Xcode 26 via `xcode-select --install`).

```bash
git clone https://github.com/Virtualriotc/copycat.git
cd copycat

# Run unit tests (Swift Testing)
./scripts/test.sh

# Build Copycat.app (~7 MB)
./scripts/bundle-app.sh

# Launch directly (or install to /Applications for Spotlight & macOS notifications)
open Copycat.app
# Optional: cp -R Copycat.app /Applications/ && open /Applications/Copycat.app
```

### Connecting Sources (All Optional — Use Any Combination)

- **Orca Coding Agents (Optional):** Automatically connects when [Orca](https://orca.dev) is running locally (`orca` CLI). Copycat also runs cleanly without Orca if you only want Teams & Outlook.
- **Microsoft Teams & Outlook (Optional):** Connects to any **Streamable HTTP MCP server** exposing Microsoft Graph tools (`graphs__list_chats`, `graphs__list_mail`, `graphs__list_teams`, etc. or a multi-area dispatcher) secured with standard **OAuth 2.1 PKCE** (RFC 9728 / RFC 8414 / RFC 7591). Copycat automatically discovers configured servers from **Claude Code**, **Claude Desktop**, **Cursor**, **Codex**, or **Antigravity** — or paste your server URL directly in **Connections (`⌘5`)** (or pass `COPYCAT_MCP_URL`).
- **Offline Visual QA / Screenshot Preview:** Want to inspect every Light & Dark screen using fictional sample data without connecting any account? Run `./Copycat.app/Contents/MacOS/Copycat --verify-ui /tmp/copycat-qa --public-demo && open /tmp/copycat-qa` to render offscreen Retina PNGs.

To package a distributable drag-and-drop `.dmg` + `.zip` + `SHA256SUMS.txt` under `release/`:

```bash
./scripts/package-release.sh 0.4.2
```

---

## Keyboard Shortcuts

| Shortcut | Action |
|---|---|
| `⌘K` | Open Command Palette & instant FTS5 search |
| `C` / `⌘N` | New Message (Outlook Email, Teams chat/channel, or New Teams DM) |
| `⌘⇧T` | Launch a new isolated Orca worktree agent |
| `⌘⇧U` | Open **Fluid UI & Local Maintainer Agent** customizer |
| `⌘1` / `⌘2` / `⌘3` / `⌘4` / `⌘5` | All Inbox · Teams · Outlook · Agents · Connections |
| `⌘,` | Settings |
| `J` / `K` or `↑` / `↓` | Move cleanly in visual order (auto-scrolls) |
| `↵` | Open selected thread (All Inbox) · Focus reply (Teams & Outlook) |
| `/` | Inline quick filter + Unread toggle |
| `A` / `⌘⇧A` | Hand off Teams/Outlook thread to an Orca Agent |
| `D` / `T` | Toggle Agent **Git Diff** / **Terminal** tab |
| `⇧E` / `⌘⌫` | **Archive** / **Delete** email directly in Outlook (5s `Undo Z`) |
| `⌘⇧F` | **Forward** Outlook email (5s `Undo Z`) |
| `H` | Snooze until Later today / Tomorrow 9am / Next Monday |
| `F` | Quick label & auto-label future messages |
| `⌘⇧N` | Create a new label in the sidebar |
| `U` | Toggle Read / Unread (syncs with Outlook) |
| `S` | Star / Unstar |
| `R` / `⌘↵` | Focus reply · Send (5-second `Undo Z` grace bar on Teams & Outlook) |
| `⌘⇧↵` | Schedule message with **Send Later** |
| `E` / `L` | Mark Done · Mute |
| `Z` / `⌘Z` | Undo (5s Outbox cancel or 20-step triage stack) |
| `⌘⇧O` | Toggle Agents between **By Project** and **Unified Flow** |
| `⌘⇧D` | Toggle Light / Dark theme (0ms instant) |
| `⌘⇧R` | Sync workspace now |
| `⌘⇧B` | Open in-app **Send Feedback / Report Issue** sheet |
| `?` / `Esc` | Shortcuts help · Back / close overlay |

---

## Privacy & Architecture

- **100% Local-First:** Cached threads, FTS5 search indexes, snooze timers, labels, and links live strictly on your Mac in SQLite WAL (hard 8 MB cache cap). Starred, labeled, snoozed, and linked threads are never pruned on sync.
- **Zero Cloud Telemetry:** Copycat talks only to your local Orca CLI and the MCP server URL you explicitly configure.
- **Keychain-Backed Auth:** OAuth 2.1 tokens are stored in macOS Keychain (`0600` fallback if headless) and purged immediately on **Sign out**.

- **One-Click In-App Updates:** Copycat automatically checks GitHub (ETag-cached, 0 MB idle overhead) and shows a calm bottom-right update popup with a changelog and **Update & Relaunch** — fast-forward pulling & rebuilding local clones or downloading SHA-256 verified GitHub Release ZIPs without touching Terminal (also via **Copycat → Check for Updates…**, `⌘K`, or **Settings**).
- **In-App Feedback Sheet (`⌘⇧B`):** Press `⌘⇧B` (or click **Feedback / Issue** in **Settings**, `⌘K`, or the **Copycat** menu bar) to submit bugs, ideas, or UX notes directly to GitHub Issues — via local `gh` CLI (~1s, no browser), an optional zero-login Cloudflare Worker relay ([`docs/feedback-relay/`](./docs/feedback-relay/)), or a pre-filled GitHub Issue fallback with opt-in safe diagnostics (zero private data).

See [`PRODUCT.md`](./PRODUCT.md), [`DESIGN.md`](./DESIGN.md), and [`ARCHITECTURE.md`](./ARCHITECTURE.md) for the full design system and engineering architecture.

## License

MIT — see [`LICENSE`](./LICENSE).
