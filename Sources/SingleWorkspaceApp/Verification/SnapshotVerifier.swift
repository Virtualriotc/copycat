import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Local-only Retina visual verification harness (`--verify-ui <dir>` or `--verify-ui <dir> --public-demo`).
/// Uses an isolated in-memory store and NEVER touches user SQLite or sends external messages.
@MainActor
enum SnapshotVerifier {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flagIdx = args.firstIndex(of: "--verify-ui"), flagIdx + 1 < args.count else { return }
        let outDir = URL(fileURLWithPath: args[flagIdx + 1], isDirectory: true)
        let publicDemo = args.contains("--public-demo")
        let stressTest = args.contains("--break-ui")

        FontLoader.registerBundledFonts()
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)

        Task { @MainActor in
            try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
            await renderAll(to: outDir, publicDemo: publicDemo, stressTest: stressTest)
            exit(0)
        }
        app.run()
    }

    private static func renderAll(to outDir: URL, publicDemo: Bool, stressTest: Bool) async {
        let controller = WorkspaceController(inMemory: true)

        if publicDemo {
            await populatePublicDemoFixture(controller: controller)
        } else {
            await controller.syncOrcaLive(silent: true)
            if controller.allWorkRows.isEmpty {
                await populatePublicDemoFixture(controller: controller)
            }
        }

        let size = NSSize(width: 1180, height: 740)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .aqua)

        let hosting = NSHostingView(rootView: RootShellView(controller: controller, enableLiveServices: false))
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting

        func capture(_ filename: String, customSize: NSSize? = nil) async {
            if let customSize {
                window.setContentSize(customSize)
                hosting.frame = NSRect(origin: .zero, size: customSize)
            } else if hosting.frame.size != size {
                window.setContentSize(size)
                hosting.frame = NSRect(origin: .zero, size: size)
            }
            hosting.needsLayout = true
            hosting.layoutSubtreeIfNeeded()
            try? await Task.sleep(nanoseconds: 150_000_000)
            hosting.layoutSubtreeIfNeeded()

            autoreleasepool {
                let bounds = hosting.bounds
                guard let rep = hosting.bitmapImageRepForCachingDisplay(in: bounds) else { return }
                hosting.cacheDisplay(in: bounds, to: rep)
                guard let data = rep.representation(using: .png, properties: [:]) else { return }
                try? data.write(to: outDir.appendingPathComponent(filename))
            }
        }

        // 1. Calm Light Inbox (By Source)
        controller.showOnboarding = false
        controller.themeMode = .light
        controller.destination = .inbox
        controller.inboxGroupingMode = .bySource
        controller.activeBucket = .needsYou
        controller.applyLocalFilter()
        controller.closeThread()
        window.appearance = NSAppearance(named: .aqua)
        await capture("01-inbox-light.png")

        // 2. Dedicated Outlook Split-Pane View (Light)
        controller.selectOutlookView()
        if let firstOutlook = controller.rows.first?.id {
            await controller.openThread(id: firstOutlook)
            if publicDemo {
                controller.activeThreadAttachments = [
                    MailAttachmentSummary(id: "att-1", name: "Q4-Edge-Latency-Report.pdf", sizeBytes: 438_200, contentType: "application/pdf")
                ]
            }
        }
        await capture("02-outlook-split-light.png")

        // 2b. Dedicated Teams Split-Pane View (DMs + Group Chats + Subscribed Channels, Light)
        controller.selectTeamsView()
        if let firstTeams = controller.rows.first?.id {
            await controller.openThread(id: firstTeams)
        }
        await capture("02b-teams-split-light.png")

        if publicDemo {
            await controller.openThread(id: "teams-live-demo-mention")
            await capture("33-teams-group-chat-light.png")
        }

        // 3. Agents — By Project (Live Working Agent with Auto-Expanded Cleaned Terminal, Light)
        controller.destination = .agents
        controller.orcaViewMode = .agentChats
        if let first = controller.filteredOrcaSessions.first?.id {
            controller.selectedOrcaSessionId = first
            await controller.openThread(id: first)
            if publicDemo {
                controller.showRawTerminal = true
            }
        }
        await capture("03-agents-by-project-light.png")

        // 4. Agents — By Project (Dark)
        controller.themeMode = .dark
        window.appearance = NSAppearance(named: .darkAqua)
        await capture("04-agents-by-project-dark.png")

        // 5. Agents — Calm Unified Flow (Light)
        controller.themeMode = .light
        window.appearance = NSAppearance(named: .aqua)
        controller.orcaViewMode = .unifiedFlow
        await capture("05-agents-unified-light.png")

        // 6. Command Palette (⌘K)
        controller.destination = .inbox
        controller.activeBucket = .needsYou
        controller.applyLocalFilter()
        controller.closeThread()
        controller.isPaletteOpen = true
        controller.paletteQuery = "auth"
        await controller.updatePaletteSearch()
        await capture("06-command-palette-light.png")
        controller.isPaletteOpen = false
        controller.paletteQuery = ""

        // 7. Connections (Generic OAuth 2.1 MCP + Live Orca + Opt-In Personal Plugins)
        controller.destination = .connections
        await capture("07-connections-light.png")

        // 8. First-Run Onboarding Guide
        controller.showOnboarding = true
        await capture("08-onboarding-light.png")
        controller.showOnboarding = false

        // Optional Break-UI + OAuth Sign-In Modal QA Capture
        if stressTest {
            controller.destination = .inbox
            controller.selectInboxRoot()
            controller.pendingOAuthURL = URL(string: "https://auth.acme.example.com/oauth/authorize?client_id=copycat&redirect_uri=http%3A%2F%2F127.0.0.1%3A54321%2Fcallback&code_challenge_method=S256")
            controller.isOAuthModalVisible = true
            await capture("09-oauth-signin-modal.png")
            controller.isOAuthModalVisible = false
            controller.pendingOAuthURL = nil

            if let firstRow = controller.rows.first {
                controller.openQuickLabelPicker(for: firstRow)
                await capture("12-quick-label-picker.png")
                controller.closeQuickLabelPicker()

                controller.openSnoozePicker(for: firstRow)
                await capture("13-snooze-picker.png")
                controller.closeSnoozePicker()
            }

            controller.selectTeamsView()
            if let firstTeams = controller.rows.first?.id {
                await controller.openThread(id: firstTeams)
                if let active = controller.activeThread {
                    controller.openAgentHandoff(for: active)
                    await capture("14-agent-handoff-modal.png")
                    controller.closeAgentHandoff()
                }
            }

            controller.openCompose()
            await capture("15-quick-compose-modal.png")
            controller.closeCompose()

            // New Loop 2 QA captures: Native Orca Agent Git Diff Review + New Orca Worktree Agent modal
            controller.destination = .agents
            controller.orcaViewMode = .agentChats
            if let first = controller.filteredOrcaSessions.first?.id {
                controller.selectedOrcaSessionId = first
                await controller.openThread(id: first)
                controller.activeAgentTab = .diff
                controller.activeWorktreeDiff = OrcaWorktreeDiffSnapshot(
                    worktreePath: "/tmp/demo/api-gateway",
                    branch: "feat/oauth-pkce-refresh",
                    files: [
                        OrcaChangedFile(
                            path: "Sources/Auth/OAuthRefreshCoordinator.swift",
                            statusCode: "M",
                            additions: 24,
                            deletions: 6,
                            diffExcerpt: """
                            @@ -41,8 +41,16 @@ actor OAuthRefreshCoordinator {
                                 func refreshIfNeeded(for response: HTTPURLResponse) async throws -> TokenPair {
                            -        if let active = currentTokens {
                            -            return active
                            +        if let inFlight = refreshTask {
                            +            return try await inFlight.value
                                     }
                            +        let task = Task { try await performRFC8414Refresh() }
                            +        refreshTask = task
                            +        defer { refreshTask = nil }
                            +        return try await task.value
                                 }
                            """
                        ),
                        OrcaChangedFile(
                            path: "Tests/AuthTests/OAuthRefreshTests.swift",
                            statusCode: "A",
                            additions: 38,
                            deletions: 0,
                            diffExcerpt: """
                            @@ -0,0 +1,10 @@
                            +import Testing
                            +@Test("Concurrent 401 refresh deduplication")
                            +func deduplicatesParallel401s() async throws {
                            +    // Ensures only one refresh token exchange fires under burst traffic
                            +}
                            """
                        )
                    ],
                    totalAdditions: 62,
                    totalDeletions: 6
                )
                controller.selectedDiffFilePath = "Sources/Auth/OAuthRefreshCoordinator.swift"
                await capture("16-agent-diff-review.png")

                // 21. Agent Diff Review (Dark Mode)
                controller.themeMode = .dark
                window.appearance = NSAppearance(named: .darkAqua)
                await capture("21-agent-diff-review-dark.png")

                // 30. Decision Gate + Full Terminal Tab (Light)
                controller.themeMode = .light
                window.appearance = NSAppearance(named: .aqua)
                controller.orcaPendingGates = [
                    OrcaDecisionGate(
                        id: "gate-demo-1",
                        title: "Production rollout check",
                        prompt: "All 14 contract tests and OAuth 401 stress benchmarks passed. Approve merging PR #418 to main?",
                        worktreeId: "ws-api",
                        status: "pending"
                    )
                ]
                controller.activeAgentTab = .terminal
                await capture("30-agent-decision-gate-terminal.png")
                controller.orcaPendingGates = []
                controller.activeAgentTab = .chat
                controller.activeWorktreeDiff = nil
            }

            controller.openNewAgentModal()
            await capture("17-new-orca-agent-modal.png")
            controller.closeNewAgentModal()

            controller.openFluidUICustomizer()
            await capture("32-fluid-ui-customizer-light.png")
            controller.closeFluidUICustomizer()

            // 18. All Inbox (Dark Mode)
            controller.themeMode = .dark
            window.appearance = NSAppearance(named: .darkAqua)
            controller.selectInboxRoot()
            await capture("18-inbox-dark.png")

            // 19. Outlook Split (Dark Mode)
            controller.selectOutlookView()
            if let firstOutlook = controller.rows.first?.id {
                await controller.openThread(id: firstOutlook)
                controller.activeThreadAttachments = [
                    MailAttachmentSummary(id: "att-1", name: "Q4-Edge-Latency-Report.pdf", sizeBytes: 438_200, contentType: "application/pdf")
                ]
            }
            await capture("19-outlook-split-dark.png")

            // 20. Teams Split (Dark Mode)
            controller.selectTeamsView()
            if let firstTeams = controller.rows.first?.id {
                await controller.openThread(id: firstTeams)
            }
            await capture("20-teams-split-dark.png")

            if publicDemo {
                await controller.openThread(id: "teams-live-demo-mention")
                await capture("34-teams-group-chat-dark.png")
            }

            // 22 & 23. Settings (Light & Dark)
            controller.selectSettingsView()
            await capture("23-settings-dark.png")
            controller.themeMode = .light
            window.appearance = NSAppearance(named: .aqua)
            await capture("22-settings-light.png")

            // 24. Connections (Dark Mode)
            controller.themeMode = .dark
            window.appearance = NSAppearance(named: .darkAqua)
            controller.selectConnectionsView()
            await capture("24-connections-dark.png")

            // 25 & 26. Keyboard Shortcuts Overlay (Light & Dark)
            controller.selectInboxRoot()
            controller.showShortcutsOverlay = true
            await capture("26-shortcuts-help-dark.png")
            controller.themeMode = .light
            window.appearance = NSAppearance(named: .aqua)
            await capture("25-shortcuts-help-light.png")
            controller.showShortcutsOverlay = false

            // 27. Inbox Zero Empty State (Done tab with 0 items)
            controller.selectInboxRoot()
            controller.selectBucket(.closed)
            await capture("27-inbox-zero-light.png")
            controller.selectBucket(.needsYou)

            // 31. Timeline Grouping + Inline Quick Filter (`/`) + Unread Pill
            controller.inboxGroupingMode = .chronological
            controller.inlineFilterActive = true
            controller.inlineFilterQuery = "OAuth"
            controller.applyLocalFilter()
            await capture("31-inbox-timeline-filter-light.png")
            controller.inlineFilterActive = false
            controller.inlineFilterQuery = ""
            controller.inboxGroupingMode = .bySource
            controller.applyLocalFilter()

            // 28 & 29. Native Menu Bar Popover (Light & Dark)
            func captureMenuBar(_ filename: String, dark: Bool) async {
                controller.themeMode = dark ? .dark : .light
                let popSize = NSSize(width: 336, height: 420)
                let popWin = NSWindow(
                    contentRect: NSRect(origin: .zero, size: popSize),
                    styleMask: [.borderless],
                    backing: .buffered,
                    defer: false
                )
                popWin.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let popHost = NSHostingView(rootView: MenuBarPopoverView(controller: controller))
                popHost.frame = NSRect(origin: .zero, size: popSize)
                popWin.contentView = popHost
                popHost.needsLayout = true
                popHost.layoutSubtreeIfNeeded()
                try? await Task.sleep(nanoseconds: 120_000_000)
                popHost.layoutSubtreeIfNeeded()
                let fitHeight = min(520, max(280, popHost.fittingSize.height))
                let fittedSize = NSSize(width: 336, height: fitHeight)
                popWin.setContentSize(fittedSize)
                popHost.frame = NSRect(origin: .zero, size: fittedSize)
                popHost.layoutSubtreeIfNeeded()
                autoreleasepool {
                    let b = popHost.bounds
                    guard let rep = popHost.bitmapImageRepForCachingDisplay(in: b) else { return }
                    popHost.cacheDisplay(in: b, to: rep)
                    guard let data = rep.representation(using: .png, properties: [:]) else { return }
                    try? data.write(to: outDir.appendingPathComponent(filename))
                }
            }
            await captureMenuBar("28-menubar-popover-light.png", dark: false)
            await captureMenuBar("29-menubar-popover-dark.png", dark: true)
            controller.themeMode = .light
            window.appearance = NSAppearance(named: .aqua)

            // 35 & 36. Floating In-App GitHub Update Popup (Light & Dark)
            controller.selectInboxRoot()
            controller.availableUpdate = AppUpdateInfo(
                id: "v0.4.1",
                badgeLabel: "3 new updates · 07f9c35",
                title: "Update available on main",
                subtitle: "Pulls origin/main (fast-forward), rebuilds Copycat.app, and relaunches.",
                headlines: [
                    "Subtle Teams group-chat speaker grouping & mineral tints",
                    "FTS5 Boolean search quoting & full-body re-indexing",
                    "Adaptive Orca polling & MCP 404/429 auto-recovery"
                ],
                strategy: .localGitRebuild(repoPath: "/tmp/copycat-demo"),
                htmlURL: AppUpdater.repoWebURL
            )
            controller.isUpdatePopupVisible = true
            await capture("35-update-popup-light.png")
            controller.themeMode = .dark
            window.appearance = NSAppearance(named: .darkAqua)
            await capture("36-update-popup-dark.png")
            controller.isUpdatePopupVisible = false
            controller.availableUpdate = nil
            controller.themeMode = .light
            window.appearance = NSAppearance(named: .aqua)

            // 37 & 38. Native In-App Feedback Sheet (Light & Dark)
            controller.selectInboxRoot()
            controller.feedbackCategory = .idea
            controller.feedbackTitle = "Faster Teams channel sync"
            controller.feedbackBody = "Would love incremental channel sync so switching workspaces feels instant."
            controller.feedbackRoute = .relay(URL(string: "https://feedback.copycat.example.workers.dev")!)
            controller.isFeedbackModalOpen = true
            await capture("37-feedback-modal-light.png")
            controller.themeMode = .dark
            window.appearance = NSAppearance(named: .darkAqua)
            await capture("38-feedback-modal-dark.png")
            controller.isFeedbackModalOpen = false
            controller.feedbackTitle = ""
            controller.feedbackBody = ""
            controller.themeMode = .light
            window.appearance = NSAppearance(named: .aqua)

            await populateBreakUIFixture(controller: controller)
            controller.destination = .inbox
            controller.activeBucket = .needsYou
            controller.applyLocalFilter()
            controller.closeThread()
            await capture("10-break-ui-minwidth-900.png", customSize: NSSize(width: 900, height: 580))

            controller.destination = .agents
            controller.orcaViewMode = .agentChats
            controller.setOrcaFilter(.all)
            if let first = controller.filteredOrcaSessions.first?.id {
                controller.selectedOrcaSessionId = first
                await controller.openThread(id: first)
            }
            await capture("11-break-ui-agents-minwidth-900.png", customSize: NSSize(width: 900, height: 580))
        }
    }

    private static func populatePublicDemoFixture(controller: WorkspaceController) async {
        let now = Date()
        controller.orcaRuntimeConnected = true
        controller.orcaStatusNote = "3 projects · 5 live sessions (1 working)"
        controller.m365Auth = M365AuthStatus(
            configuredURL: "https://mcp.acme.example.com/mcp",
            signedIn: true,
            userName: "Jordan Lee",
            userEmail: "jordan@acme.example.com",
            message: "Signed in as jordan@acme.example.com"
        )
        controller.mcpServerURLInput = "https://mcp.acme.example.com/mcp"
        controller.upcomingEvents = [
            CalendarEventSummary(
                id: "ev-demo-1",
                subject: "Q4 Architecture Sync",
                startAt: now.addingTimeInterval(14 * 60),
                endAt: now.addingTimeInterval(44 * 60),
                joinUrl: "https://teams.microsoft.com/l/meetup-join/demo"
            )
        ]
        controller.availableTeamsChannels = [
            TeamsChannelDescriptor(teamId: "t-eng", teamName: "Platform", channelId: "c-rel", displayName: "release-ops"),
            TeamsChannelDescriptor(teamId: "t-eng", teamName: "Platform", channelId: "c-ai", displayName: "ai-craft"),
            TeamsChannelDescriptor(teamId: "t-eng", teamName: "Platform", channelId: "c-gen", displayName: "General")
        ]
        controller.subscribedChannelIds = ["t-eng|c-rel", "t-eng|c-ai"]
        controller.orcaAutomations = [
            OrcaAutomationSummary(id: "auto-1", name: "Morning PR review", schedule: "weekdays 09:00", provider: "codex", enabled: true, lastRunStatus: "ok")
        ]
        controller.orcaProjects = [
            OrcaProjectGroup(id: "r1", name: "api-gateway", path: "~/projects/api-gateway"),
            OrcaProjectGroup(id: "r2", name: "web-dashboard", path: "~/projects/web-dashboard"),
            OrcaProjectGroup(id: "r3", name: "mobile-sdk", path: "~/projects/mobile-sdk")
        ]

        let rows: [ThreadDetail] = [
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "teams-live-demo-1",
                    source: .teams,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .high,
                    isUnread: true,
                    senderName: "Maya Chen",
                    channelOrWorkspace: nil,
                    title: "Can we roll out the OAuth PKCE refresh fix before Friday's release?",
                    preview: "Can we roll out the OAuth PKCE refresh fix before Friday's release?",
                    whyBadge: "Direct",
                    updatedAt: now.addingTimeInterval(-180),
                    externalId: "19:demo-dm",
                    recipientType: "people",
                    recipientTarget: "maya@acme.example.com"
                ),
                whereLabel: "Direct chat on Microsoft Teams",
                messages: [
                    MessageItem(id: "dm1", threadId: "teams-live-demo-1", authorName: "Maya Chen", isFromUser: false, body: "Hey Jordan — saw the OAuth token refresh branch is green. Can we roll out the OAuth PKCE refresh fix before Friday's release?", timestamp: now.addingTimeInterval(-180))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "outlook-live-demo-1",
                    source: .outlook,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .high,
                    isUnread: true,
                    senderName: "Alex Rivera",
                    channelOrWorkspace: nil,
                    title: "Q4 API latency budget & edge caching sign-off",
                    preview: "Attached the p99 breakdown across EU-West and US-East. Let me know if the 120ms target works for your team.",
                    updatedAt: now.addingTimeInterval(-720),
                    externalId: "mail-demo-1",
                    recipientType: "mail",
                    recipientTarget: "alex@acme.example.com",
                    hasAttachments: true,
                    toRecipientsSummary: "Jordan Lee",
                    ccRecipientsSummary: "Maya Chen, Platform Leads"
                ),
                whereLabel: "Outlook · alex@acme.example.com",
                messages: [
                    MessageItem(id: "om1", threadId: "outlook-live-demo-1", authorName: "Alex Rivera", isFromUser: false, body: "Hi Jordan,\n\nAttached the p99 breakdown across EU-West and US-East after enabling edge caching on [PR #418](https://github.com/acme/api-gateway/pull/418).\n\n• EU-West p99 dropped from 215ms → 84ms\n• US-East p99 dropped from 198ms → 91ms\n• Zero cache-key collisions across 1.4M requests\n\nLet me know if the 120ms target works for your team so we can lock Q4 budgets before Friday.\n\nBest,\nAlex", timestamp: now.addingTimeInterval(-720))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "teams-live-ch-t-eng-c-rel",
                    source: .teams,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .high,
                    isUnread: true,
                    senderName: "Priya Nair",
                    channelOrWorkspace: "#release-ops",
                    projectName: "Platform",
                    title: "#release-ops · Platform",
                    preview: "Priya Nair: @Jordan are we green to ship the macOS 0.4.0 DMG after smoke checks?",
                    whyBadge: "Mentioned",
                    updatedAt: now.addingTimeInterval(-960),
                    externalId: "t-eng|c-rel",
                    recipientType: "channel",
                    recipientTarget: "t-eng|c-rel|msg-rel-1"
                ),
                whereLabel: "#release-ops · Platform · Teams Channel",
                messages: [
                    MessageItem(id: "chm1", threadId: "teams-live-ch-t-eng-c-rel", authorName: "Priya Nair", isFromUser: false, body: "@Jordan are we green to ship the macOS 0.4.0 DMG after smoke checks? Build artifacts are ready in [Release #42](https://github.com/acme/copycat/releases).", timestamp: now.addingTimeInterval(-960))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "teams-live-demo-mention",
                    source: .teams,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .high,
                    isUnread: true,
                    senderName: "Sam Patel",
                    channelOrWorkspace: "Platform Engineering",
                    title: "Platform Engineering",
                    preview: "Sam Patel: @Jordan quick sanity check on the SQLite FTS5 migration PR?",
                    whyBadge: "Mentioned",
                    updatedAt: now.addingTimeInterval(-1320),
                    externalId: "19:demo-group",
                    recipientType: "chat",
                    recipientTarget: "Platform Engineering"
                ),
                whereLabel: "Platform Engineering on Microsoft Teams",
                messages: [
                    MessageItem(id: "gm0", threadId: "teams-live-demo-mention", authorName: "Maya Chen", isFromUser: false, body: "Heads up — FTS5 index rebuild took 4ms on 12k rows after switching to WAL mode.", timestamp: now.addingTimeInterval(-1980)),
                    MessageItem(id: "gm1a", threadId: "teams-live-demo-mention", authorName: "Sam Patel", isFromUser: false, body: "Nice, that's way faster than expected.", timestamp: now.addingTimeInterval(-1820)),
                    MessageItem(id: "gm1b", threadId: "teams-live-demo-mention", authorName: "Sam Patel", isFromUser: false, body: "I also checked memory overhead — stayed flat around 48 MB.", timestamp: now.addingTimeInterval(-1780)),
                    MessageItem(id: "gm1c", threadId: "teams-live-demo-mention", authorName: "You", isFromUser: true, body: "Awesome, make sure the schema migration keeps existing drafts intact.", timestamp: now.addingTimeInterval(-1560)),
                    MessageItem(id: "gm1d", threadId: "teams-live-demo-mention", authorName: "Priya Nair", isFromUser: false, body: "Verified with the upgrade test suite — zero data loss on relaunch.", timestamp: now.addingTimeInterval(-1440)),
                    MessageItem(id: "gm1", threadId: "teams-live-demo-mention", authorName: "Sam Patel", isFromUser: false, body: "@Jordan quick sanity check on the SQLite FTS5 migration PR?", timestamp: now.addingTimeInterval(-1320))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "teams-live-demo-replied",
                    source: .teams,
                    scope: .work,
                    bucket: .inProgress,
                    replyState: .youReplied,
                    priority: .low,
                    isUnread: false,
                    senderName: "Design Systems",
                    channelOrWorkspace: "Design Systems",
                    title: "Design Systems",
                    preview: "You: Looks clean — ship the 1px hairline border tokens today.",
                    whyBadge: "You replied",
                    updatedAt: now.addingTimeInterval(-2400)
                ),
                whereLabel: "Design Systems on Microsoft Teams",
                messages: [
                    MessageItem(id: "gm2", threadId: "teams-live-demo-replied", authorName: "You", isFromUser: true, body: "Looks clean — ship the 1px hairline border tokens today.", timestamp: now.addingTimeInterval(-2400))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "outlook-live-demo-muted",
                    source: .outlook,
                    scope: .work,
                    bucket: .hidden,
                    replyState: .automated,
                    priority: .low,
                    isUnread: false,
                    senderName: "GitHub Actions",
                    channelOrWorkspace: nil,
                    title: "[PR build succeeded] api-gateway #418",
                    preview: "All 142 unit and contract checks passed in 1m 14s.",
                    hiddenReason: "CI / DevOps",
                    updatedAt: now.addingTimeInterval(-3100)
                ),
                whereLabel: "Outlook · notifications@github.com",
                messages: []
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "orca-pane-demo-1",
                    source: .orca,
                    scope: .work,
                    bucket: .inProgress,
                    replyState: .working,
                    priority: .high,
                    isUnread: false,
                    senderName: "Antigravity",
                    channelOrWorkspace: "api-gateway",
                    projectName: "api-gateway",
                    title: "OAuth 2.1 PKCE token refresh",
                    preview: "Running swift test — validating RFC 8414 discovery & token refresh edge cases",
                    whyBadge: "Working",
                    agentHarness: .antigravity,
                    agentState: .working,
                    updatedAt: now.addingTimeInterval(-25),
                    orcaWorkspaceId: "ws-api",
                    orcaTerminalId: "term_demo_1",
                    branchName: "feat/oauth-pkce-refresh",
                    toolActivity: "run_command: swift test --filter OAuthRefreshTests",
                    worktreePath: "/tmp/demo/api-gateway",
                    workspaceStatus: "in-progress",
                    worktreeComment: "RFC 8414 discovery green; verifying concurrent 401 refresh",
                    stateStartedAt: now.addingTimeInterval(-192),
                    linkedIssueLabel: "PR #418",
                    linkedIssueUrl: "https://github.com/acme/api-gateway/pull/418",
                    isPinned: true
                ),
                whereLabel: "api-gateway · feat/oauth-pkce-refresh · Antigravity",
                messages: [
                    MessageItem(id: "oa1", threadId: "orca-pane-demo-1", authorName: "You", isFromUser: true, body: "Add RFC 8414 dynamic OAuth discovery and automatic refresh on HTTP 401 with zero token loss.", timestamp: now.addingTimeInterval(-240))
                ],
                rawTerminalTail: """
                Building for debugging...
                [4/4] Linking GatewayTests
                Test run started.
                ✔ Test "RFC 9728 protected resource discovery" passed after 0.002s
                ✔ Test "RFC 8414 authorization server metadata" passed after 0.001s
                ✔ Test "Concurrent 401 refresh deduplication" passed after 0.018s
                Running integration smoke check against local loopback server...
                """
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "orca-pane-demo-2",
                    source: .orca,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .medium,
                    isUnread: true,
                    senderName: "Claude",
                    channelOrWorkspace: "api-gateway",
                    projectName: "api-gateway",
                    title: "Rate limiter sliding window",
                    preview: "Switched Redis ZSET window to Lua atomic script (0.4ms p99). Want me to open the PR?",
                    whyBadge: "Needs reply",
                    agentHarness: .claude,
                    agentState: .waiting,
                    updatedAt: now.addingTimeInterval(-420),
                    orcaWorkspaceId: "ws-api",
                    orcaTerminalId: "term_demo_2",
                    branchName: "fix/rate-limit-lua"
                ),
                whereLabel: "api-gateway · fix/rate-limit-lua · Claude",
                messages: [
                    MessageItem(id: "oa2", threadId: "orca-pane-demo-2", authorName: "Claude", isFromUser: false, isFromAgent: true, agentHarness: .claude, body: "Switched the Redis sliding window to an atomic Lua script. Benchmarks dropped p99 from 4.8ms to 0.4ms with 0 race failures across 50k concurrent requests. Want me to open the PR?", timestamp: now.addingTimeInterval(-420))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "orca-pane-demo-3",
                    source: .orca,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .medium,
                    isUnread: false,
                    senderName: "Codex",
                    channelOrWorkspace: "web-dashboard",
                    projectName: "web-dashboard",
                    title: "Dark mode contrast audit",
                    preview: "Updated subtle text tokens to WCAG AA 4.6:1 across light and dark palettes. Ready to merge?",
                    whyBadge: "Needs reply",
                    agentHarness: .codex,
                    agentState: .waiting,
                    updatedAt: now.addingTimeInterval(-1400),
                    orcaWorkspaceId: "ws-web",
                    orcaTerminalId: "term_demo_3",
                    branchName: "polish/dark-contrast"
                ),
                whereLabel: "web-dashboard · polish/dark-contrast · Codex",
                messages: [
                    MessageItem(id: "oa3", threadId: "orca-pane-demo-3", authorName: "Codex", isFromUser: false, isFromAgent: true, agentHarness: .codex, body: "Updated subtle text tokens to WCAG AA 4.6:1 across light and dark palettes. All visual diffs verified cleanly. Ready to merge?", timestamp: now.addingTimeInterval(-1400))
                ]
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "orca-pane-demo-4",
                    source: .orca,
                    scope: .work,
                    bucket: .closed,
                    replyState: .none,
                    priority: .low,
                    isUnread: false,
                    senderName: "Claude",
                    channelOrWorkspace: "mobile-sdk",
                    projectName: "mobile-sdk",
                    title: "Swift 6 strict concurrency cleanup",
                    preview: "All Sendable warnings resolved across 14 files.",
                    agentHarness: .claude,
                    agentState: .done,
                    updatedAt: now.addingTimeInterval(-3600),
                    orcaWorkspaceId: "ws-mob",
                    orcaTerminalId: "term_demo_4",
                    branchName: "main"
                ),
                whereLabel: "mobile-sdk · main · Claude",
                messages: [
                    MessageItem(id: "oa4", threadId: "orca-pane-demo-4", authorName: "Claude", isFromUser: false, isFromAgent: true, agentHarness: .claude, body: "All Sendable warnings resolved across 14 files. Build and test suite are green.", timestamp: now.addingTimeInterval(-3600))
                ]
            )
        ]

        let launchFolder = InboxFolder(id: "folder-demo-launch", name: "Q4 Launch", colorName: "orange", sortOrder: 0)
        let leadershipFolder = InboxFolder(id: "folder-demo-lead", name: "Architecture", colorName: "blue", sortOrder: 1)
        try? await controller.database.saveFolder(launchFolder)
        try? await controller.database.saveFolder(leadershipFolder)

        try? await controller.database.upsertThreads(rows, preserveUserBucket: false, pruneSource: nil)
        try? await controller.database.assignFolder(threadId: "teams-live-demo-1", folderId: launchFolder.id)
        try? await controller.database.assignFolder(threadId: "outlook-live-demo-1", folderId: leadershipFolder.id)
        try? await controller.database.setStarred(threadId: "teams-live-demo-1", isStarred: true)
        await controller.reloadAll()
    }

    /// Stress fixture for `break-ui` verification: long German compound names, huge counts, 12+ agents across projects, long unbreakable branch names.
    private static func populateBreakUIFixture(controller: WorkspaceController) async {
        let now = Date()
        var stressRows: [ThreadDetail] = [
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "teams-live-stress-1",
                    source: .teams,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .urgent,
                    isUnread: true,
                    senderName: "Maximilian-Christopher Freiherr von Donau-Dampfschifffahrtsgesellschaft",
                    channelOrWorkspace: "Ultra-Long-Channel-Name-With-Zero-Break-Spaces-2026",
                    title: "Superlongunbreakableidentifier_without_any_spaces_or_hyphens_whatsoever_testing_horizontal_overflow_resilience",
                    preview: "Testing emoji 🚀🔥 and Japanese 日本語テキスト plus unbreakable email very.long.engineering.distribution.list@subdomain.enterprise.example.com",
                    whyBadge: "Mentioned",
                    updatedAt: now.addingTimeInterval(-60)
                ),
                whereLabel: "Stress test channel",
                messages: []
            ),
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "outlook-live-stress-2",
                    source: .outlook,
                    scope: .work,
                    bucket: .needsYou,
                    replyState: .needsYourReply,
                    priority: .medium,
                    isUnread: false,
                    senderName: "A",
                    channelOrWorkspace: nil,
                    title: "X",
                    preview: "",
                    updatedAt: now.addingTimeInterval(-120)
                ),
                whereLabel: "Outlook · a@example.com",
                messages: []
            )
        ]

        for idx in 1...12 {
            let proj = idx <= 4 ? "enterprise-monorepo-platform-core" : (idx <= 8 ? "data-pipeline-orchestrator" : "quiet-legacy-service")
            stressRows.append(ThreadDetail(
                summary: InboxRowSummary(
                    id: "orca-pane-stress-\(idx)",
                    source: .orca,
                    scope: .work,
                    bucket: idx <= 2 ? .inProgress : (idx <= 4 ? .needsYou : .closed),
                    replyState: idx <= 2 ? .working : (idx <= 4 ? .needsYourReply : .none),
                    priority: .medium,
                    isUnread: idx == 3,
                    senderName: idx % 2 == 0 ? "Claude" : "Antigravity",
                    channelOrWorkspace: proj,
                    projectName: proj,
                    title: "Session \(idx) — Refactoring distributed event queue backpressure handler across workers",
                    preview: "Inspecting worker pool metrics and verifying zero dropped frames under burst load.",
                    agentHarness: idx % 2 == 0 ? .claude : .antigravity,
                    agentState: idx <= 2 ? .working : (idx <= 4 ? .waiting : .done),
                    updatedAt: now.addingTimeInterval(Double(-idx * 300)),
                    orcaWorkspaceId: "ws-\(idx)",
                    orcaTerminalId: "term_\(idx)",
                    branchName: "feat/very-long-feature-branch-name-for-overflow-testing-\(idx)"
                ),
                whereLabel: "\(proj) · feat/very-long-branch · Agent",
                messages: []
            ))
        }

        try? await controller.database.upsertThreads(stressRows, preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()
    }
}
