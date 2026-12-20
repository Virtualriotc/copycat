# Fluid UI & Local Maintainer Agent

Copycat is built to adapt locally to your exact taste — without waiting on upstream PRs or bloating the app with Electron/web plugins.

## 1. Live Hot-Reloadable Tokens (`~/.config/copycat/ui.json`)

Press **`⌘⇧U`** (or open **Settings → Fluid UI & Maintainer Agent**) to tweak Copycat live, or edit `~/.config/copycat/ui.json` directly from your editor or any local AI coding agent. Copycat detects changes automatically and adapts live with **zero rebuild**.

```json
{
  "accent": "cobalt",
  "cornerStyle": "sharp",
  "density": "compact",
  "fontFamily": "geist",
  "sidebarWidth": "narrow",
  "textScale": "standard",
  "translucentSidebar": true
}
```

| Field | Allowed Values |
|---|---|
| `accent` | `"vermilion"`, `"cobalt"`, `"emerald"`, `"violet"`, `"rose"`, `"graphite"` |
| `density` | `"compact"` (36pt rows), `"standard"` (43pt), `"comfortable"` (50pt) |
| `fontFamily` | `"geist"`, `"system"` (SF Pro), `"mono"` (Geist Mono) |
| `textScale` | `"compact"` (93%), `"standard"` (100%), `"large"` (108%) |
| `cornerStyle` | `"sharp"` (6pt), `"standard"` (12pt), `"soft"` (16pt) |
| `sidebarWidth` | `"narrow"` (184pt), `"standard"` (204pt), `"wide"` (232pt) |
| `translucentSidebar` | `true` / `false` |

You can also type plain-English requests right inside **`⌘⇧U`** (for example: `"compact rows, cobalt accent, sharp corners, solid sidebar"`) and click **Apply Live** for instant `<1ms` adaptation.

## 2. Local Maintainer Agent (Structural & Component Customization)

Want deeper layout or workflow changes beyond live tokens (e.g., reordering columns, hiding pills, adding custom badges)?

1. Press **`⌘⇧U`** in Copycat and describe what you want.
2. Click **Ask Maintainer Agent** (or **Copy Agent Prompt** if Copycat is not registered in Orca):
   - If you have Copycat cloned and registered in **Orca**, Copycat automatically spins up an isolated git worktree agent with the exact file map and verification commands (`./scripts/test.sh && ./scripts/bundle-app.sh`).
   - Otherwise, Copycat copies a complete, self-contained Maintainer Agent prompt to your clipboard so you can paste it straight into **Claude Code**, **Codex**, **Cursor**, or **Antigravity**.

### Key UI Source Files for Local Agents

- `Sources/SingleWorkspaceApp/Theme/DreamTokens.swift` — Light/Dark palette, Fluid UI tokens, typography, motion curves
- `Sources/SingleWorkspaceApp/Views/RootShellView.swift` — Sidebar rail, navigation, labels, window framing, toasts
- `Sources/SingleWorkspaceApp/Views/InboxListView.swift` — All Inbox rows, source grouping, inline filter, Inbox Zero
- `Sources/SingleWorkspaceApp/Views/ChannelSplitView.swift` — Teams (DMs/Groups/Channels) & Outlook split-pane cards
- `Sources/SingleWorkspaceApp/Views/ThreadDetailView.swift` — Reader, Outlook direct-write toolbar, composer, Orca Chat/Diff/Terminal
- `Sources/SingleWorkspaceApp/Views/OrcaAgentsView.swift` — Dual Orca View (`By Project` + `Unified Flow`)
