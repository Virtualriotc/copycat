import Foundation
import SQLite3
import Testing
@testable import SingleWorkspaceCore

@Suite("SingleWorkspaceCore — Smart Orca Signals, OAuth 2.1 Discovery, Teams/Outlook Noise Filters, Honest Outbox & SQLite")
struct CoreTests {

    @Test("Orca parser groups by project, strips noise, and only flags genuine questions/approvals as Needs reply")
    func orcaSmartAttentionAndTerminalCleaning() {
        let reposJSON = """
        {"ok":true,"result":{"repos":[
            {"id":"r1","displayName":"api-gateway","path":"/Users/dev/projects/api-gateway","addedAt":1794303718493},
            {"id":"r2","displayName":"web-dashboard","path":"/Users/dev/projects/web-dashboard","addedAt":1797591171800}
        ]}}
        """
        let projects = OrcaBridge.parseProjects(from: reposJSON)
        #expect(projects.count == 2)
        #expect(projects[0].name == "api-gateway")

        let terminalJSON = """
        {"ok":true,"result":{
            "terminals":[
                {"handle":"term_abc","tabId":"tab1","leafId":"leaf1","title":"Antigravity CLI · Working task","connected":true,"writable":true,"lastOutputAt":1797594794555},
                {"handle":"term_def","tabId":"tab2","leafId":"leaf2","title":"✳ PR Review Question","connected":true,"writable":true,"lastOutputAt":1797576381030},
                {"handle":"term_ghi","tabId":"tab3","leafId":"leaf3","title":"Cleanup finished","connected":true,"writable":true,"lastOutputAt":1797576381030}
            ],
            "visualLayouts":[
                {"worktreeId":"w1","root":{"type":"group","tabs":[
                    {"tabId":"tab1","title":"AUTH-42","panes":{"type":"terminal","handle":"term_abc","tabId":"tab1","leafId":"leaf1"}},
                    {"tabId":"tab2","title":"⚑ 1 needs you · Antigravity CLI · PR Review Question","panes":{"type":"terminal","handle":"term_def","tabId":"tab2","leafId":"leaf2"}},
                    {"tabId":"tab3","title":"Cleanup finished","panes":{"type":"terminal","handle":"term_ghi","tabId":"tab3","leafId":"leaf3"}}
                ]}}
            ]
        }}
        """
        let termIndex = OrcaBridge.parseTerminalIndex(from: terminalJSON)
        #expect(termIndex["tab1:leaf1"]?.tabTitle == "AUTH-42")

        let now = Date(timeIntervalSince1970: 1797594800)
        let worktrees: [[String: Any]] = [
            [
                "repoId": "r1",
                "repo": "api-gateway",
                "worktreeId": "w1",
                "displayName": "main",
                "branch": "refs/heads/main",
                "path": "/Users/dev/projects/api-gateway",
                "isArchived": false,
                // Worktree-level unread MUST NOT promote old/finished non-asking sibling tabs into Needs reply
                "unread": true,
                "agents": [
                    [
                        "paneKey": "tab1:leaf1",
                        "state": "working",
                        "agentType": "antigravity",
                        "prompt": "Fix OAuth refresh",
                        "toolName": "run_command",
                        "toolInput": "swift test",
                        "updatedAt": 1797594790000.0
                    ],
                    [
                        "paneKey": "tab2:leaf2",
                        "state": "done",
                        "agentType": "claude",
                        "prompt": "Check migration",
                        "lastAssistantMessage": "Checked `schema.sql` and [Vercel](https://vercel.com/deploy). Ready to merge — want me to push?",
                        "updatedAt": 1797594500000.0
                    ],
                    [
                        "paneKey": "tab3:leaf3",
                        "state": "done",
                        "agentType": "claude",
                        "prompt": "Check stray processes",
                        "lastAssistantMessage": "All clear — nothing was left running.",
                        "updatedAt": 1797594600000.0
                    ]
                ]
            ]
        ]

        let sessions = OrcaBridge.parseSessions(worktrees: worktrees, terminalIndex: termIndex, now: now)
        #expect(sessions.count == 3)

        // 1. Working session sorted first
        #expect(sessions[0].tabTitle == "AUTH-42")
        #expect(sessions[0].state == .working)
        #expect(sessions[0].replyState == .working)

        // 2. Finished agent asking a question -> Needs reply + clean markdown-free preview
        #expect(sessions[1].tabTitle == "PR Review Question")
        #expect(sessions[1].state == .waiting)
        #expect(sessions[1].replyState == .needsYourReply)
        #expect(!sessions[1].preview.contains("`"))
        #expect(!sessions[1].preview.contains("https://"))

        // 3. Finished non-asking "All clear" agent -> stays quiet `.done` (NEVER floods Needs reply!)
        #expect(sessions[2].tabTitle == "Cleanup finished")
        #expect(sessions[2].state == .done)
        #expect(sessions[2].replyState == .none)

        // Verify ANSI & ASCII divider wall cleaning in terminal tail
        let rawTail = [
            "────────────────────────",
            "\u{001B}[32m✔ Test passed\u{001B}[0m",
            "   ",
            "   ",
            "Press Ctrl+C to exit · 42% context left",
            "Next line"
        ]
        let cleanedTail = OrcaBridge.cleanTerminalTail(rawTail)
        #expect(cleanedTail == "✔ Test passed\n\nNext line")
    }

    @Test("Teams smart classifier distinguishes 1:1 DMs, small groups, large broadcast chats, mentions & youReplied")
    func teamsSmartGroupAndMentionRouting() {
        let myId = "user-jordan"
        let myEmail = "jordan@acme.example.com"
        let myName = "Jordan Lee"

        // Case 1: 1:1 DM where other person wrote last -> Needs reply
        let dmChat: [String: Any] = [
            "id": "19:dm-1",
            "chatType": "oneOnOne",
            "viewpoint": ["lastMessageReadDateTime": "2026-12-18T11:00:00Z"],
            "members": [
                ["userId": myId, "displayName": myName, "email": myEmail],
                ["userId": "user-maya", "displayName": "Maya Chen", "email": "maya@acme.example.com"]
            ]
        ]
        let dmMeta = M365MCPClient.extractChatMeta(chat: dmChat, myUserId: myId, myEmail: myEmail)
        let dmMsgs: [[String: Any]] = [
            ["id": "1", "from": ["user": ["id": "user-maya", "displayName": "Maya Chen"]], "createdDateTime": "2026-12-18T11:20:00Z", "readableText": "Are you free to review?"]
        ]
        let dmThread = M365MCPClient.buildTeamsThread(meta: dmMeta, rawMessages: dmMsgs, myUserId: myId, myDisplayName: myName)
        #expect(dmThread?.summary.bucket == .needsYou)
        #expect(dmThread?.summary.replyState == .needsYourReply)
        #expect(dmThread?.summary.recipientTarget == "maya@acme.example.com")

        // Case 2: Small group (4 people) where you replied last + trailing empty reaction -> Waiting (youReplied)
        let smallGroup: [String: Any] = [
            "id": "19:small-group",
            "chatType": "group",
            "topic": "Design Systems",
            "members": [
                ["userId": myId, "displayName": myName, "email": myEmail],
                ["userId": "u2", "displayName": "Alex Rivera", "email": "alex@acme.example.com"],
                ["userId": "u3", "displayName": "Sam Patel", "email": "sam@acme.example.com"],
                ["userId": "u4", "displayName": "Maya Chen", "email": "maya@acme.example.com"]
            ]
        ]
        let sgMeta = M365MCPClient.extractChatMeta(chat: smallGroup, myUserId: myId, myEmail: myEmail)
        let sgMsgs: [[String: Any]] = [
            ["id": "1", "from": ["user": ["id": "u2", "displayName": "Alex Rivera"]], "createdDateTime": "2026-12-18T11:40:00Z", "readableText": "Updated border tokens"],
            ["id": "2", "from": ["user": ["id": myId, "displayName": myName]], "createdDateTime": "2026-12-18T11:45:00Z", "readableText": "Looks great!"],
            ["id": "3", "from": ["user": ["id": "u2", "displayName": "Alex Rivera"]], "createdDateTime": "2026-12-18T11:46:00Z", "readableText": ""]
        ]
        let sgThread = M365MCPClient.buildTeamsThread(meta: sgMeta, rawMessages: sgMsgs, myUserId: myId, myDisplayName: myName)
        #expect(sgThread?.summary.bucket == .inProgress)
        #expect(sgThread?.summary.replyState == .youReplied)

        // Case 3: Large 10-person meeting chat WITHOUT mention -> Muted (prevents Inbox flood!)
        let largeMembers = [["userId": myId, "displayName": myName, "email": myEmail]]
            + (1...9).map { ["userId": "u\($0)", "displayName": "Member \($0)", "email": "m\($0)@acme.example.com"] }
        let largeChat: [String: Any] = [
            "id": "19:all-hands",
            "chatType": "meeting",
            "topic": "All Engineering Standup",
            "members": largeMembers
        ]
        let largeMeta = M365MCPClient.extractChatMeta(chat: largeChat, myUserId: myId, myEmail: myEmail)
        let passiveMsgs: [[String: Any]] = [
            ["id": "1", "from": ["user": ["id": "u1", "displayName": "Member 1"]], "createdDateTime": "2026-12-18T10:00:00Z", "readableText": "Slides uploaded to SharePoint."]
        ]
        let mutedLarge = M365MCPClient.buildTeamsThread(meta: largeMeta, rawMessages: passiveMsgs, myUserId: myId, myDisplayName: myName)
        #expect(mutedLarge?.summary.bucket == .hidden)
        #expect(mutedLarge?.summary.hiddenReason == "Meeting chat (10)")

        // Case 4: Same large meeting chat WITH explicit @Jordan mention -> surfaces to Needs reply!
        let mentionedMsgs: [[String: Any]] = [
            ["id": "2", "from": ["user": ["id": "u1", "displayName": "Member 1"]], "createdDateTime": "2026-12-18T10:05:00Z", "readableText": "@Jordan can you take the rollout check?"]
        ]
        let mentionedLarge = M365MCPClient.buildTeamsThread(meta: largeMeta, rawMessages: mentionedMsgs, myUserId: myId, myDisplayName: myName)
        #expect(mentionedLarge?.summary.bucket == .needsYou)
        #expect(mentionedLarge?.summary.replyState == .needsYourReply)
        #expect(mentionedLarge?.summary.whyBadge == "Mentioned")

        // Case 5: Pure 1:1 closing acknowledgment ("awesome!!" after you replied) -> calm Waiting, NOT Needs reply
        let ackMsgs: [[String: Any]] = [
            ["id": "10", "from": ["user": ["id": myId, "displayName": myName]], "createdDateTime": "2026-12-18T11:10:00Z", "readableText": "Shipped the fix!"],
            ["id": "11", "from": ["user": ["id": "user-maya", "displayName": "Maya Chen"]], "createdDateTime": "2026-12-18T11:12:00Z", "readableText": "awesome!!"]
        ]
        let ackThread = M365MCPClient.buildTeamsThread(meta: dmMeta, rawMessages: ackMsgs, myUserId: myId, myDisplayName: myName)
        #expect(ackThread?.summary.bucket == .inProgress)
        #expect(ackThread?.summary.whyBadge == "Acknowledged")
    }

