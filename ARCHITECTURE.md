# ARCHITECTURE.md — Native macOS 26 Zero-Bloat Architecture

> **Goal:** A compiled native macOS app (`Swift 6.2+ + SwiftUI + AppKit + SQLite WAL/FTS5`) that looks and moves like Dream (`dreaminbox.ai`), responds in `<5ms`, idles under **50 MB RAM** with **<0.5% CPU**, and bridges **Orca + Microsoft Teams + Outlook (+ opt-in Personal WhatsApp & Gmail)** cleanly with zero Electron or WKWebView bloat.

---

## 1. Why Pure Native Swift 6.2+ + SwiftUI + AppKit (Zero WebView)

| Architecture | Idle RAM (macOS) | Disk Size | Cold Launch | Verdict |
|---|---:|---:|---:|---|
| Electron (Chromium + Node) | 350–600 MB | ~180 MB | 1.2–2.5s | Rejected — heavy bloat |
| Tauri v2 (Rust + WKWebView) | 80–180 MB (3 WebKit procs) | ~12 MB | 400–700ms | Rejected — WKWebView multi-process overhead |
| **Pure Native Swift 6.2+ + SwiftUI + AppKit** | **35–50 MB** | **~7 MB** | **<150 ms** | **Selected** — 120Hz ProMotion, zero helper processes, native Keychain/Notifications/Menu Bar, builds cleanly via SwiftPM |

---

## 2. Two-Plane Local-First Runtime (Solving `"MCP will be slow"`)

```
┌───────────────────────────────────────────────────────────────────────────┐
│  NATIVE macOS UI (SwiftUI + AppKit · @MainActor · 120Hz CoreAnimation)    │
│  • Custom frameless NSWindow (fullSizeContentView + aligned traffic lights)│
│  • Bundled Geist + Geist Mono variable fonts registered via CoreText      │
│  • Granular @Observable stores (InboxStore, ThreadStore, OrcaStore,       │
│    PaletteStore, ComposerStore) — zero cascading redraws                  │
│  • AppKit NSEvent local keyboard monitor (⌘K, J/K, R, 1/2, E, L, Z, ⌘↵)   │
│  • Native Menu Bar NSStatusItem ("• N" unread/blocked count)              │
└───────────────────────────────▲───────────────────────────────────────────┘
                                │ AsyncStream / typed Swift calls (<5ms)
┌───────────────────────────────▼───────────────────────────────────────────┐
│  LOCAL DATA & SYNC ENGINE (Swift 6 Actors · System libsqlite3 WAL + FTS5) │
│  • ~/Library/Application Support/SingleWorkspace/inbox.sqlite (WAL mode)  │
│  • PRAGMA cache_size = -8000 (hard 8 MB cache cap), FTS5 instant search   │
│  • Bounded Swift LRU cache (40 hydrated threads max; purged on occlusion) │
│  • Transactional Outbox (5-second Undo Z grace window before send)        │
│  • Local triage rules, smart auto-labels & edit-diff preferences          │
└───▲─────────────────▲─────────────────▲─────────────────▲─────────────────┘
    │                 │                 │                 │
┌───┴──────────┐ ┌────┴──────────┐ ┌────┴──────────┐ ┌────┴────────────────┐
│ OrcaBridge   │ │ M365SyncActor │ │ WhatsApp      │ │ Gmail               │
│ (Native CLI/ │ │ (OAuth 2.1 MCP│ │ Plugin        │ │ Plugin              │
│  IPC Actor)  │ │  Graph Delta) │ │ (Lazy · OFF)  │ │ (Lazy · OFF)        │
└──────────────┘ └───────────────┘ └───────────────┘ └─────────────────────┘
```

---

## 3. Module Layout (SwiftPM Executable + `.app` Bundler)

Zero Xcode project files needed — builds cleanly from terminal (`swift build -c release`, `swift test`, `./scripts/bundle-app.sh`):