    @Test("Outlook classifier mutes CI/newsletters/alerts and OAuth 2.1 RFC 8414 parser validates URLs")
    func outlookNoiseAndOAuthMetadataDiscovery() {
        let ciMail: [String: Any] = [
            "id": "m1",
            "subject": "[PR build succeeded] api-gateway",
            "bodyPreview": "Build passed",
            "isRead": false,
            "receivedDateTime": "2026-12-18T11:52:30Z",
            "from": ["emailAddress": ["name": "Azure DevOps", "address": "azuredevops@microsoft.com"]]
        ]
        #expect(M365MCPClient.buildOutlookThread(rawMail: ciMail, myEmail: "jordan@acme.example.com")?.summary.bucket == .hidden)

        let newsletterMail: [String: Any] = [
            "id": "m2",
            "subject": "Weekly digest",
            "bodyPreview": "New listings",
            "isRead": false,
            "receivedDateTime": "2026-12-18T11:50:00Z",
            "from": ["emailAddress": ["name": "Alerts", "address": "alerts@listings.example.com"]]
        ]
        #expect(M365MCPClient.buildOutlookThread(rawMail: newsletterMail, myEmail: "jordan@acme.example.com")?.summary.hiddenReason == "Newsletter / Alert")

        let humanMail: [String: Any] = [
            "id": "m3",
            "subject": "Architecture review notes",
            "bodyPreview": "Hi Jordan, quick check before tomorrow.",
            "isRead": false,
            "receivedDateTime": "2026-12-18T11:40:00Z",
            "from": ["emailAddress": ["name": "Alex Rivera", "address": "alex@acme.example.com"]]
        ]
        let humanThread = M365MCPClient.buildOutlookThread(rawMail: humanMail, myEmail: "jordan@acme.example.com")
        #expect(humanThread?.summary.bucket == .needsYou)
        #expect(humanThread?.summary.replyState == .needsYourReply)
        #expect(humanThread?.summary.senderName == "Alex Rivera")

        // Flat string `from` fallback + German calendar RSVP muting
        let flatRSVP: [String: Any] = [
            "id": "m4",
            "subject": "Angenommen: Weekly Sync",
            "bodyPreview": "",
            "isRead": false,
            "receivedDateTime": "2026-12-18T11:30:00Z",
            "from": "Maya Chen <maya@acme.example.com>"
        ]
        let rsvpThread = M365MCPClient.buildOutlookThread(rawMail: flatRSVP, myEmail: "jordan@acme.example.com")
        #expect(rsvpThread?.summary.senderName == "Maya Chen")
        #expect(rsvpThread?.summary.bucket == .hidden)
        #expect(rsvpThread?.summary.hiddenReason == "Calendar RSVP")

        // SmartLabelEngine local suggestions & Gmail-style auto-label rule matching
        let suggestions = SmartLabelEngine.suggestLabels(for: humanThread!.summary, existingFolders: [])
        #expect(suggestions.contains("Meetings"))
        let autoRule = FolderRule(folderId: "f-vip", matchKind: "sender", matchValue: "alex@acme.example.com", displayLabel: "Alex Rivera")
        #expect(SmartLabelEngine.matchFolderId(for: humanThread!.summary, rules: [autoRule]) == "f-vip")

        // RFC 8414 metadata parsing + endpoint scheme validation
        let metaJSON: [String: Any] = [
            "authorization_endpoint": "https://auth.example.com/oauth/authorize",
            "token_endpoint": "https://auth.example.com/oauth/token",
            "registration_endpoint": "https://auth.example.com/oauth/register",
            "scopes_supported": ["openid", "mcp"]
        ]
        let meta = M365MCPClient.parseOAuthMetadata(json: metaJSON)
        #expect(meta?.authorizationEndpoint.absoluteString == "https://auth.example.com/oauth/authorize")
        #expect(meta?.scope == "mcp")
        #expect(M365MCPClient.validateEndpointURL("https://mcp.example.com/mcp") != nil)
        #expect(M365MCPClient.validateEndpointURL("http://127.0.0.1:8787/mcp") != nil)
        #expect(M365MCPClient.validateEndpointURL("http://insecure.example.com/mcp") == nil)

        // Streamable HTTP SSE envelope parsing
        let sse = "event: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"ok\":true}}\n\n"
        let env = M365MCPClient.parseMCPResponseEnvelope(data: Data(sse.utf8), expectedId: 7)
        #expect((env?["id"] as? Int) == 7)

        // Local MCP discovery parses both JSON (Claude/Cursor) and TOML (Codex) and prioritizes workspace chat MCPs
        let jsonConfig = """
        {"mcpServers":{
            "docs":{"url":"https://docs.example.com/mcp"},
            "acme-chat":{"url":"https://chat.acme.example.com/api/mcp"}
        }}
        """
        let parsedJSON = LocalMCPDiscovery.parseJSONConfig(data: Data(jsonConfig.utf8), sourceLabel: "Claude Code")
        #expect(parsedJSON.count == 2)
        #expect(parsedJSON.first(where: { $0.name == "acme-chat" })?.isLikelyWorkspaceChat == true)
        #expect(parsedJSON.first(where: { $0.name == "docs" })?.isLikelyWorkspaceChat == false)

        let tomlConfig = """
        [mcp_servers.company-chat]
        url = "https://chat.company.example.com/mcp"
        [mcp_servers.company-chat.http_headers]
        url = "https://ignored.example.com"
        """
        let parsedTOML = LocalMCPDiscovery.parseCodexTOML(text: tomlConfig, sourceLabel: "Codex")
        #expect(parsedTOML.count == 1)
        #expect(parsedTOML[0].name == "company-chat")
        #expect(parsedTOML[0].url == "https://chat.company.example.com/mcp")

        // Outlook HTML body cleaner strips <head>, <style>, comments, CAUTION banners, preserves clickable links, and decodes entities
        let rawHTML = """
        <html><head><style><!-- body { font-family: Arial; } --></style></head>
        <body>
        <div>CAUTION: Do not click links or open attachments unless you recognize the sender.</div>
        <p>Hi Jordan &#8212; can we ship the <a href="https://github.com/acme/api/pull/42">OAuth PR #42</a> today&#63;</p>
        <ul><li>EU-West &lt; 90ms</li><li>Zero regressions &copy; 2026</li></ul>
        </body></html>
        """
        let cleanProse = M365MCPClient.stripHTML(rawHTML)
        #expect(!cleanProse.contains("font-family"))
        #expect(!cleanProse.contains("CAUTION:"))
        #expect(cleanProse.contains("[OAuth PR #42](https://github.com/acme/api/pull/42)"))
        #expect(cleanProse.contains("• EU-West < 90ms"))
        #expect(cleanProse.contains("© 2026"))

        // Outlook To/CC/Attachments extraction
        let richMail: [String: Any] = [
            "id": "m-rich",
            "subject": "Q4 Budget",
            "bodyPreview": "Attached deck",
            "isRead": false,
            "hasAttachments": true,
            "receivedDateTime": "2026-12-18T11:45:00Z",
            "from": ["emailAddress": ["name": "Alex Rivera", "address": "alex@acme.example.com"]],
            "toRecipients": [["emailAddress": ["name": "Jordan Lee", "address": "jordan@acme.example.com"]]],
            "ccRecipients": [["emailAddress": ["name": "Maya Chen", "address": "maya@acme.example.com"]]]
        ]
        let richThread = M365MCPClient.buildOutlookThread(rawMail: richMail, myEmail: "jordan@acme.example.com")
        #expect(richThread?.summary.hasAttachments == true)
        #expect(richThread?.summary.toRecipientsSummary == "Jordan Lee")
        #expect(richThread?.summary.ccRecipientsSummary == "Maya Chen")

        // Teams Channel thread builder surfaces @mentions into Needs reply with `#channel` label
        let ch = TeamsChannelDescriptor(teamId: "t1", teamName: "Platform", channelId: "c1", displayName: "release-ops")
        let chMsgs: [[String: Any]] = [
            ["id": "cm1", "from": ["user": ["id": "u2", "displayName": "Sam Patel"]], "createdDateTime": "2026-12-18T12:00:00Z", "readableText": "@Jordan can we cut 0.4.0 today?"]
        ]
        let chThread = M365MCPClient.buildTeamsChannelThread(channel: ch, rawMessages: chMsgs, myUserId: "me", myDisplayName: "Jordan Lee")
        #expect(chThread?.summary.bucket == .needsYou)
        #expect(chThread?.summary.channelOrWorkspace == "#release-ops")
        #expect(chThread?.summary.recipientType == "channel")
    }

    @Test("SQLite non-destructive pruning, read-state preservation, time-based Snooze wake-up, and Agent Handoff linking")
    func sqliteTrustAndRetentionGates() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let starredMail = ThreadDetail(
            summary: InboxRowSummary(id: "outlook-live-star", source: .outlook, scope: .work, bucket: .needsYou, priority: .high, isUnread: true, senderName: "Alex", title: "Important", preview: "Keep me", updatedAt: t0),
            whereLabel: "Outlook",
            messages: []
        )
        let normalMail = ThreadDetail(
            summary: InboxRowSummary(id: "outlook-live-old", source: .outlook, scope: .work, bucket: .needsYou, priority: .medium, isUnread: true, senderName: "Bob", title: "Old", preview: "Prune me", updatedAt: t0),
            whereLabel: "Outlook",
            messages: []
        )
        let orcaAgent = ThreadDetail(
            summary: InboxRowSummary(id: "orca-pane-1", source: .orca, scope: .work, bucket: .inProgress, priority: .high, isUnread: false, senderName: "Claude", projectName: "api-gateway", title: "Investigate bug", preview: "Working", agentHarness: .claude, agentState: .working, updatedAt: t0),
            whereLabel: "api-gateway",
            messages: []
        )

        try await db.upsertThreads([starredMail, normalMail, orcaAgent], preserveUserBucket: false, pruneSource: nil)
        try await db.setStarred(threadId: "outlook-live-star", isStarred: true)
        try await db.markRead(threadId: "outlook-live-star")
        try await db.linkThreads(humanThreadId: "outlook-live-star", agentThreadId: "orca-pane-1")

        // Re-sync with an empty Outlook batch + pruneSource: starred thread MUST survive, unstarred old mail prunes
        try await db.upsertThreads([], preserveUserBucket: true, pruneSource: .outlook)
        let survived = try await db.fetchThreadDetail(id: "outlook-live-star")
        #expect(survived != nil)
        #expect(survived?.summary.isStarred == true)
        #expect(survived?.summary.linkedThreadId == "orca-pane-1")
        #expect(try await db.fetchThreadDetail(id: "outlook-live-old") == nil)

        // Re-syncing unchanged timestamp MUST NOT resurrect isUnread back to true!
        try await db.upsertThreads([starredMail], preserveUserBucket: true, pruneSource: nil)
        #expect(try await db.fetchThreadDetail(id: "outlook-live-star")?.summary.isUnread == false)