```
copycat/
├── Package.swift                        # Swift 6.2+, macOS 15+, 0 external package deps
├── scripts/
│   ├── test.sh                          # Runs Swift Testing suite (CLT & Xcode compatible)
│   ├── bundle-app.sh                    # Builds release binary -> Copycat.app + ad-hoc sign
│   └── package-release.sh               # Packages signed DMG + ZIP + SHA256SUMS.txt
├── Resources/
│   ├── Fonts/                           # Geist-Variable.ttf + GeistMono-Variable.ttf (OFL, CoreText loaded)
│   ├── AppIcon.icns                     # macOS Copycat app icon
│   ├── CopycatMark.png                  # Crisp menu/sidebar brand mark
│   └── Info.plist                       # Bundle ID, LSMinimumSystemVersion, high-DPI, App Icon
├── Sources/
│   ├── SingleWorkspaceCore/             # Pure Foundation/SQLite library (100% unit-testable via Swift Testing)
│   │   ├── Models/
│   │   │   └── WorkspaceModels.swift    # InboxRowSummary, ThreadDetail, MessageItem, Orca ADE models, SnoozePreset
│   │   ├── Storage/
│   │   │   ├── LocalDatabase.swift      # Actor wrapping system libsqlite3 (WAL + FTS5 + 8MB cache cap + migrations)
│   │   │   └── KeychainStore.swift      # Native macOS Security.framework Keychain wrapper (0600 atomic fallback)
│   │   ├── Connectors/
│   │   │   ├── ConnectorManager.swift   # Connector registry & scope-isolated health tracking
│   │   │   ├── OrcaBridge.swift         # Live Orca CLI discovery, terminal I/O, git diff, gates, automations, worktree spawn
│   │   │   └── M365MCPClient.swift      # Standards-based OAuth 2.1 PKCE + Streamable HTTP MCP client for Teams & Outlook
│   │   └── Engine/
│   │       ├── TriageAndOutbox.swift    # 5s Undo OutboxEngine, TriageEngine, SmartLabelEngine
│   │       ├── FollowUp.swift           # Unanswered Teams question follow-up rules (3 working days)
│   │       ├── SendLater.swift          # Wake-aware Send Later preset & scheduling logic
│   │       ├── CatchUp.swift            # Away-threshold & sender-word key-sentence Catch-Up engine
│   │       ├── LocalWriter.swift        # macOS 26+ on-device Apple Intelligence reply drafting
│   │       ├── AlertPolicy.swift        # High-signal alert filtering & batching
│   │       └── SyncReport.swift         # Per-source honest sync status reporting
│   └── SingleWorkspaceApp/              # Pure SwiftUI + AppKit native macOS executable
│       ├── SingleWorkspaceApp.swift     # @main entry, CopycatAppDelegate, main Window, MenuBarExtra
│       ├── Theme/
│       │   ├── DreamTokens.swift        # Exact Light + Dark tokens + FluidUIConfig (~/.config/copycat/ui.json)
│       │   └── FontLoader.swift         # CoreText CTFontManager registration of bundled Geist + Geist Mono
│       ├── State/
│       │   ├── AppStores.swift          # @Observable WorkspaceController (bounded LRU cache, undo stack, adaptive sync)
│       │   ├── KeyboardRouter.swift     # AppKit NSEvent local monitor (first-responder & modal aware)
│       │   ├── NotificationBridge.swift # Bundled-app UNUserNotificationCenter + inline reply/action + Dock badge
│       │   ├── ScheduledMessages.swift  # Wake-aware exact Send Later scheduling + Edit/Cancel/Send now
│       │   ├── UnsentDrafts.swift       # Crash-safe persisted drafts & in-flight outbox recovery
│       │   ├── CatchUpState.swift       # Away tracking & Catch-Up sentence cache
│       │   └── ReplyDrafter.swift       # On-device Yes/No/Later/Thanks reply draft coordinator
│       ├── Verification/
│       │   └── SnapshotVerifier.swift   # Offscreen Retina visual QA + break-ui stress harness
│       └── Views/
│           ├── RootShellView.swift      # Translucent sidebar (184/204/232pt · 76pt rail) + inset canvas + Toast + HUD
│           ├── InboxListView.swift      # By Source / Timeline triage, inline `/` filter, Catch-Up panel, Inbox Zero
│           ├── ChannelSplitView.swift   # Dedicated Teams (DMs/Groups/Channels) & Outlook split-pane workspaces
│           ├── ThreadDetailView.swift   # Rich reader, Teams speaker turns, Outlook toolbar, isolated composer, Orca tabs
│           ├── OrcaAgentsView.swift     # Dual Orca View (By Project tree + Automations <-> Unified Flow)
│           ├── PowerWorkflowOverlays.swift # Snooze (H), Agent Handoff (A), Compose (C), New Worktree (⌘⇧T), Fluid UI (⌘⇧U)
│           ├── SendLaterViews.swift     # Send Later picker, Scheduled list & thread banner
│           ├── CatchUpPanel.swift       # Away / Last 24h Catch-Up summary strip
│           ├── ReplyDraftRow.swift      # On-device Yes/No/Later/Thanks draft buttons
│           ├── CommandPaletteView.swift # Floating ⌘K FTS5 search + command runner
│           ├── QuickLabelOverlay.swift  # Gmail-speed F labeler + smart auto-label rules
│           ├── OAuthSignInOverlay.swift # Copyable OAuth PKCE modal + ShortcutsHelpOverlay (?)
│           ├── MenuBarPopoverView.swift # Zero-bloat Menu Bar quick triage & Up Next meeting Join ↗
│           ├── OnboardingView.swift     # Guided first-run setup
│           ├── DreamComponents.swift    # NativeSidebarVibrancy, RichMessageBodyView, CopycatSpinner, SourceTile
│           └── ConnectionsAndSettingsViews.swift # MCP OAuth + Teams Channels picker + Settings, Feedback & Telemetry
└── Tests/
    ├── SingleWorkspaceCoreTests/        # Swift Testing suite: SQLite WAL/FTS5, Outbox undo, M365, Orca ADE, regressions
    └── SingleWorkspaceAppTests/         # App-layer tests: drafts, quit safety, Send Later, Follow-Up, Catch-Up, notifications
```

---

## 4. Zero-Bloat Memory & Power Rules

1. **System `libsqlite3` only (zero third-party Swift package sprawl):** Eliminates compile bloat, binary bloat, and hidden background threads.
2. **Value-type row summaries (`~300 bytes/row`):** Inbox lists never load full message bodies or attachments into memory.
3. **Occlusion-aware polling & cache trimming:** When the macOS window is minimized or occluded (`NSWindow.occlusionState`), background poll cadence drops `12s → 45s`, hydrated thread caches purge cleanly, and SQLite WAL checkpoints via `PRAGMA wal_checkpoint(TRUNCATE)`.
4. **Lazy personal connectors:** WhatsApp & Gmail adapters instantiate **zero objects, zero tasks, and zero sockets** unless explicitly toggled ON in **Connections**, and disconnecting purges Keychain secrets + optional local cache in 1 click.
5. **Honest Microsoft Teams send parity:** Every Teams reply sent via OAuth 2.1 MCP validates recipients and requires an explicit keypress (`⌘↵`) plus a 5-second `Undo Z` grace window — failed sends restore the unsent draft automatically.