        // Time-based Snooze wake-up: past due wakes to needsYou + unread; future stays inProgress
        try await db.snoozeThread(threadId: "outlook-live-star", until: Date().addingTimeInterval(-60))
        let woken = try await db.wakeDueSnoozedThreads(now: Date())
        #expect(woken == ["outlook-live-star"])
        let afterWake = try await db.fetchThreadDetail(id: "outlook-live-star")
        #expect(afterWake?.summary.bucket == .needsYou)
        #expect(afterWake?.summary.isUnread == true)
        #expect(afterWake?.summary.snoozeUntil == nil)
    }

    @Test("SQLite cleanly upgrades legacy v0.3 schema on disk without losing rows")
    func legacySchemaUpgradeOnDisk() async throws {
        let tmpPath = FileManager.default.temporaryDirectory
            .appendingPathComponent("copycat-legacy-upgrade-\(UUID().uuidString).sqlite").path
        defer {
            try? FileManager.default.removeItem(atPath: tmpPath)
            try? FileManager.default.removeItem(atPath: tmpPath + "-wal")
            try? FileManager.default.removeItem(atPath: tmpPath + "-shm")
        }

        // Create a real legacy v0.3 SQLite DB missing snooze_until / linked_thread_id / folder_id / etc.
        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(tmpPath, &rawDB, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
        let legacyDDL = """
        CREATE TABLE threads (
            id TEXT PRIMARY KEY,
            source TEXT NOT NULL,
            scope TEXT NOT NULL,
            bucket TEXT NOT NULL,
            priority INTEGER NOT NULL,
            is_unread INTEGER NOT NULL,
            sender_name TEXT NOT NULL,
            channel_or_workspace TEXT,
            title TEXT NOT NULL,
            preview TEXT NOT NULL,
            where_label TEXT NOT NULL,
            why_badge TEXT,
            hidden_reason TEXT,
            agent_harness TEXT,
            agent_state TEXT,
            status_callout TEXT,
            agent_ask_title TEXT,
            agent_ask_body TEXT,
            draft_recipient_label TEXT,
            drafted_reply TEXT,
            options_prompt TEXT,
            raw_terminal_tail TEXT,
            orca_workspace_id TEXT,
            orca_terminal_id TEXT,
            branch_name TEXT,
            updated_at REAL NOT NULL
        );
        INSERT INTO threads (id, source, scope, bucket, priority, is_unread, sender_name, title, preview, where_label, updated_at)
        VALUES ('teams-live-legacy', 'teams', 'work', 'needsYou', 3, 1, 'Maya Chen', 'Legacy thread', 'Still here', 'Teams', 1760000000);
        """
        #expect(sqlite3_exec(rawDB, legacyDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        // Opening with LocalDatabase MUST upgrade cleanly and preserve the legacy row
        let upgraded = try LocalDatabase(path: tmpPath)
        let row = try await upgraded.fetchThreadDetail(id: "teams-live-legacy")
        #expect(row != nil)
        #expect(row?.summary.senderName == "Maya Chen")
        try await upgraded.snoozeThread(threadId: "teams-live-legacy", until: Date().addingTimeInterval(3600))
        #expect(try await upgraded.fetchThreadDetail(id: "teams-live-legacy")?.summary.snoozeUntil != nil)
    }

    @Test("Outbox 5-second undo cancels before delivery AND failed delivery never reports dispatched")
    func outboxUndoAndHonestFailure() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let outbox = OutboxEngine(database: db, graceIntervalSeconds: 0.25)

        actor Counter {
            var calls = 0
            func inc() { calls += 1 }
            func value() -> Int { calls }
        }
        let deliveryCalls = Counter()

        let cancelledAction = try await outbox.enqueue(
            threadId: "t1",
            source: .teams,
            targetLabel: "Maya Chen",
            body: "Test",
            originalDraft: nil,
            performDelivery: { _ in
                await deliveryCalls.inc()
                return ExternalDeliveryResult(delivered: true, message: "Delivered")
            },
            onResult: { _, _ in }
        )
        #expect(await outbox.cancel(actionId: cancelledAction.id) == true)
        try await Task.sleep(nanoseconds: 350_000_000)
        #expect(await deliveryCalls.value() == 0)

        let fastOutbox = OutboxEngine(database: db, graceIntervalSeconds: 0.04)
        actor StatusBox {
            var status: OutboxAction.Status?
            func set(_ s: OutboxAction.Status) { status = s }
            func get() -> OutboxAction.Status? { status }
        }
        let box = StatusBox()

        let failedAction = try await fastOutbox.enqueue(
            threadId: "t2",
            source: .teams,
            targetLabel: "Platform Engineering",
            body: "Will not fake send",
            originalDraft: "Will not fake send",
            performDelivery: { _ in
                ExternalDeliveryResult(delivered: false, message: "Not signed in")
            },
            onResult: { action, _ in
                await box.set(action.status)
            }
        )
        for _ in 0..<40 {
            if await box.get() != nil { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(await box.get() == .failed)
        // Late Undo after dispatch starts MUST return false and pendingTasks MUST be drained (zero leak)
        #expect(await fastOutbox.cancel(actionId: failedAction.id) == false)
        #expect(await fastOutbox.pendingCount() == 0)
        let diffs = try await db.fetchStyleDiffs()
        #expect(diffs.isEmpty)
    }

    @Test("SQLite purges legacy demo data, isolates personal scope, and preserves user Done triage on batch sync")
    func sqliteDemoPurgeIsolationAndBatchSync() async throws {
        let db = try LocalDatabase(path: ":memory:")

        let legacyDemo = ThreadDetail(
            summary: InboxRowSummary(id: "demo-seed-1", source: .teams, scope: .work, bucket: .needsYou, priority: .urgent, isUnread: true, senderName: "Demo", title: "Fake", preview: "Fake", updatedAt: Date()),
            whereLabel: "Demo",
            messages: []
        )
        let realOrca = ThreadDetail(
            summary: InboxRowSummary(id: "orca-pane-live1", source: .orca, scope: .work, bucket: .needsYou, priority: .medium, isUnread: false, senderName: "Antigravity", projectName: "api-gateway", title: "AUTH-42", preview: "Ready", updatedAt: Date(timeIntervalSince1970: 1000)),
            whereLabel: "Orca",
            messages: []
        )
        try await db.upsertThreads([legacyDemo, realOrca], preserveUserBucket: false, pruneSource: nil)
        try await db.purgeLegacyDemoData()

        let remaining = try await db.fetchSummaries(includePersonal: false)
        #expect(remaining.count == 1)
        #expect(remaining[0].id == "orca-pane-live1")

        try await db.updateBucket(threadId: "orca-pane-live1", bucket: .closed)
        try await db.upsertThreads([realOrca], preserveUserBucket: true, pruneSource: .orca)
        let afterSync = try await db.fetchSummaries(includePersonal: false)
        #expect(afterSync.first?.bucket == .closed)

        let personalThread = ThreadDetail(
            summary: InboxRowSummary(id: "wa-real-1", source: .whatsapp, scope: .personal, bucket: .needsYou, priority: .low, isUnread: true, senderName: "Home", title: "Dinner", preview: "7pm", updatedAt: Date()),
            whereLabel: "WhatsApp",
            messages: []
        )
        try await db.upsertThread(personalThread)
        #expect((try await db.fetchSummaries(includePersonal: false)).count == 1)
        #expect((try await db.fetchSummaries(includePersonal: true)).count == 2)

        // Substring fallback search: mid-word "42" matches "AUTH-42" (work only unless includePersonal=true)
        let subHits = try await db.searchFTS(query: "42", includePersonal: false)
        #expect(subHits.count == 1)
        #expect(subHits[0].id == "orca-pane-live1")

        // Slack-style custom folders & stars survive subsequent background syncs and deleting a folder keeps threads safe
        let folder = InboxFolder(id: "f-launch", name: "Launch", colorName: "orange", sortOrder: 0)
        try await db.saveFolder(folder)
        try await db.assignFolder(threadId: "orca-pane-live1", folderId: folder.id)
        try await db.setStarred(threadId: "orca-pane-live1", isStarred: true)

        // Simulate background sync arriving with default folderId=nil, isStarred=false -> MUST preserve user's folder & star!
        try await db.upsertThreads([realOrca], preserveUserBucket: true, pruneSource: .orca)
        let synced = try await db.fetchThreadDetail(id: "orca-pane-live1")
        #expect(synced?.summary.folderId == "f-launch")
        #expect(synced?.summary.isStarred == true)

        try await db.renameFolder(id: "f-launch", name: "Q4 Launch", colorName: "blue")
        #expect((try await db.fetchFolders()).first?.name == "Q4 Launch")

        // Deleting folder clears folder_id on threads WITHOUT deleting the thread itself
        try await db.deleteFolder(id: "f-launch")
        #expect((try await db.fetchFolders()).isEmpty)
        let afterDelete = try await db.fetchThreadDetail(id: "orca-pane-live1")
        #expect(afterDelete != nil)
        #expect(afterDelete?.summary.folderId == nil)
    }

    @Test("TeamsMessageFormatter enforces clean HTML blank-line spacers and escapes special chars")
    func teamsHTMLFormatting() {
        let html = TeamsMessageFormatter.formatHTML("Line 1\n\nLine 2 & <check>", footerText: "Sent via Copycat")
        #expect(html == "<p>Line 1</p><p>&nbsp;</p><p>Line 2 &amp; &lt;check&gt;</p><p>&nbsp;</p><p><em>Sent via Copycat</em></p>")
    }

    @Test("Orca ADE parser extracts workspaceStatus, comments, PR links, pinned priority, subagents, gates, automations & git diff")
    func orcaADETelemetryAndDiffParser() async throws {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let worktrees: [[String: Any]] = [
            [
                "repoId": "repo-1",
                "repo": "api-gateway",
                "worktreeId": "repo-1::/tmp/wt-pinned",
                "displayName": "oauth-refresh",
                "path": "/tmp/wt-pinned",
                "branch": "refs/heads/feat/oauth-refresh",
                "workspaceStatus": "in-review",
                "comment": "All 14 contract tests green",
                "isPinned": true,
                "linkedPR": ["number": 418, "url": "https://github.com/acme/api/pull/418"],
                "agents": [
                    [
                        "paneKey": "tab-p:leaf-1",
                        "agentType": "claude",
                        "state": "done",
                        "stateStartedAt": (now.timeIntervalSince1970 - 90) * 1000.0,
                        "updatedAt": (now.timeIntervalSince1970 - 30) * 1000.0,
                        "lastAssistantMessage": "Ready for your review on PR #418?"
                    ],
                    [
                        "paneKey": "tab-p:leaf-2",
                        "parentPaneKey": "tab-p:leaf-1",
                        "agentType": "codex",
                        "state": "working",
                        "stateStartedAt": (now.timeIntervalSince1970 - 45) * 1000.0,
                        "updatedAt": now.timeIntervalSince1970 * 1000.0,
                        "toolName": "run_command",
                        "toolInput": "swift test"
                    ]
                ]
            ]
        ]

        let sessions = OrcaBridge.parseSessions(worktrees: worktrees, terminalIndex: [:], now: now)
        #expect(sessions.count == 2)
        let child = sessions.first { $0.paneKey == "tab-p:leaf-2" }
        #expect(child?.isPinned == true)
        #expect(child?.workspaceStatus == "in-review")
        #expect(child?.worktreeComment == "All 14 contract tests green")
        #expect(child?.linkedIssueLabel == "PR #418")
        #expect(child?.linkedIssueUrl == "https://github.com/acme/api/pull/418")
        #expect(child?.parentPaneKey == "tab-p:leaf-1")
        #expect(child?.stateStartedAt != nil)

        // Git status + unified diff parser
        let statusOut = """
         M Sources/Auth.swift
        ?? Sources/NewHelper.swift
        R  Sources/Old.swift -> Sources/Renamed.swift
        """
        let diffOut = """
        diff --git a/Sources/Auth.swift b/Sources/Auth.swift
        --- a/Sources/Auth.swift
        +++ b/Sources/Auth.swift
        @@ -1,3 +1,4 @@
         let a = 1
        -let b = 2
        +let b = 3
        +let c = 4
        """
        let snap = OrcaBridge.parseGitStatusAndDiff(
            statusOutput: statusOut,
            diffOutput: diffOut,
            worktreePath: "/tmp/wt-pinned",
            branch: "feat/oauth-refresh"
        )
        #expect(snap.files.count == 3)
        #expect(snap.totalAdditions == 2)
        #expect(snap.totalDeletions == 1)
        #expect(snap.files[0].statusCode == "M")
        #expect(snap.files[1].statusCode == "?")
        #expect(snap.files[2].path == "Sources/Renamed.swift")
        #expect(snap.files[2].statusCode == "R")

        // Decision gates & Automations JSON parsers
        let gatesJSON = #"{"ok":true,"result":{"gates":[{"id":"g-1","title":"Deploy check","prompt":"Approve prod migration?","worktreeId":"repo-1::/tmp/wt-pinned","status":"pending"},{"id":"g-2","title":"Old","status":"resolved"}]}}"#
        let gates = OrcaBridge.parseDecisionGates(from: gatesJSON)
        #expect(gates.count == 1)
        #expect(gates[0].id == "g-1")

        let autoJSON = #"{"ok":true,"result":{"automations":[{"id":"a-1","name":"Daily review","schedule":"daily 09:00","provider":"codex","enabled":true}]}}"#
        let autos = OrcaBridge.parseAutomations(from: autoJSON)
        #expect(autos.count == 1)
        #expect(autos[0].name == "Daily review")

        // SQLite roundtrip for new Orca ADE columns + worktree metadata update
        let db = try LocalDatabase(path: ":memory:")
        let td = ThreadDetail(
            summary: InboxRowSummary(
                id: "orca-pane-tab-p:leaf-1",
                source: .orca,
                scope: .work,
                bucket: .needsYou,
                priority: .high,
                isUnread: true,
                senderName: "Claude",
                projectName: "api-gateway",
                title: "oauth-refresh",
                preview: "Ready",
                agentHarness: .claude,
                agentState: .waiting,
                updatedAt: now,
                orcaWorkspaceId: "repo-1::/tmp/wt-pinned",
                worktreePath: "/tmp/wt-pinned",
                workspaceStatus: "in-progress",
                worktreeComment: "Initial note",
                stateStartedAt: now,
                linkedIssueLabel: "PR #418",
                linkedIssueUrl: "https://github.com/acme/api/pull/418",
                isPinned: true,
                parentPaneKey: nil
            ),
            whereLabel: "api-gateway",
            messages: []
        )
        try await db.upsertThread(td)
        try await db.updateOrcaWorktreeMetadata(worktreeId: "repo-1::/tmp/wt-pinned", workspaceStatus: "in-review", comment: "Updated checkpoint")
        let fetched = try await db.fetchThreadDetail(id: "orca-pane-tab-p:leaf-1")
        #expect(fetched?.summary.worktreePath == "/tmp/wt-pinned")
        #expect(fetched?.summary.workspaceStatus == "in-review")
        #expect(fetched?.summary.worktreeComment == "Updated checkpoint")
        #expect(fetched?.summary.linkedIssueLabel == "PR #418")
        #expect(fetched?.summary.isPinned == true)

        // Clearing worktree comment MUST store NULL (never empty string "")
        try await db.updateOrcaWorktreeMetadata(worktreeId: "repo-1::/tmp/wt-pinned", workspaceStatus: nil, comment: "", clearComment: true)
        #expect(try await db.fetchThreadDetail(id: "orca-pane-tab-p:leaf-1")?.summary.worktreeComment == nil)
    }

    @Test("Cross-feature regressions: Snooze clear on Done/Reply, Outlook/Teams reply persistence across sync, re-link cleanup, and quoted Unicode git diffs")
    func crossFeatureRegressionSuite() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        let mail = ThreadDetail(
            summary: InboxRowSummary(
                id: "outlook-live-reg1",
                source: .outlook,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Alex Rivera",
                title: "Q4 Sign-off",
                preview: "Can we confirm?",
                updatedAt: t0
            ),
            whereLabel: "Outlook",
            messages: [
                MessageItem(id: "m-in", threadId: "outlook-live-reg1", authorName: "Alex Rivera", isFromUser: false, body: "Can we confirm?", timestamp: t0)
            ]
        )
        let agentA = ThreadDetail(
            summary: InboxRowSummary(id: "orca-pane-a", source: .orca, scope: .work, bucket: .inProgress, priority: .medium, isUnread: false, senderName: "Claude", projectName: "api", title: "A", preview: "A", agentHarness: .claude, agentState: .working, updatedAt: t0),
            whereLabel: "api",
            messages: []
        )
        let agentB = ThreadDetail(
            summary: InboxRowSummary(id: "orca-pane-b", source: .orca, scope: .work, bucket: .inProgress, priority: .medium, isUnread: false, senderName: "Codex", projectName: "api", title: "B", preview: "B", agentHarness: .codex, agentState: .working, updatedAt: t0),
            whereLabel: "api",
            messages: []
        )

        try await db.upsertThreads([mail, agentA, agentB], preserveUserBucket: false, pruneSource: nil)

        // 1. Snooze -> Done MUST clear snooze_until so subsequent sync & wakeDueSnoozedThreads NEVER resurrect it
        try await db.snoozeThread(threadId: "outlook-live-reg1", until: Date().addingTimeInterval(-30))
        try await db.updateBucket(threadId: "outlook-live-reg1", bucket: .closed)
        #expect(try await db.fetchThreadDetail(id: "outlook-live-reg1")?.summary.snoozeUntil == nil)
        #expect(try await db.wakeDueSnoozedThreads(now: Date()).isEmpty)
        try await db.upsertThreads([mail], preserveUserBucket: true, pruneSource: nil)
        #expect(try await db.fetchThreadDetail(id: "outlook-live-reg1")?.summary.bucket == .closed)

        // 2. Sent reply on Outlook/Teams MUST survive subsequent sync ticks (bucket, replyState, preview, and sent message preserved!)
        let sentMsg = MessageItem(id: "sent-local-1", threadId: "outlook-live-reg1", authorName: "You", isFromUser: true, body: "Confirmed!", timestamp: t0.addingTimeInterval(120))
        try await db.appendMessage(sentMsg, clearDraft: true)
        try await db.updateReplyState(threadId: "outlook-live-reg1", replyState: .youReplied, bucket: .inProgress, preview: "You: Confirmed!")
        try await db.upsertThreads([mail], preserveUserBucket: true, pruneSource: nil)
        let afterReplySync = try await db.fetchThreadDetail(id: "outlook-live-reg1")
        #expect(afterReplySync?.summary.bucket == .inProgress)
        #expect(afterReplySync?.summary.replyState == .youReplied)
        #expect(afterReplySync?.summary.preview == "You: Confirmed!")
        #expect(afterReplySync?.messages.contains(where: { $0.id == "sent-local-1" }) == true)

        // 3. Re-linking human thread from Agent A -> Agent B MUST clear Agent A's dangling linked_thread_id
        try await db.linkThreads(humanThreadId: "outlook-live-reg1", agentThreadId: "orca-pane-a")
        #expect(try await db.fetchThreadDetail(id: "orca-pane-a")?.summary.linkedThreadId == "outlook-live-reg1")
        try await db.linkThreads(humanThreadId: "outlook-live-reg1", agentThreadId: "orca-pane-b")
        #expect(try await db.fetchThreadDetail(id: "orca-pane-a")?.summary.linkedThreadId == nil)
        #expect(try await db.fetchThreadDetail(id: "orca-pane-b")?.summary.linkedThreadId == "outlook-live-reg1")
        #expect(try await db.fetchThreadDetail(id: "outlook-live-reg1")?.summary.linkedThreadId == "orca-pane-b")

        // 4. Quoted Unicode / space filenames in git diff MUST parse cleanly
        let unicodeStatus = " M \"Sources/Übersicht File.swift\"\n"
        let unicodeDiff = """
        diff --git "a/Sources/Übersicht File.swift" "b/Sources/Übersicht File.swift"
        --- "a/Sources/Übersicht File.swift"
        +++ "b/Sources/Übersicht File.swift"
        @@ -1,2 +1,2 @@
        -let x = 1
        +let x = 2
        """
        let unicodeSnap = OrcaBridge.parseGitStatusAndDiff(
            statusOutput: unicodeStatus,
            diffOutput: unicodeDiff,
            worktreePath: "/tmp/wt",
            branch: "main"
        )
        #expect(unicodeSnap.files.count == 1)
        #expect(unicodeSnap.files[0].path == "Sources/Übersicht File.swift")
        #expect(unicodeSnap.totalAdditions == 1)
        #expect(unicodeSnap.totalDeletions == 1)
    }

    @Test("Round 2 regressions: Teams channel root reply ID, local reply dedup, woken Orca snooze, clearStatus rollback, Monday Next-Week snooze & channel smart label")
    func roundTwoHardeningSuite() async throws {
        // 1. Teams channel thread MUST target the top-level root post (`replyToId == nil`), NEVER a child reply ID
        let channel = TeamsChannelDescriptor(teamId: "team-1", teamName: "Platform", channelId: "ch-1", displayName: "release-ops", webUrl: nil)
        let rawChannelMessages: [[String: Any]] = [
            [
                "id": "root-100",
                "messageType": "message",
                "createdDateTime": "2026-12-19T10:00:00Z",
                "from": ["user": ["id": "u-priya", "displayName": "Priya Nair"]],
                "body": ["contentType": "text", "content": "Are we green to ship 0.4.0?"]
            ],
            [
                "id": "reply-200",
                "replyToId": "root-100",
                "messageType": "message",
                "createdDateTime": "2026-12-19T10:05:00Z",
                "from": ["user": ["id": "u-sam", "displayName": "Sam Patel"]],
                "body": ["contentType": "text", "content": "@Jordan smoke checks passed?"]
            ]
        ]
        let builtChannel = M365MCPClient.buildTeamsChannelThread(
            channel: channel,
            rawMessages: rawChannelMessages,
            myUserId: "u-jordan",
            myDisplayName: "Jordan Lee"
        )
        #expect(builtChannel != nil)
        #expect(builtChannel?.summary.recipientTarget == "team-1|ch-1|root-100")
        #expect(builtChannel?.summary.preview.contains("Sam Patel") == true)

        // SmartLabelEngine MUST say `channel "#release-ops"` (not `chat "#release-ops"`) for Teams channels
        if let summary = builtChannel?.summary {
            let candidate = SmartLabelEngine.recommendedRule(for: summary)
            #expect(candidate?.displayLabel == "channel \"#release-ops\"")
        }

        // 2. Local sent Teams reply MUST NOT duplicate when Graph returns the server message with a slightly earlier timestamp
        let db = try LocalDatabase(path: ":memory:")
        let t0 = Date(timeIntervalSince1970: 1_760_010_000)
        let serverTime = t0.addingTimeInterval(10)
        let clientPostRTT = t0.addingTimeInterval(11.5)
        let teamsThread = ThreadDetail(
            summary: InboxRowSummary(
                id: "teams-live-dedup",
                source: .teams,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Maya Chen",
                title: "Maya Chen",
                preview: "Ping?",
                updatedAt: t0
            ),
            whereLabel: "Teams",
            messages: [
                MessageItem(id: "teams-msg-1", threadId: "teams-live-dedup", authorName: "Maya Chen", isFromUser: false, body: "Ping?", timestamp: t0)
            ]
        )
        try await db.upsertThread(teamsThread)
        // Optimistic local append with slightly later client post-RTT timestamp (even if serverMessageId were nil)
        try await db.appendMessage(
            MessageItem(id: "sent-local-uuid", threadId: "teams-live-dedup", authorName: "You", isFromUser: true, body: "On it!", timestamp: clientPostRTT),
            clearDraft: true
        )
        // Hydration returns the server echo (`teams-msg-2`, timestamp 1.5s earlier)
        try await db.replaceMessages(threadId: "teams-live-dedup", messages: [
            MessageItem(id: "teams-msg-1", threadId: "teams-live-dedup", authorName: "Maya Chen", isFromUser: false, body: "Ping?", timestamp: t0),
            MessageItem(id: "teams-msg-2", threadId: "teams-live-dedup", authorName: "You", isFromUser: true, body: "On it!", timestamp: serverTime)
        ])
        let hydrated = try await db.fetchThreadDetail(id: "teams-live-dedup")
        #expect(hydrated?.messages.filter(\.isFromUser).count == 1)

        // 3. Woken snoozed Orca session MUST survive subsequent Orca sync ticks + clearStatus rollback MUST clear to NULL
        let orcaTD = ThreadDetail(
            summary: InboxRowSummary(
                id: "orca-pane-snooze1",
                source: .orca,
                scope: .work,
                bucket: .inProgress,
                priority: .medium,
                isUnread: false,
                senderName: "Claude",
                projectName: "api-gateway",
                title: "Snoozed session",
                preview: "Working",
                agentHarness: .claude,
                agentState: .working,
                updatedAt: t0,
                orcaWorkspaceId: "wt-rollback",
                workspaceStatus: nil
            ),
            whereLabel: "api-gateway",
            messages: []
        )
        try await db.upsertThread(orcaTD)
        try await db.snoozeThread(threadId: "orca-pane-snooze1", until: t0.addingTimeInterval(-60))
        _ = try await db.wakeDueSnoozedThreads(now: t0)
        // Re-sync same timestamp -> MUST keep woken Needs reply bucket & Snooze ended badge!
        try await db.upsertThreads([orcaTD], preserveUserBucket: true, pruneSource: nil)
        let wokenOrca = try await db.fetchThreadDetail(id: "orca-pane-snooze1")
        #expect(wokenOrca?.summary.bucket == .needsYou)
        #expect(wokenOrca?.summary.whyBadge == "Snooze ended")

        // Rollback worktree status back to nil via clearStatus: true
        try await db.updateOrcaWorktreeMetadata(worktreeId: "wt-rollback", workspaceStatus: "in-review", comment: nil)
        #expect(try await db.fetchThreadDetail(id: "orca-pane-snooze1")?.summary.workspaceStatus == "in-review")
        try await db.updateOrcaWorktreeMetadata(worktreeId: "wt-rollback", workspaceStatus: nil, comment: nil, clearStatus: true)
        #expect(try await db.fetchThreadDetail(id: "orca-pane-snooze1")?.summary.workspaceStatus == nil)

        // 4. SnoozePreset.nextWeek on Monday 8:00 AM MUST advance to NEXT Monday (7 days later), NOT today at 9:00 AM
        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let monday8am = utcCal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 8, minute: 0))!
        #expect(utcCal.component(.weekday, from: monday8am) == 2)
        let wake = SnoozePreset.nextWeek.wakeDate(from: monday8am, calendar: utcCal)
        #expect(wake.timeIntervalSince(monday8am) > 6 * 86_400)
        #expect(utcCal.component(.weekday, from: wake) == 2)
        #expect(utcCal.component(.hour, from: wake) == 9)
    }

    @Test("Direct Outlook write support: deleteThread cleans threads, FTS & reciprocal agent links, and parseOutlookMailFolders sorts cleanly")
    func directOutlookWriteAndFolderParser() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_020_000)
        let mail = ThreadDetail(
            summary: InboxRowSummary(
                id: "outlook-live-del1",
                source: .outlook,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Alex Rivera",
                title: "Q4 Budget Deletion Check",
                preview: "UniqueKeywordForFTSTest",
                updatedAt: now,
                externalId: "AAMkDel1"
            ),
            whereLabel: "Outlook",
            messages: [
                MessageItem(id: "m-del1", threadId: "outlook-live-del1", authorName: "Alex Rivera", isFromUser: false, body: "UniqueKeywordForFTSTest", timestamp: now)
            ]
        )
        let agent = ThreadDetail(
            summary: InboxRowSummary(id: "orca-pane-del1", source: .orca, scope: .work, bucket: .inProgress, priority: .medium, isUnread: false, senderName: "Claude", projectName: "api", title: "Linked", preview: "Working", agentHarness: .claude, agentState: .working, updatedAt: now),
            whereLabel: "api",
            messages: []
        )
        try await db.upsertThreads([mail, agent], preserveUserBucket: false, pruneSource: nil)
        try await db.linkThreads(humanThreadId: "outlook-live-del1", agentThreadId: "orca-pane-del1")
        #expect(try await db.searchFTS(query: "UniqueKeywordForFTSTest").count == 1)

        try await db.deleteThread(id: "outlook-live-del1")
        #expect(try await db.fetchThreadDetail(id: "outlook-live-del1") == nil)
        #expect(try await db.searchFTS(query: "UniqueKeywordForFTSTest").isEmpty)
        #expect(try await db.fetchThreadDetail(id: "orca-pane-del1")?.summary.linkedThreadId == nil)

        let folders = M365MCPClient.parseOutlookMailFolders([
            ["id": "f-2", "displayName": "Receipts", "unreadItemCount": 1, "totalItemCount": 12],
            ["id": "f-1", "displayName": "Archive", "unreadItemCount": 0, "totalItemCount": 420],
            ["id": "", "displayName": "Invalid"]
        ])
        #expect(folders.count == 2)
        #expect(folders.map(\.displayName) == ["Archive", "Receipts"])
        #expect(folders[0].totalItemCount == 420)
    }

    @Test("SafeURL strictly rejects file/smb/ssh/javascript schemes while allowing http(s) and mailto prose links")
    func safeURLValidation() {
        #expect(SafeURL.httpURL(from: "https://teams.microsoft.com/l/meetup-join/abc") != nil)
        #expect(SafeURL.httpURL(from: "http://localhost:8080/health") != nil)
        #expect(SafeURL.httpURL(from: "file:///etc/passwd") == nil)
        #expect(SafeURL.httpURL(from: "smb://attacker.example/share") == nil)
        #expect(SafeURL.httpURL(from: "ssh://host.example") == nil)
        #expect(SafeURL.httpURL(from: "javascript:alert(1)") == nil)
        #expect(SafeURL.httpURL(from: "mailto:alex@example.com") == nil)

        #expect(SafeURL.isAllowedProseLink(URL(string: "https://github.com/Virtualriotc/copycat")!))
        #expect(SafeURL.isAllowedProseLink(URL(string: "mailto:alex@example.com")!))
        #expect(!SafeURL.isAllowedProseLink(URL(string: "file:///System/Applications/Calculator.app")!))
        #expect(!SafeURL.isAllowedProseLink(URL(string: "smb://10.0.0.1/leak")!))
    }

    @Test("FTS5 quotes Boolean keywords (OR/AND/NOT) and re-indexes hydrated bodies & appended replies")
    func ftsBooleanSafetyAndHydratedIndexing() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let now = Date(timeIntervalSince1970: 1_760_050_000)
        let mail = ThreadDetail(
            summary: InboxRowSummary(
                id: "outlook-live-fts1",
                source: .outlook,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .medium,
                isUnread: true,
                senderName: "Alex Rivera",
                title: "Release checklist",
                preview: "Short preview only",
                updatedAt: now,
                externalId: "AAMkFTS1"
            ),
            whereLabel: "Outlook",
            messages: [
                MessageItem(id: "m-fts1", threadId: "outlook-live-fts1", authorName: "Alex Rivera", isFromUser: false, body: "Short preview only", timestamp: now)
            ]
        )
        try await db.upsertThreads([mail], preserveUserBucket: false, pruneSource: nil)

        // Hydrate full body -> MUST immediately become searchable in FTS5, including uppercase Boolean operators
        try await db.updateMessageBody(messageId: "m-fts1", body: "DO NOT MERGE until canary OR rollback checks pass")
        let notHits = try await db.searchFTS(query: "DO NOT MERGE")
        #expect(notHits.map(\.id) == ["outlook-live-fts1"])
        let orHits = try await db.searchFTS(query: "canary OR rollback")
        #expect(orHits.map(\.id) == ["outlook-live-fts1"])

        // Append reply -> MUST immediately become searchable in FTS5
        try await db.appendMessage(
            MessageItem(id: "m-fts2", threadId: "outlook-live-fts1", authorName: "You", isFromUser: true, body: "Confirmed ZanzibarToken42 ready", timestamp: now.addingTimeInterval(60))
        )
        let replyHits = try await db.searchFTS(query: "ZanzibarToken42")
        #expect(replyHits.map(\.id) == ["outlook-live-fts1"])
    }

    @Test("M365 parser fixes: entity order, Windows TZs, guest 1:1 chats, AD/structured mentions & OSC terminal stripping")
    func m365AndOrcaHardening() {
        // 1. `&amp;` decoded LAST so escaped HTML never double-decodes; uppercase `&#X...;` supported
        let stripped = M365MCPClient.stripHTML("<p>Code: &amp;lt;div&amp;gt; &amp;#39; and quote &#X2019;ok&#x2019;</p>")
        #expect(stripped.contains("&lt;div&gt;"))
        #expect(!stripped.contains("<div>"))
        #expect(stripped.contains("&#39;"))
        #expect(stripped.contains("’ok’"))

        // 2. Windows timezone mapping in Graph calendar dates
        let berlin = M365MCPClient.parseGraphEventDate("2026-12-18T14:00:00.0000000", timeZone: "W. Europe Standard Time")
        let nyc = M365MCPClient.parseGraphEventDate("2026-12-18T14:00:00.0000000", timeZone: "Eastern Standard Time")
        #expect(berlin != nil && nyc != nil)
        if let berlin, let nyc {
            // 14:00 Berlin (UTC+1) vs 14:00 New York (UTC-5) differ by 6 hours (21600s)
            #expect(Int(nyc.timeIntervalSince(berlin)) == 21_600)
        }

        // 3. External/guest 1:1 chat with nil email MUST NOT be misclassified as recipientType == "self"
        let guestMeta = M365MCPClient.extractChatMeta(
            chat: [
                "id": "19:guest-1on1",
                "chatType": "oneOnOne",
                "members": [
                    ["userId": "me-1", "displayName": "Jordan Lee", "email": "jordan@example.com"],
                    ["userId": "ext-9", "displayName": "External Partner"]
                ]
            ],
            myUserId: "me-1",
            myEmail: "jordan@example.com"
        )
        #expect(guestMeta.hasOtherMembers == true)
        let guestThread = M365MCPClient.buildTeamsThread(
            meta: guestMeta,
            rawMessages: [[
                "id": "msg-1",
                "createdDateTime": "2026-12-18T12:00:00Z",
                "from": ["user": ["id": "ext-9", "displayName": "External Partner"]],
                "readableText": "Can we sync tomorrow?"
            ]],
            myUserId: "me-1",
            myDisplayName: "Jordan Lee"
        )
        #expect(guestThread?.summary.recipientType != "self")

        // 4. AD "Last, First" & 2-char @mention + Graph structured mentions + skip deleted/system messages
        #expect(M365MCPClient.textMentionsUser("Hey @Maya can you review?", displayName: "Chen, Maya"))
        #expect(M365MCPClient.textMentionsUser("Ping @Li on this", displayName: "Li Wei"))
        #expect(!M365MCPClient.textMentionsUser("We should list items", displayName: "Li Wei"))

        let largeMeta = M365MCPClient.extractChatMeta(
            chat: [
                "id": "19:large-chat",
                "chatType": "group",
                "topic": "Engineering",
                "members": (0..<8).map { ["userId": "u-\($0)", "displayName": "Member \($0)", "email": "m\($0)@example.com"] }
            ],
            myUserId: "me-99",
            myEmail: "me@example.com"
        )
        let mentionedThread = M365MCPClient.buildTeamsThread(
            meta: largeMeta,
            rawMessages: [
                [
                    "id": "sys-1",
                    "messageType": "systemEventMessage",
                    "createdDateTime": "2026-12-18T11:59:00Z",
                    "readableText": "Someone joined"
                ],
                [
                    "id": "del-1",
                    "deletedDateTime": "2026-12-18T12:05:00Z",
                    "createdDateTime": "2026-12-18T12:00:00Z",
                    "readableText": "Deleted text"
                ],
                [
                    "id": "m-structured",
                    "createdDateTime": "2026-12-18T12:01:00Z",
                    "from": ["user": ["id": "u-1", "displayName": "Member 1"]],
                    "readableText": "Tagging you here",
                    "mentions": [["mentioned": ["user": ["id": "me-99", "displayName": "Jordan"]]]]
                ]
            ],
            myUserId: "me-99",
            myDisplayName: "Unrelated Alias"
        )
        #expect(mentionedThread?.messages.count == 1)
        #expect(mentionedThread?.summary.bucket == .needsYou)
        #expect(mentionedThread?.summary.whyBadge == "Mentioned")

        // 5. OrcaBridge.cleanTerminalTail strips OSC 8 hyperlinks and OSC 133 shell prompts
        let cleanedTail = OrcaBridge.cleanTerminalTail([
            "\u{001B}]133;A\u{0007}\u{001B}[32mPASS\u{001B}[0m \u{001B}]8;;https://example.com\u{0007}report.html\u{001B}]8;;\u{0007}   "
        ])
        #expect(cleanedTail == "PASS report.html")
    }

    @Test("AppUpdater semver compare, trusted GitHub URL pinning, SHA-256 parsing, release & compare JSON parsing")
    func appUpdaterParsersAndSecurity() {
        #expect(AppUpdater.isNewerSemVer("v0.4.1", than: "0.4.0"))
        #expect(AppUpdater.isNewerSemVer("1.0.0", than: "0.9.9"))
        #expect(!AppUpdater.isNewerSemVer("0.4.0", than: "0.4.0"))
        #expect(!AppUpdater.isNewerSemVer("0.3.9", than: "0.4.0"))
        #expect(!AppUpdater.isNewerSemVer("v0.4.0-rc1", than: "0.4.0"))

        #expect(AppUpdater.isTrustedGitHubDownloadURL(URL(string: "https://github.com/Virtualriotc/copycat/releases/download/v0.4.1/Copycat-0.4.1-macos-arm64.zip")!))
        #expect(AppUpdater.isTrustedGitHubDownloadURL(URL(string: "https://objects.githubusercontent.com/github-production-release-asset/123")!))
        #expect(!AppUpdater.isTrustedGitHubDownloadURL(URL(string: "http://github.com/Virtualriotc/copycat")!))
        #expect(!AppUpdater.isTrustedGitHubDownloadURL(URL(string: "https://evil-github.com.attacker.example/payload.zip")!))
        #expect(!AppUpdater.isTrustedGitHubDownloadURL(URL(string: "file:///tmp/evil.zip")!))

        let hashA = String(repeating: "a", count: 64)
        let hashB = String(repeating: "b", count: 64)
        let sums = """
        \(hashA)  Copycat-0.4.1-macos-arm64.dmg
        \(hashB)  Copycat-0.4.1-macos-arm64.zip
        """
        #expect(AppUpdater.parseSHA256Sums(sums, forAsset: "Copycat-0.4.1-macos-arm64.zip") == hashB)
        #expect(AppUpdater.parseSHA256Sums(sums, forAsset: "missing.zip") == nil)

        let releaseJSON = Data("""
        {
          "tag_name": "v0.4.1",
          "draft": false,
          "prerelease": false,
          "html_url": "https://github.com/Virtualriotc/copycat/releases/tag/v0.4.1",
          "body": "## Highlights\\n- One-click in-app updates\\n- Subtle Teams speaker grouping\\n",
          "assets": [
            {"name": "Copycat-0.4.1-macos-x86_64.zip", "browser_download_url": "https://github.com/Virtualriotc/copycat/releases/download/v0.4.1/Copycat-0.4.1-macos-x86_64.zip"},
            {"name": "Copycat-0.4.1-macos-arm64.zip", "browser_download_url": "https://github.com/Virtualriotc/copycat/releases/download/v0.4.1/Copycat-0.4.1-macos-arm64.zip"},
            {"name": "SHA256SUMS.txt", "browser_download_url": "https://github.com/Virtualriotc/copycat/releases/download/v0.4.1/SHA256SUMS.txt"}
          ]
        }
        """.utf8)
        let parsedRel = AppUpdater.parseLatestReleaseResponse(data: releaseJSON, arch: "arm64")
        #expect(parsedRel?.tag == "v0.4.1")
        #expect(parsedRel?.zipName == "Copycat-0.4.1-macos-arm64.zip")
        #expect(parsedRel?.checksumURL != nil)
        #expect(parsedRel?.notes == ["One-click in-app updates", "Subtle Teams speaker grouping"])

        let compareJSON = Data("""
        {
          "status": "ahead",
          "ahead_by": 2,
          "html_url": "https://github.com/Virtualriotc/copycat/compare/abc...main",
          "commits": [
            {"sha": "1111111", "commit": {"message": "First fix\\n\\nBody details"}},
            {"sha": "2222222", "commit": {"message": "Second fix"}}
          ]
        }
        """.utf8)
        let parsedCmp = AppUpdater.parseCompareResponse(data: compareJSON)
        #expect(parsedCmp?.aheadBy == 2)
        #expect(parsedCmp?.latestSHA == "2222222")
        #expect(parsedCmp?.headlines == ["Second fix", "First fix"])
    }

    @Test("FeedbackClient auto-titles, builds privacy-safe issue payloads, parses gh output & pins relay URLs")
    func feedbackClientHelpers() {
        #expect(FeedbackClient.resolvedTitle(explicitTitle: "", body: "Teams scroll jumps on tab switch\nMore details", category: .bug) == "[Bug] Teams scroll jumps on tab switch")
        #expect(FeedbackClient.resolvedTitle(explicitTitle: "Custom title", body: "Details", category: .idea) == "[Idea] Custom title")
        #expect(FeedbackClient.resolvedTitle(explicitTitle: "[UX] Keep prefix", body: "Details", category: .uxPolish) == "[UX] Keep prefix")

        let diag = FeedbackDiagnostics(macOSVersion: "26.1.0", appVersion: "0.4.1", arch: "arm64", memoryMB: 48, activeScreen: "Teams")
        let sub = FeedbackSubmission(category: .uxPolish, title: "", body: "Love the mineral speaker stripes", includeDiagnostics: true, diagnostics: diag)
        let body = FeedbackClient.buildIssueBody(sub)
        #expect(body.contains("**Category:** UX Polish"))
        #expect(body.contains("Copycat 0.4.1 (arm64)"))

        let url = FeedbackClient.buildPreFilledGitHubIssueURL(sub)
        #expect(url?.host == "github.com")
        #expect(url?.path == "/Virtualriotc/copycat/issues/new")

        let parsed = FeedbackClient.parseIssueURLAndNumber(from: "https://github.com/Virtualriotc/copycat/issues/42\n")
        #expect(parsed?.number == 42)
        #expect(parsed?.url.absoluteString == "https://github.com/Virtualriotc/copycat/issues/42")

        #expect(FeedbackClient.isTrustedRelayURL(URL(string: "https://copycat-feedback.example.workers.dev")!))
        #expect(FeedbackClient.isTrustedRelayURL(URL(string: "http://127.0.0.1:8787/feedback")!))
        #expect(!FeedbackClient.isTrustedRelayURL(URL(string: "http://insecure.example.com/feedback")!))
        #expect(!FeedbackClient.isTrustedRelayURL(URL(string: "file:///etc/passwd")!))

        let relayURL = URL(string: "https://copycat-feedback-relay.example.workers.dev")!
        let req = FeedbackClient.buildRelayRequest(
            url: relayURL,
            category: .idea,
            title: "[Idea] Keyboard triage",
            body: "Add custom shortcuts"
        )
        #expect(req?.httpMethod == "POST")
        #expect(req?.value(forHTTPHeaderField: FeedbackClient.clientHeaderName) == FeedbackClient.clientHeaderValue)
        #expect(req?.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(FeedbackClient.buildRelayRequest(
            url: URL(string: "http://insecure.example.com")!,
            category: .bug,
            title: "t",
            body: "b"
        ) == nil)

        let privateRoute = FeedbackDeliveryRoute.relay(relayURL)
        #expect(privateRoute.isPrivate)
        #expect(privateRoute.submitButtonLabel == "Send Privately")
        #expect(!FeedbackDeliveryRoute.githubWebFallback.isPrivate)
    }

    @Test("Compact MCP Outlook payloads populate preview and quote-aware flat To/CC recipients without extra get_mail RPCs")
    func compactMCPOutlookPayloadParsing() {
        let compactMail: [String: Any] = [
            "id": "m365-id:compact-1",
            "subject": "Q1 Architecture Review",
            "from": "Elena Vance <elena@acme.example.com>",
            "to": "\"Rivera, Alex\" <alex@acme.example.com>, \"Patel, Sam\" <sam@acme.example.com>",
            "cc": "\"Lee, Jordan\" <jordan@acme.example.com>",
            "receivedDateTime": "2026-12-20T05:25:54Z",
            "isRead": false,
            "hasAttachments": true,
            "preview": "Can we align on the rollout milestones before Thursday?"
        ]
        let detail = M365MCPClient.buildOutlookThread(rawMail: compactMail, myEmail: "alex@acme.example.com")
        #expect(detail != nil)
        #expect(detail?.summary.preview == "Can we align on the rollout milestones before Thursday?")
        #expect(detail?.summary.toRecipientsSummary == "Rivera, Alex, Patel, Sam")
        #expect(detail?.summary.ccRecipientsSummary == "Lee, Jordan")
        #expect(detail?.summary.hasAttachments == true)
        #expect(detail?.summary.bucket == .needsYou)
    }

    @Test("Incremental Teams chat sync planner skips unchanged cold chats while catching jumps, reads, renames, previews, active, dirty, and rolling staleness")
    func incrementalTeamsChatSyncPlanner() async throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let lastSync = now.addingTimeInterval(-60)

        func makeMeta(
            id: String,
            title: String? = nil,
            memberCount: Int = 2,
            updated: Date? = now.addingTimeInterval(-86_400),
            read: Date? = now.addingTimeInterval(-3600),
            previewId: String? = nil,
            previewDate: Date? = nil
        ) -> M365MCPClient.TeamsChatMeta {
            M365MCPClient.TeamsChatMeta(
                chatId: id,
                chatType: "oneOnOne",
                topic: nil,
                displayTitle: title ?? id,
                memberCount: memberCount,
                hasOtherMembers: true,
                otherMemberEmails: ["\(id)@acme.example.com"],
                lastReadDate: read,
                lastUpdatedDate: updated,
                lastMessagePreviewId: previewId,
                lastMessagePreviewDate: previewDate
            )
        }

        func makeEntry(
            meta: M365MCPClient.TeamsChatMeta,
            rank: Int,
            msgAt: Date,
            fetchedAt: Date
        ) -> M365MCPClient.CachedTeamsChatEntry {
            M365MCPClient.CachedTeamsChatEntry(
                chatId: meta.chatId,
                threadId: "teams-live-\(meta.chatId)",
                lastMessageAt: msgAt,
                displayTitle: meta.displayTitle,
                memberCount: meta.memberCount,
                lastRank: rank,
                lastUpdatedDate: meta.lastUpdatedDate,
                lastReadDate: meta.lastReadDate,
                lastPreviewId: meta.lastMessagePreviewId,
                lastPreviewDate: meta.lastMessagePreviewDate,
                fetchedAt: fetchedAt
            )
        }

        let metas = (0..<6).map { idx in makeMeta(id: "c\(idx)") }
        var cache: [String: M365MCPClient.CachedTeamsChatEntry] = [:]
        for (idx, m) in metas.enumerated() {
            let msgAt = now.addingTimeInterval(Double(-300 - idx * 3600))
            cache[m.chatId] = makeEntry(meta: m, rank: idx, msgAt: msgAt, fetchedAt: lastSync)
        }

        // 1. Cold start -> refreshes all
        let cold = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: metas, cache: [:], lastSyncAt: nil, now: now)
        #expect(cold == Set(metas.map(\.chatId)))

        // 2. Quiet 60s poll -> refreshes ONLY index 0 (c1..c5 skipped!)
        let quiet = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: metas, cache: cache, lastSyncAt: lastSync, now: now)
        #expect(quiet == ["c0"])

        // 3. Rank jump: c4 gets a new message and Graph moves it from index 4 -> index 0.
        let jumpedMetas = [metas[4], metas[0], metas[1], metas[2], metas[3], metas[5]]
        let jumped = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: jumpedMetas, cache: cache, lastSyncAt: lastSync, now: now)
        #expect(jumped == ["c4", "c0"])

        // 4. Read in Teams desktop/phone: c3's viewpoint lastReadDate advances -> c3 refreshed immediately
        var readMetas = metas
        readMetas[3] = makeMeta(id: "c3", read: now.addingTimeInterval(-10))
        let readChanged = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: readMetas, cache: cache, lastSyncAt: lastSync, now: now)
        #expect(readChanged == ["c0", "c3"])

        // 5. Topic rename or member count change on c2 -> immediately refreshed
        var renamedMetas = metas
        renamedMetas[2] = makeMeta(id: "c2", title: "Renamed Squad", memberCount: 4)
        let renamed = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: renamedMetas, cache: cache, lastSyncAt: lastSync, now: now)
        #expect(renamed == ["c0", "c2"])

        // 6. Missing lastUpdatedDateTime (nil on both sides) must NOT defeat caching!
        let nilDateMetas = (0..<4).map { idx in makeMeta(id: "n\(idx)", updated: nil) }
        var nilDateCache: [String: M365MCPClient.CachedTeamsChatEntry] = [:]
        for (idx, m) in nilDateMetas.enumerated() {
            nilDateCache[m.chatId] = makeEntry(meta: m, rank: idx, msgAt: now.addingTimeInterval(Double(-300 - idx * 3600)), fetchedAt: lastSync)
        }
        let nilDateQuiet = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: nilDateMetas, cache: nilDateCache, lastSyncAt: lastSync, now: now)
        #expect(nilDateQuiet == ["n0"])

        // 7. Dirty after sending + active open chat -> both refreshed immediately
        let activeDirty = M365MCPClient.selectTeamsChatsToRefresh(
            orderedMetas: metas,
            cache: cache,
            lastSyncAt: lastSync,
            now: now,
            dirtyChatIds: ["c5"],
            activeChatId: "c2"
        )
        #expect(activeDirty == ["c0", "c2", "c5"])

        // 8. Rolling staleness cap: all chats fetched >180s ago -> picks at most 2 oldest stale chats (plus c0)
        var staleCache: [String: M365MCPClient.CachedTeamsChatEntry] = [:]
        for (idx, m) in metas.enumerated() {
            staleCache[m.chatId] = makeEntry(
                meta: m,
                rank: idx,
                msgAt: now.addingTimeInterval(Double(-7200 - idx * 3600)),
                fetchedAt: now.addingTimeInterval(Double(-200 - idx * 30))
            )
        }
        let rolled = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: metas, cache: staleCache, lastSyncAt: lastSync, now: now)
        #expect(rolled == ["c0", "c5", "c4"])

        // 9. Exact lastMessagePreview support (including sub-second changes!)
        let previewMetas = (0..<3).map { idx in
            makeMeta(id: "p\(idx)", previewId: "msg-\(idx)", previewDate: now.addingTimeInterval(-600))
        }
        var previewCache: [String: M365MCPClient.CachedTeamsChatEntry] = [:]
        for (idx, m) in previewMetas.enumerated() {
            previewCache[m.chatId] = makeEntry(meta: m, rank: idx, msgAt: now.addingTimeInterval(-600), fetchedAt: lastSync)
        }
        let previewQuiet = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: previewMetas, cache: previewCache, lastSyncAt: lastSync, now: now)
        #expect(previewQuiet.isEmpty)
        var previewSubSec = previewMetas
        previewSubSec[1] = makeMeta(id: "p1", previewId: "msg-1", previewDate: now.addingTimeInterval(-599.7))
        let previewHit = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: previewSubSec, cache: previewCache, lastSyncAt: lastSync, now: now)
        #expect(previewHit == ["p1"])

        // 10. Manual Cmd+Shift+R forceFull -> refreshes everything
        let forced = M365MCPClient.selectTeamsChatsToRefresh(orderedMetas: metas, cache: cache, lastSyncAt: lastSync, now: now, forceFull: true)
        #expect(forced == Set(metas.map(\.chatId)))

        // 11. SQLite preservedIds + richer Teams history protection never erases hydrated colleague messages
        let db = try LocalDatabase(path: ":memory:")
        let richMsgs = (0..<15).map { i in
            MessageItem(
                id: "teams-msg-\(i)",
                threadId: "teams-live-c1",
                authorName: "Colleague",
                isFromUser: false,
                body: "Message #\(i)",
                timestamp: now.addingTimeInterval(Double(-1000 + i * 10))
            )
        }
        let richDetail = ThreadDetail(
            summary: InboxRowSummary(
                id: "teams-live-c1",
                source: .teams,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Colleague",
                title: "Message #14",
                preview: "Message #14",
                updatedAt: richMsgs.last!.timestamp,
                externalId: "c1"
            ),
            whereLabel: "Direct chat on Microsoft Teams",
            messages: richMsgs
        )
        try await db.upsertThreads([richDetail], preserveUserBucket: false, pruneSource: nil)
        // Incremental sync skips c1 (puts it in preservedIds) -> c1 is NOT pruned AND keeps all 15 hydrated messages!
        try await db.upsertThreads([], preserveUserBucket: true, pruneSource: .teams, preservedIds: ["teams-live-c1"])
        let afterPreserved = try await db.fetchThreadDetail(id: "teams-live-c1")
        #expect(afterPreserved?.messages.count == 15)
        // Even if a smaller 10-message full sync arrives for the same timestamp with an edit,
        // SQLite preserves the 5 older scrollback messages AND applies the edit to #14!
        var editedWindow = Array(richMsgs.suffix(10))
        let lastOrig = editedWindow.removeLast()
        editedWindow.append(MessageItem(
            id: lastOrig.id,
            threadId: lastOrig.threadId,
            authorName: lastOrig.authorName,
            isFromUser: lastOrig.isFromUser,
            body: "Message #14 (edited)",
            timestamp: lastOrig.timestamp
        ))
        let smallerDetail = ThreadDetail(
            summary: richDetail.summary,
            whereLabel: richDetail.whereLabel,
            messages: editedWindow
        )
        try await db.upsertThreads([smallerDetail], preserveUserBucket: true, pruneSource: .teams)
        let afterSmaller = try await db.fetchThreadDetail(id: "teams-live-c1")
        #expect(afterSmaller?.messages.count == 15)
        #expect(afterSmaller?.messages.last?.body == "Message #14 (edited)")

        // 12. extractChatMeta parses optional lastMessagePreview & nil lastUpdatedDateTime cleanly
        let rawChat: [String: Any] = [
            "id": "19:abc@thread.v2",
            "chatType": "group",
            "topic": "Sync Test",
            "lastMessagePreview": [
                "id": "1797745859768",
                "createdDateTime": "2026-12-20T05:50:59.768Z",
                "from": ["user": ["id": "u2", "displayName": "Maya Lin"]],
                "readableText": "Hey Alex, ready to ship?",
                "readableTextTruncated": false
            ]
        ]
        let extracted = M365MCPClient.extractChatMeta(chat: rawChat, myUserId: "u1", myEmail: "me@acme.example.com")
        #expect(extracted.lastUpdatedDate == nil)
        #expect(extracted.lastMessagePreviewId == "1797745859768")
        #expect(extracted.lastMessagePreviewDate != nil)
        #expect(extracted.lastMessagePreviewText == "Hey Alex, ready to ship?")
        #expect(extracted.lastMessagePreviewAuthorId == "u2")
        #expect(extracted.lastMessagePreviewAuthorName == "Maya Lin")
        #expect(extracted.lastMessagePreviewIsDeleted == false)
        #expect(extracted.lastMessagePreviewTruncated == false)
    }

    @Test func teamsChatListPreviewBuilderAndFallbackGuards() async throws {
        let now = Date()

        // 1. Direct chat preview builds a complete Needs-reply thread in 0 extra RPCs
        let dmRaw: [String: Any] = [
            "id": "19:dm-preview@thread.v2",
            "chatType": "oneOnOne",
            "members": [
                ["userId": "me-1", "displayName": "Alex Chen", "email": "alex@acme.example.com"],
                ["userId": "u2", "displayName": "Priya Patel", "email": "priya@acme.example.com"]
            ],
            "lastMessagePreview": [
                "id": "m-100",
                "createdDateTime": "2026-12-20T10:00:00Z",
                "from": ["user": ["id": "u2", "displayName": "Priya Patel"]],
                "readableText": "Can we review the API diff?"
            ]
        ]
        let dmMeta = M365MCPClient.extractChatMeta(chat: dmRaw, myUserId: "me-1", myEmail: "alex@acme.example.com")
        let dmThread = M365MCPClient.buildTeamsThreadFromPreview(meta: dmMeta, myUserId: "me-1", myDisplayName: "Alex Chen")
        #expect(dmThread != nil)
        #expect(dmThread?.summary.bucket == .needsYou)
        #expect(dmThread?.summary.replyState == .needsYourReply)
        #expect(dmThread?.summary.senderName == "Priya Patel")
        #expect(dmThread?.messages.count == 1)
        #expect(dmThread?.messages.first?.id == "teams-msg-m-100")

        // 2. Self-replied preview with raw HTML body fallback routes to In progress (You replied)
        let selfRaw: [String: Any] = [
            "id": "19:self-reply@thread.v2",
            "chatType": "oneOnOne",
            "members": [
                ["userId": "me-1", "displayName": "Alex Chen", "email": "alex@acme.example.com"],
                ["userId": "u2", "displayName": "Priya Patel", "email": "priya@acme.example.com"]
            ],
            "lastMessagePreview": [
                "id": "m-101",
                "createdDateTime": "2026-12-20T10:05:00Z",
                "from": ["user": ["id": "me-1", "displayName": "Alex Chen"]],
                "body": ["contentType": "html", "content": "<p>On it <b>now</b>!</p>"]
            ]
        ]
        let selfMeta = M365MCPClient.extractChatMeta(chat: selfRaw, myUserId: "me-1", myEmail: "alex@acme.example.com")
        #expect(selfMeta.lastMessagePreviewText == "On it now!")
        let selfThread = M365MCPClient.buildTeamsThreadFromPreview(meta: selfMeta, myUserId: "me-1", myDisplayName: "Alex Chen")
        #expect(selfThread?.summary.bucket == .inProgress)
        #expect(selfThread?.summary.replyState == .youReplied)
        #expect(selfThread?.summary.isUnread == false)

        // 3. Large group chat mentioning user surfaces to Needs reply with Mentioned badge
        let mentionRaw: [String: Any] = [
            "id": "19:big-group@thread.v2",
            "chatType": "group",
            "topic": "Platform Engineering",
            "members": (0..<8).map { i in ["userId": "u\(i)", "displayName": "Member \(i)"] },
            "lastMessagePreview": [
                "id": "m-102",
                "createdDateTime": "2026-12-20T10:10:00Z",
                "from": ["user": ["id": "u3", "displayName": "Sam"]],
                "readableText": "Alex can you double-check the release tag?"
            ]
        ]
        let mentionMeta = M365MCPClient.extractChatMeta(chat: mentionRaw, myUserId: "me-1", myEmail: "alex@acme.example.com")
        let mentionThread = M365MCPClient.buildTeamsThreadFromPreview(meta: mentionMeta, myUserId: "me-1", myDisplayName: "Alex Chen")
        #expect(mentionThread?.summary.bucket == .needsYou)
        #expect(mentionThread?.summary.priority == .high)
        #expect(mentionThread?.summary.whyBadge == "Mentioned")

        // 3b. Unread multi-person group chat whose latest message does NOT mention you must return nil
        //     so full chat fetch checks earlier unread messages for @mentions/questions!
        //     An already-read quiet group chat still succeeds directly from preview.
        let unreadQuietGroupRaw: [String: Any] = [
            "id": "19:unread-group@thread.v2",
            "chatType": "group",
            "topic": "Release Squad",
            "members": (0..<8).map { i in ["userId": "u\(i)", "displayName": "Member \(i)"] },
            "viewpoint": ["lastMessageReadDateTime": "2026-12-20T09:00:00Z"],
            "lastMessagePreview": [
                "id": "m-103",
                "createdDateTime": "2026-12-20T10:15:00Z",
                "from": ["user": ["id": "u3", "displayName": "Sam"]],
                "readableText": "Thanks everyone!"
            ]
        ]
        let unreadQuietGroupMeta = M365MCPClient.extractChatMeta(chat: unreadQuietGroupRaw, myUserId: "me-1", myEmail: "alex@acme.example.com")
        #expect(M365MCPClient.buildTeamsThreadFromPreview(meta: unreadQuietGroupMeta, myUserId: "me-1", myDisplayName: "Alex Chen") == nil)

        var readQuietGroupRaw = unreadQuietGroupRaw
        readQuietGroupRaw["viewpoint"] = ["lastMessageReadDateTime": "2026-12-20T10:20:00Z"]
        let readQuietGroupMeta = M365MCPClient.extractChatMeta(chat: readQuietGroupRaw, myUserId: "me-1", myEmail: "alex@acme.example.com")
        #expect(M365MCPClient.buildTeamsThreadFromPreview(meta: readQuietGroupMeta, myUserId: "me-1", myDisplayName: "Alex Chen")?.summary.bucket == .hidden)

        // 4. Deleted, omitted, system, and unattributed previews safely return nil (forcing full chat fetch)
        let deletedMeta = M365MCPClient.extractChatMeta(chat: [
            "id": "19:del@thread.v2",
            "lastMessagePreview": [
                "id": "m-del",
                "createdDateTime": "2026-12-20T10:11:00Z",
                "isDeleted": true,
                "from": ["user": ["id": "u2", "displayName": "Priya"]],
                "readableText": "Should be ignored"
            ]
        ], myUserId: "me-1", myEmail: "")
        #expect(deletedMeta.lastMessagePreviewIsDeleted == true)
        #expect(deletedMeta.lastMessagePreviewText == nil)
        #expect(M365MCPClient.buildTeamsThreadFromPreview(meta: deletedMeta, myUserId: "me-1") == nil)

        let omittedMeta = M365MCPClient.extractChatMeta(chat: [
            "id": "19:omit@thread.v2",
            "lastMessagePreview": [
                "id": "m-omit",
                "createdDateTime": "2026-12-20T10:12:00Z",
                "from": ["user": ["id": "u2", "displayName": "Priya"]],
                "previewTextOmitted": true
            ]
        ], myUserId: "me-1", myEmail: "")
        #expect(omittedMeta.lastMessagePreviewTruncated == true)
        #expect(M365MCPClient.buildTeamsThreadFromPreview(meta: omittedMeta, myUserId: "me-1") == nil)

        let systemMeta = M365MCPClient.extractChatMeta(chat: [
            "id": "19:sys@thread.v2",
            "lastMessagePreview": [
                "id": "m-sys",
                "createdDateTime": "2026-12-20T10:13:00Z",
                "messageType": "systemEventMessage",
                "from": ["user": ["id": "u2", "displayName": "Priya"]],
                "readableText": "Joined"
            ]
        ], myUserId: "me-1", myEmail: "")
        #expect(M365MCPClient.buildTeamsThreadFromPreview(meta: systemMeta, myUserId: "me-1") == nil)

        // 5. Argument-rejection detector matches schema errors ONLY — never auth, rate-limit, unknown-tool, or network errors
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.serverToolError("Unrecognized key(s) in object: 'includeLastMessagePreview'")) == true)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.rpcFailed("HTTP 400: must NOT have additionalProperties")) == true)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.rpcFailed("-32602 Invalid params")) == true)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.rpcFailed("HTTP 401 Unauthorized")) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.rpcFailed("HTTP 429 Too Many Requests")) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.rpcFailed("HTTP 503: failed loading lastMessagePreview")) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.serverToolError("includeLastMessagePreview: upstream returned status 500")) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.serverToolError("Unknown tool: graphs__list_chats")) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(M365MCPError.notSignedIn) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(CancellationError()) == false)
        #expect(M365MCPClient.isUnsupportedPreviewArgumentError(URLError(.timedOut)) == false)

        // 6. Preview-backed cache skips 3-min rolling staleness sweeps when preview ID & text match,
        //    but immediately refreshes on in-place edit or deletion of the latest message!
        let pMeta = M365MCPClient.TeamsChatMeta(
            chatId: "cp1",
            chatType: "oneOnOne",
            topic: nil,
            displayTitle: "Priya",
            memberCount: 2,
            hasOtherMembers: true,
            otherMemberEmails: ["priya@acme.example.com"],
            lastReadDate: nil,
            lastUpdatedDate: nil,
            lastMessagePreviewId: "m-50",
            lastMessagePreviewDate: now.addingTimeInterval(-600),
            lastMessagePreviewText: "Original text"
        )
        let oldEntry = M365MCPClient.CachedTeamsChatEntry(
            chatId: "cp1",
            threadId: "teams-live-cp1",
            lastMessageAt: now.addingTimeInterval(-600),
            displayTitle: "Priya",
            memberCount: 2,
            lastRank: 0,
            lastUpdatedDate: nil,
            lastReadDate: nil,
            lastPreviewId: "m-50",
            lastPreviewDate: now.addingTimeInterval(-600),
            lastPreviewText: "Original text",
            isPreviewOnly: true,
            fetchedAt: now.addingTimeInterval(-900)
        )
        let quietWithPreview = M365MCPClient.selectTeamsChatsToRefresh(
            orderedMetas: [pMeta],
            cache: ["cp1": oldEntry],
            lastSyncAt: now.addingTimeInterval(-60),
            now: now
        )
        #expect(quietWithPreview.isEmpty)

        let editedMeta = M365MCPClient.TeamsChatMeta(
            chatId: "cp1",
            chatType: "oneOnOne",
            topic: nil,
            displayTitle: "Priya",
            memberCount: 2,
            hasOtherMembers: true,
            otherMemberEmails: ["priya@acme.example.com"],
            lastReadDate: nil,
            lastUpdatedDate: nil,
            lastMessagePreviewId: "m-50",
            lastMessagePreviewDate: now.addingTimeInterval(-600),
            lastMessagePreviewText: "Edited text!"
        )
        let editedHit = M365MCPClient.selectTeamsChatsToRefresh(
            orderedMetas: [editedMeta],
            cache: ["cp1": oldEntry],
            lastSyncAt: now.addingTimeInterval(-60),
            now: now
        )
        #expect(editedHit == ["cp1"])

        // 7. SQLite preserves hydrated scrollback AND full message body when a truncated 1-message preview arrives,
        //    and also preserves older history when a newer 1-message preview arrives!
        let db = try LocalDatabase(path: ":memory:")
        let fullBody = String(repeating: "Detailed deployment checklist item. ", count: 15)
        let olderMsg = MessageItem(
            id: "teams-msg-1",
            threadId: "teams-live-cp1",
            authorName: "Priya",
            isFromUser: false,
            body: "Earlier context with secret-fts-token-42",
            timestamp: now.addingTimeInterval(-120)
        )
        let hydratedLatest = MessageItem(
            id: "teams-msg-2",
            threadId: "teams-live-cp1",
            authorName: "Priya",
            isFromUser: false,
            body: fullBody,
            timestamp: now.addingTimeInterval(-60)
        )
        let hydratedThread = ThreadDetail(
            summary: InboxRowSummary(
                id: "teams-live-cp1",
                source: .teams,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Priya",
                title: "Priya",
                preview: String(fullBody.prefix(120)),
                updatedAt: hydratedLatest.timestamp,
                externalId: "cp1"
            ),
            whereLabel: "Direct chat on Microsoft Teams",
            messages: [olderMsg, hydratedLatest]
        )
        try await db.upsertThreads([hydratedThread], preserveUserBucket: false, pruneSource: nil)

        // Restart preview-only upsert with explicit `isPreviewTruncated: true` must NOT truncate stored full body or drop olderMsg
        let truncatedPreviewMsg = MessageItem(
            id: "teams-msg-2",
            threadId: "teams-live-cp1",
            authorName: "Priya",
            isFromUser: false,
            body: String(fullBody.prefix(199)) + "…",
            timestamp: hydratedLatest.timestamp,
            isPreviewTruncated: true
        )
        let previewRestartThread = ThreadDetail(
            summary: hydratedThread.summary,
            whereLabel: hydratedThread.whereLabel,
            messages: [truncatedPreviewMsg]
        )
        try await db.upsertThreads([previewRestartThread], preserveUserBucket: true, pruneSource: .teams)
        let afterPreviewRestart = try await db.fetchThreadDetail(id: "teams-live-cp1")
        #expect(afterPreviewRestart?.messages.count == 2)
        #expect(afterPreviewRestart?.messages.last?.body == fullBody)
        let ftsMatches = try await db.searchFTS(query: "secret-fts-token-42", includePersonal: false)
        #expect(ftsMatches.map(\.id).contains("teams-live-cp1"))

        // Legitimate non-truncated shortened edit (even ending in ellipsis!) MUST apply cleanly & update FTS!
        let editedShortMsg = MessageItem(
            id: "teams-msg-2",
            threadId: "teams-live-cp1",
            authorName: "Priya",
            isFromUser: false,
            body: "Detailed deployment checklist… updated-fts-token-99",
            timestamp: hydratedLatest.timestamp,
            isPreviewTruncated: false
        )
        let editedShortThread = ThreadDetail(
            summary: hydratedThread.summary,
            whereLabel: hydratedThread.whereLabel,
            messages: [editedShortMsg]
        )
        try await db.upsertThreads([editedShortThread], preserveUserBucket: true, pruneSource: .teams)
        let afterShortEdit = try await db.fetchThreadDetail(id: "teams-live-cp1")
        #expect(afterShortEdit?.messages.count == 2)
        #expect(afterShortEdit?.messages.last?.body == "Detailed deployment checklist… updated-fts-token-99")
        let editedFts = try await db.searchFTS(query: "updated-fts-token-99", includePersonal: false)
        #expect(editedFts.map(\.id).contains("teams-live-cp1"))

        // Brand-new message arriving via 1-message preview appends cleanly WITHOUT erasing hydrated scrollback
        let brandNewPreviewMsg = MessageItem(
            id: "teams-msg-3",
            threadId: "teams-live-cp1",
            authorName: "Priya",
            isFromUser: false,
            body: "One more thing!",
            timestamp: now.addingTimeInterval(-10)
        )
        var newerSummary = hydratedThread.summary
        newerSummary.updatedAt = brandNewPreviewMsg.timestamp
        newerSummary.preview = "One more thing!"
        let newerPreviewThread = ThreadDetail(
            summary: newerSummary,
            whereLabel: hydratedThread.whereLabel,
            messages: [brandNewPreviewMsg]
        )
        try await db.upsertThreads([newerPreviewThread], preserveUserBucket: true, pruneSource: .teams)
        let afterNewerPreview = try await db.fetchThreadDetail(id: "teams-live-cp1")
        #expect(afterNewerPreview?.messages.count == 3)
        #expect(afterNewerPreview?.messages.map(\.id) == ["teams-msg-1", "teams-msg-2", "teams-msg-3"])
        #expect(afterNewerPreview?.messages[1].body == "Detailed deployment checklist… updated-fts-token-99")
    }
}
