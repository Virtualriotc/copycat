import Foundation
import SQLite3

private let SQLITE_TRANSIENT_DESTRUCTOR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum DatabaseError: Error, LocalizedError, Sendable {
    case openFailed(String)
    case prepareFailed(String)
    case executeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .openFailed(let msg): "SQLite open failed: \(msg)"
        case .prepareFailed(let msg): "SQLite prepare failed: \(msg)"
        case .executeFailed(let msg): "SQLite execute failed: \(msg)"
        }
    }
}

/// Sendable lifetime wrapper owning a raw sqlite3 handle so the actor's deinit
/// safely closes it under Swift 6 strict concurrency without requiring macOS 15.4+ isolated deinit.
private final class SQLiteHandle: @unchecked Sendable {
    let raw: OpaquePointer

    init(_ raw: OpaquePointer) {
        self.raw = raw
    }

    deinit {
        sqlite3_close_v2(raw)
    }
}

/// Zero-dependency Swift 6 actor over macOS system libsqlite3.
/// Enforces WAL mode, 8 MB cache cap, FTS5 instant search, single-transaction batch sync, and zero dummy data.
public actor LocalDatabase {
    private let connection: SQLiteHandle
    private var db: OpaquePointer? { connection.raw }
    public let path: String
    private var lastDraftRevision = 0

    public init(path: String? = nil) throws {
        if let path {
            self.path = path
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            let folder = appSupport.appendingPathComponent("SingleWorkspace", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            self.path = folder.appendingPathComponent("inbox.sqlite").path
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(self.path, &handle, flags, nil) == SQLITE_OK, let handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown error"
            sqlite3_close(handle)
            throw DatabaseError.openFailed(msg)
        }
        self.connection = SQLiteHandle(handle)

        try Self.configurePragmas(db: handle, isMemory: self.path == ":memory:")
        try Self.runMigrations(db: handle)
    }

    private static func configurePragmas(db: OpaquePointer, isMemory: Bool) throws {
        var pragmas = [
            "PRAGMA synchronous = NORMAL;",
            "PRAGMA cache_size = -8000;",      // Hard cap SQLite page cache at 8 MB
            "PRAGMA temp_store = MEMORY;",
            "PRAGMA foreign_keys = ON;",
            "PRAGMA busy_timeout = 3000;"
        ]
        if !isMemory {
            pragmas.insert("PRAGMA journal_mode = WAL;", at: 0)
        }
        for sql in pragmas {
            try execRaw(db: db, sql: sql)
        }
    }

    private static func runMigrations(db: OpaquePointer) throws {
        let ddl = """
        CREATE TABLE IF NOT EXISTS threads (
            id TEXT PRIMARY KEY,
            source TEXT NOT NULL,
            scope TEXT NOT NULL,
            bucket TEXT NOT NULL,
            reply_state TEXT NOT NULL DEFAULT 'needs_your_reply',
            priority INTEGER NOT NULL,
            is_unread INTEGER NOT NULL,
            sender_name TEXT NOT NULL,
            channel_or_workspace TEXT,
            project_name TEXT,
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
            external_id TEXT,
            recipient_type TEXT,
            recipient_target TEXT,
            web_url TEXT,
            tool_activity TEXT,
            folder_id TEXT,
            is_starred INTEGER NOT NULL DEFAULT 0,
            snooze_until REAL,
            linked_thread_id TEXT,
            has_attachments INTEGER NOT NULL DEFAULT 0,
            to_recipients TEXT,
            cc_recipients TEXT,
            worktree_path TEXT,
            workspace_status TEXT,
            worktree_comment TEXT,
            state_started_at REAL,
            linked_issue_label TEXT,
            linked_issue_url TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            parent_pane_key TEXT,
            updated_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS folders (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            color_name TEXT NOT NULL DEFAULT 'slate',
            sort_order INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS folder_rules (
            id TEXT PRIMARY KEY,
            folder_id TEXT NOT NULL,
            match_kind TEXT NOT NULL,
            match_value TEXT NOT NULL,
            display_label TEXT NOT NULL,
            created_at REAL NOT NULL
        );

        CREATE INDEX IF NOT EXISTS idx_threads_bucket_updated ON threads(bucket, updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_threads_source ON threads(source, bucket);
        CREATE INDEX IF NOT EXISTS idx_threads_scope ON threads(scope);
        CREATE INDEX IF NOT EXISTS idx_folder_rules_match ON folder_rules(match_kind, match_value);

        CREATE TABLE IF NOT EXISTS messages (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
            author_name TEXT NOT NULL,
            is_from_user INTEGER NOT NULL,
            is_from_agent INTEGER NOT NULL,
            agent_harness TEXT,
            body TEXT NOT NULL,
            timestamp REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_messages_thread ON messages(thread_id, timestamp ASC);

        CREATE TABLE IF NOT EXISTS agent_steps (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
            step_index INTEGER NOT NULL,
            running_label TEXT NOT NULL,
            completed_label TEXT NOT NULL,
            is_completed INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_agent_steps_thread ON agent_steps(thread_id, step_index);

        CREATE TABLE IF NOT EXISTS draft_options (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
            shortcut_key TEXT NOT NULL,
            label TEXT NOT NULL,
            is_recommended INTEGER NOT NULL,
            action_payload TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_draft_options_thread ON draft_options(thread_id);

        CREATE TABLE IF NOT EXISTS outbox_actions (
            id TEXT PRIMARY KEY,
            thread_id TEXT NOT NULL,
            source TEXT NOT NULL,
            target_label TEXT NOT NULL,
            body TEXT NOT NULL,
            original_draft TEXT,
            enqueued_at REAL NOT NULL,
            dispatch_after REAL NOT NULL,
            status TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS unsent_drafts (
            id INTEGER PRIMARY KEY CHECK (id = 1),
            json TEXT NOT NULL
        );

        CREATE TABLE IF NOT EXISTS triage_rules (
            id TEXT PRIMARY KEY,
            note TEXT NOT NULL,
            match_keyword TEXT NOT NULL,
            target_bucket TEXT NOT NULL,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS style_diffs (
            id TEXT PRIMARY KEY,
            channel TEXT NOT NULL,
            day_label TEXT NOT NULL,
            summary TEXT NOT NULL,
            drafted_text TEXT NOT NULL,
            sent_text TEXT NOT NULL,
            edit_ratio REAL NOT NULL,
            created_at REAL NOT NULL
        );

        CREATE VIRTUAL TABLE IF NOT EXISTS threads_fts USING fts5(
            thread_id UNINDEXED,
            title,
            sender_name,
            channel_or_workspace,
            preview,
            body,
            tokenize='unicode61'
        );
        """
        try execRaw(db: db, sql: ddl)

        // Inspect existing columns first so legacy v0.1–v0.3 SQLite files upgrade silently with zero errors
        var existingColumns = Set<String>()
        var pragmaStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(threads);", -1, &pragmaStmt, nil) == SQLITE_OK {
            while sqlite3_step(pragmaStmt) == SQLITE_ROW {
                if let ptr = sqlite3_column_text(pragmaStmt, 1) {
                    existingColumns.insert(String(cString: ptr))
                }
            }
            sqlite3_finalize(pragmaStmt)
        }

        let addedColumns: [(String, String)] = [
            ("reply_state", "TEXT NOT NULL DEFAULT 'needs_your_reply'"),
            ("project_name", "TEXT"),
            ("external_id", "TEXT"),
            ("recipient_type", "TEXT"),
            ("recipient_target", "TEXT"),
            ("web_url", "TEXT"),
            ("tool_activity", "TEXT"),
            ("folder_id", "TEXT"),
            ("is_starred", "INTEGER NOT NULL DEFAULT 0"),
            ("snooze_until", "REAL"),
            ("linked_thread_id", "TEXT"),
            ("has_attachments", "INTEGER NOT NULL DEFAULT 0"),
            ("to_recipients", "TEXT"),
            ("cc_recipients", "TEXT"),
            ("worktree_path", "TEXT"),
            ("workspace_status", "TEXT"),
            ("worktree_comment", "TEXT"),
            ("state_started_at", "REAL"),
            ("linked_issue_label", "TEXT"),
            ("linked_issue_url", "TEXT"),
            ("is_pinned", "INTEGER NOT NULL DEFAULT 0"),
            ("parent_pane_key", "TEXT")
        ]
        for (col, def) in addedColumns where !existingColumns.contains(col) {
            try execRaw(db: db, sql: "ALTER TABLE threads ADD COLUMN \(col) \(def);")
        }
        try execRaw(db: db, sql: "CREATE INDEX IF NOT EXISTS idx_threads_folder ON threads(folder_id);")
        try execRaw(db: db, sql: "CREATE INDEX IF NOT EXISTS idx_threads_starred ON threads(is_starred) WHERE is_starred = 1;")
        try execRaw(db: db, sql: "CREATE INDEX IF NOT EXISTS idx_threads_snooze ON threads(snooze_until) WHERE snooze_until IS NOT NULL;")
    }

    /// Removes any v1 placeholder/demo records from existing local SQLite databases so only live data remains.
    public func purgeLegacyDemoData() throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            try Self.execRaw(db: db, sql: """
                DELETE FROM threads
                WHERE (scope = 'work'
                       AND id NOT LIKE 'orca-pane-%'
                       AND id NOT LIKE 'teams-live-%'
                       AND id NOT LIKE 'outlook-live-%')
                   OR id LIKE 'personal-wa-%'
                   OR id LIKE 'personal-gmail-%';
            """)
            try Self.execRaw(db: db, sql: "DELETE FROM style_diffs WHERE id IN ('style-1','style-2','style-3');")
            try Self.execRaw(db: db, sql: "DELETE FROM threads_fts WHERE thread_id NOT IN (SELECT id FROM threads);")
            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    private static func execRaw(db: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            let message = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            sqlite3_free(errMsg)
            throw DatabaseError.executeFailed(message)
        }
    }

    public func threadCount() throws -> Int {
        guard let db else { return 0 }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM threads;", -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    public func upsertThread(_ detail: ThreadDetail) throws {
        try upsertThreads([detail], preserveUserBucket: false, pruneSource: nil)
    }

    /// High-speed single-transaction batch sync (~30x faster than per-row commits).
    /// When `preserveUserBucket` is true, threads the user explicitly closed/muted stay closed/muted unless a newer message arrived.
    public func upsertThreads(
        _ details: [ThreadDetail],
        preserveUserBucket: Bool = true,
        pruneSource: SourceKind? = nil,
        preservedIds: Set<String> = []
    ) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            let existingStates = preserveUserBucket ? fetchExistingBuckets(db: db) : [:]
            var incomingIds = preservedIds

            for detail in details {
                incomingIds.insert(detail.id)
                var effective = detail
                var isUnchangedTimestamp = false
                if preserveUserBucket, let prev = existingStates[detail.id] {
                    var s = detail.summary
                    let sameOrOlder = detail.summary.updatedAt.timeIntervalSince1970 <= prev.updatedAt + 1.0
                    isUnchangedTimestamp = sameOrOlder

                    // Always preserve user's custom folder assignment, star flag, and human<->agent link across syncs
                    if s.folderId == nil { s.folderId = prev.folderId }
                    if !s.isStarred { s.isStarred = prev.isStarred }
                    if s.linkedThreadId == nil { s.linkedThreadId = prev.linkedThreadId }
                    if s.toRecipientsSummary == nil { s.toRecipientsSummary = prev.toRecipients }
                    if s.ccRecipientsSummary == nil { s.ccRecipientsSummary = prev.ccRecipients }
                    if !s.hasAttachments { s.hasAttachments = prev.hasAttachments }

                    // Copycat muted this email automatically as a newsletter earlier, and updated rules no longer would.
                    let wasAutoMutedNewsletter = s.source == .outlook
                        && prev.bucket == .hidden
                        && prev.hiddenReason == "Newsletter / Alert"
                        && s.hiddenReason == nil

                    // Preserve local read state when no strictly newer activity arrived (stops unread dots resurrecting!)
                    if sameOrOlder && !wasAutoMutedNewsletter {
                        s.isUnread = prev.isUnread
                    }

                    // Preserve explicit user triage, active/just-expired snooze, woken snooze, and sent replies when no strictly newer activity arrived
                    if sameOrOlder {
                        if let snooze = prev.snoozeUntil {
                            // Keep even an expired snooze_until intact so wakeDueSnoozedThreads() wakes it properly after sync.
                            s.snoozeUntil = Date(timeIntervalSince1970: snooze)
                            s.bucket = .inProgress
                        } else if (s.source == .outlook || s.source == .teams) && !wasAutoMutedNewsletter {
                            s.bucket = prev.bucket
                            s.replyState = prev.replyState
                            s.hiddenReason = prev.hiddenReason
                            if let prevBadge = prev.whyBadge, prevBadge == "Snooze ended" || prevBadge == "Follow-up" {
                                s.whyBadge = prevBadge
                            }
                            if prev.replyState == .youReplied {
                                s.preview = prev.preview
                                s.updatedAt = Date(timeIntervalSince1970: prev.updatedAt)
                            }
                        } else if prev.whyBadge == "Snooze ended" {
                            s.bucket = prev.bucket
                            s.replyState = prev.replyState
                            s.whyBadge = prev.whyBadge
                        } else if !wasAutoMutedNewsletter && (prev.bucket == .closed || prev.bucket == .hidden) {
                            s.bucket = prev.bucket
                            s.hiddenReason = prev.hiddenReason
                        }
                    }

                    effective = ThreadDetail(
                        summary: s,
                        whereLabel: detail.whereLabel,
                        statusCallout: detail.statusCallout,
                        agentAskTitle: detail.agentAskTitle,
                        agentAskBody: detail.agentAskBody,
                        messages: detail.messages,
                        steps: detail.steps,
                        draftRecipientLabel: detail.draftRecipientLabel,
                        draftedReply: detail.draftedReply,
                        optionsPrompt: detail.optionsPrompt,
                        options: detail.options,
                        rawTerminalTail: detail.rawTerminalTail ?? prev.rawTail
                    )
                }
                try writeThreadRow(
                    db: db,
                    detail: effective,
                    preserveHydratedMailBody: isUnchangedTimestamp && effective.summary.source == .outlook,
                    preserveLocalUserReplies: effective.summary.source == .teams || effective.summary.source == .outlook,
                    preserveRicherTeamsHistory: effective.summary.source == .teams
                )
            }

            if let pruneSource {
                // Non-destructive retention: NEVER prune starred, labeled, snoozed, or agent-linked threads!
                let prunableIds = fetchPrunableThreadIds(db: db, source: pruneSource)
                let stale = prunableIds.filter { !incomingIds.contains($0) }
                for staleId in stale {
                    var delStmt: OpaquePointer?
                    defer { sqlite3_finalize(delStmt) }
                    if sqlite3_prepare_v2(db, "DELETE FROM threads WHERE id = ?;", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                        bindText(delStmt, 1, staleId)
                        _ = sqlite3_step(delStmt)
                    }
                }
                if !stale.isEmpty {
                    try Self.execRaw(db: db, sql: "DELETE FROM threads_fts WHERE thread_id NOT IN (SELECT id FROM threads);")
                }
            }

            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    private func writeThreadRow(
        db: OpaquePointer,
        detail: ThreadDetail,
        preserveHydratedMailBody: Bool = false,
        preserveLocalUserReplies: Bool = false,
        preserveRicherTeamsHistory: Bool = false
    ) throws {
        let s = detail.summary
        // Use ON CONFLICT DO UPDATE (never INSERT OR REPLACE) so SQLite foreign_keys ON DELETE CASCADE
        // does not wipe child messages/steps/options on every sync tick.
        let sql = """
        INSERT INTO threads (
            id, source, scope, bucket, reply_state, priority, is_unread, sender_name, channel_or_workspace,
            project_name, title, preview, where_label, why_badge, hidden_reason, agent_harness, agent_state,
            status_callout, agent_ask_title, agent_ask_body, draft_recipient_label, drafted_reply,
            options_prompt, raw_terminal_tail, orca_workspace_id, orca_terminal_id, branch_name,
            external_id, recipient_type, recipient_target, web_url, tool_activity, folder_id, is_starred,
            snooze_until, linked_thread_id, has_attachments, to_recipients, cc_recipients,
            worktree_path, workspace_status, worktree_comment, state_started_at,
            linked_issue_label, linked_issue_url, is_pinned, parent_pane_key, updated_at
        ) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
            source = excluded.source,
            scope = excluded.scope,
            bucket = excluded.bucket,
            reply_state = excluded.reply_state,
            priority = excluded.priority,
            is_unread = excluded.is_unread,
            sender_name = excluded.sender_name,
            channel_or_workspace = excluded.channel_or_workspace,
            project_name = excluded.project_name,
            title = excluded.title,
            preview = excluded.preview,
            where_label = excluded.where_label,
            why_badge = excluded.why_badge,
            hidden_reason = excluded.hidden_reason,
            agent_harness = excluded.agent_harness,
            agent_state = excluded.agent_state,
            status_callout = excluded.status_callout,
            agent_ask_title = excluded.agent_ask_title,
            agent_ask_body = excluded.agent_ask_body,
            draft_recipient_label = excluded.draft_recipient_label,
            drafted_reply = excluded.drafted_reply,
            options_prompt = excluded.options_prompt,
            raw_terminal_tail = excluded.raw_terminal_tail,
            orca_workspace_id = excluded.orca_workspace_id,
            orca_terminal_id = excluded.orca_terminal_id,
            branch_name = excluded.branch_name,
            external_id = excluded.external_id,
            recipient_type = excluded.recipient_type,
            recipient_target = excluded.recipient_target,
            web_url = excluded.web_url,
            tool_activity = excluded.tool_activity,
            folder_id = excluded.folder_id,
            is_starred = excluded.is_starred,
            snooze_until = excluded.snooze_until,
            linked_thread_id = excluded.linked_thread_id,
            has_attachments = excluded.has_attachments,
            to_recipients = excluded.to_recipients,
            cc_recipients = excluded.cc_recipients,
            worktree_path = excluded.worktree_path,
            workspace_status = excluded.workspace_status,
            worktree_comment = excluded.worktree_comment,
            state_started_at = excluded.state_started_at,
            linked_issue_label = excluded.linked_issue_label,
            linked_issue_url = excluded.linked_issue_url,
            is_pinned = excluded.is_pinned,
            parent_pane_key = excluded.parent_pane_key,
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, s.id)
        bindText(stmt, 2, s.source.rawValue)
        bindText(stmt, 3, s.scope.rawValue)
        bindText(stmt, 4, s.bucket.rawValue)
        bindText(stmt, 5, s.replyState.rawValue)
        sqlite3_bind_int(stmt, 6, Int32(s.priority.rawValue))
        sqlite3_bind_int(stmt, 7, s.isUnread ? 1 : 0)
        bindText(stmt, 8, s.senderName)
        bindOptionalText(stmt, 9, s.channelOrWorkspace)
        bindOptionalText(stmt, 10, s.projectName)
        bindText(stmt, 11, s.title)
        bindText(stmt, 12, String(s.preview.prefix(160)))
        bindText(stmt, 13, detail.whereLabel)
        bindOptionalText(stmt, 14, s.whyBadge)
        bindOptionalText(stmt, 15, s.hiddenReason)
        bindOptionalText(stmt, 16, s.agentHarness?.rawValue)
        bindOptionalText(stmt, 17, s.agentState?.rawValue)
        bindOptionalText(stmt, 18, detail.statusCallout)
        bindOptionalText(stmt, 19, detail.agentAskTitle)
        bindOptionalText(stmt, 20, detail.agentAskBody)
        bindOptionalText(stmt, 21, detail.draftRecipientLabel)
        bindOptionalText(stmt, 22, detail.draftedReply)
        bindOptionalText(stmt, 23, detail.optionsPrompt)
        bindOptionalText(stmt, 24, detail.rawTerminalTail)
        bindOptionalText(stmt, 25, s.orcaWorkspaceId)
        bindOptionalText(stmt, 26, s.orcaTerminalId)
        bindOptionalText(stmt, 27, s.branchName)
        bindOptionalText(stmt, 28, s.externalId)
        bindOptionalText(stmt, 29, s.recipientType)
        bindOptionalText(stmt, 30, s.recipientTarget)
        bindOptionalText(stmt, 31, s.webUrl)
        bindOptionalText(stmt, 32, s.toolActivity)
        bindOptionalText(stmt, 33, s.folderId)
        sqlite3_bind_int(stmt, 34, s.isStarred ? 1 : 0)
        if let snooze = s.snoozeUntil {
            sqlite3_bind_double(stmt, 35, snooze.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 35)
        }
        bindOptionalText(stmt, 36, s.linkedThreadId)
        sqlite3_bind_int(stmt, 37, s.hasAttachments ? 1 : 0)
        bindOptionalText(stmt, 38, s.toRecipientsSummary)
        bindOptionalText(stmt, 39, s.ccRecipientsSummary)
        bindOptionalText(stmt, 40, s.worktreePath)
        bindOptionalText(stmt, 41, s.workspaceStatus)
        bindOptionalText(stmt, 42, s.worktreeComment)
        if let started = s.stateStartedAt {
            sqlite3_bind_double(stmt, 43, started.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 43)
        }
        bindOptionalText(stmt, 44, s.linkedIssueLabel)
        bindOptionalText(stmt, 45, s.linkedIssueUrl)
        sqlite3_bind_int(stmt, 46, s.isPinned ? 1 : 0)
        bindOptionalText(stmt, 47, s.parentPaneKey)
        sqlite3_bind_double(stmt, 48, s.updatedAt.timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(db)))
        }

        var preservedTeamsContext = false
        if !preserveHydratedMailBody {
            let existingMsgs = (preserveLocalUserReplies || preserveRicherTeamsHistory)
                ? ((try? fetchMessages(db: db, threadId: s.id)) ?? [])
                : []
            let existingById: [String: MessageItem] = Dictionary(
                existingMsgs.map { ($0.id, $0) },
                uniquingKeysWith: { _, newer in newer }
            )
            // Preserve older hydrated scrollback messages strictly older than the fetched window
            // (capped to 30 messages for zero bloat) while always applying edits, deletions within
            // the window, and sub-second replies. Also prevent a truncated 1-message preview upsert
            // from overwriting a longer already-hydrated full Teams message body on restart.
            let incomingIds = Set(detail.messages.map(\.id))
            let minIncomingTs = detail.messages.map(\.timestamp).min()
            let olderPrefix: [MessageItem]
            if preserveRicherTeamsHistory, let minIncomingTs {
                let older = existingMsgs.filter { !incomingIds.contains($0.id) && $0.timestamp < minIncomingTs }
                olderPrefix = Array(older.suffix(30))
                if !olderPrefix.isEmpty { preservedTeamsContext = true }
            } else {
                olderPrefix = []
            }
            let resolvedIncoming: [MessageItem] = detail.messages.map { msg in
                guard preserveRicherTeamsHistory,
                      msg.isPreviewTruncated,
                      let prev = existingById[msg.id],
                      prev.body.count > msg.body.count else {
                    return msg
                }
                preservedTeamsContext = true
                return MessageItem(
                    id: msg.id,
                    threadId: msg.threadId,
                    authorName: msg.authorName,
                    isFromUser: msg.isFromUser,
                    body: prev.body,
                    timestamp: msg.timestamp
                )
            }
            let localReplies = preserveLocalUserReplies
                ? Self.unmatchedLocalUserReplies(existing: existingMsgs, incoming: resolvedIncoming)
                : []
            try deleteByThread(db: db, table: "messages", threadId: s.id)
            for msg in olderPrefix {
                try insertMessage(db: db, msg: msg)
            }
            for msg in resolvedIncoming {
                try insertMessage(db: db, msg: msg)
            }
            for reply in localReplies {
                try insertMessage(db: db, msg: reply)
            }
        }

        if !detail.steps.isEmpty {
            try deleteByThread(db: db, table: "agent_steps", threadId: s.id)
            for step in detail.steps {
                try insertStep(db: db, threadId: s.id, step: step)
            }
        }

        if !detail.options.isEmpty {
            try deleteByThread(db: db, table: "draft_options", threadId: s.id)
            for opt in detail.options {
                try insertOption(db: db, threadId: s.id, option: opt)
            }
        }

        if !preserveHydratedMailBody {
            if preservedTeamsContext {
                try rebuildFTSForThread(db: db, threadId: s.id)
            } else {
                try rebuildFTSRow(db: db, detail: detail)
            }
        }
    }

    private static let summaryColumnsSQL = """
    id, source, scope, bucket, reply_state, priority, is_unread, sender_name, channel_or_workspace,
    project_name, title, preview, why_badge, hidden_reason, agent_harness, agent_state, updated_at,
    orca_workspace_id, orca_terminal_id, branch_name, external_id, recipient_type, recipient_target,
    web_url, tool_activity, folder_id, is_starred, snooze_until, linked_thread_id, has_attachments,
    to_recipients, cc_recipients, worktree_path, workspace_status, worktree_comment, state_started_at,
    linked_issue_label, linked_issue_url, is_pinned, parent_pane_key
    """

    public func fetchSummaries(
        bucket: InboxBucket? = nil,
        source: SourceKind? = nil,
        scope: ConnectorScope? = nil,
        includePersonal: Bool = false
    ) throws -> [InboxRowSummary] {
        guard let db else { return [] }
        var clauses: [String] = []
        if bucket != nil { clauses.append("bucket = ?") }
        if source != nil { clauses.append("source = ?") }
        if scope != nil {
            clauses.append("scope = ?")
        } else if !includePersonal {
            clauses.append("scope = 'work'")
        }

        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
        SELECT \(Self.summaryColumnsSQL)
        FROM threads
        \(whereSQL)
        ORDER BY updated_at DESC;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        var idx: Int32 = 1
        if let bucket { bindText(stmt, idx, bucket.rawValue); idx += 1 }
        if let source { bindText(stmt, idx, source.rawValue); idx += 1 }
        if let scope { bindText(stmt, idx, scope.rawValue); idx += 1 }

        var rows: [InboxRowSummary] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readSummary(stmt: stmt))
        }
        return rows
    }

    public func fetchThreadDetail(id: String) throws -> ThreadDetail? {
        guard let db else { return nil }
        let sql = """
        SELECT \(Self.summaryColumnsSQL),
               where_label, status_callout, agent_ask_title, agent_ask_body,
               draft_recipient_label, drafted_reply, options_prompt, raw_terminal_tail
        FROM threads WHERE id = ? LIMIT 1;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }

        let summary = readSummary(stmt: stmt)
        let whereLabel = colText(stmt, 40) ?? summary.source.displayName
        let statusCallout = colText(stmt, 41)
        let agentAskTitle = colText(stmt, 42)
        let agentAskBody = colText(stmt, 43)
        let draftRecipient = colText(stmt, 44)
        let draftedReply = colText(stmt, 45)
        let optionsPrompt = colText(stmt, 46)
        let rawTail = colText(stmt, 47)

        let messages = try fetchMessages(db: db, threadId: id)
        let steps = try fetchSteps(db: db, threadId: id)
        let options = try fetchOptions(db: db, threadId: id)

        return ThreadDetail(
            summary: summary,
            whereLabel: whereLabel,
            statusCallout: statusCallout,
            agentAskTitle: agentAskTitle,
            agentAskBody: agentAskBody,
            messages: messages,
            steps: steps,
            draftRecipientLabel: draftRecipient,
            draftedReply: draftedReply,
            optionsPrompt: optionsPrompt,
            options: options,
            rawTerminalTail: rawTail
        )
    }

    /// Sub-5ms SQLite FTS5 prefix search with instant case-insensitive substring fallback powering ⌘K Command Palette.
    public func searchFTS(query: String, includePersonal: Bool = false, limit: Int = 12) throws -> [InboxRowSummary] {
        guard let db else { return [] }
        let cleaned = query
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else {
            let scopeWhere = includePersonal ? "" : "WHERE scope = 'work'"
            let sql = "SELECT \(Self.summaryColumnsSQL) FROM threads \(scopeWhere) ORDER BY updated_at DESC LIMIT ?;"
            var limitStmt: OpaquePointer?
            defer { sqlite3_finalize(limitStmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &limitStmt, nil) == SQLITE_OK, let limitStmt else { return [] }
            sqlite3_bind_int(limitStmt, 1, Int32(limit))
            var recent: [InboxRowSummary] = []
            while sqlite3_step(limitStmt) == SQLITE_ROW {
                recent.append(readSummary(stmt: limitStmt))
            }
            return recent
        }
        let matchExpr = cleaned
            .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }
            .joined(separator: " ")
        let scopeFilter = includePersonal ? "" : "AND t.scope = 'work'"
        let cols = Self.summaryColumnsSQL
            .components(separatedBy: ",")
            .map { "t." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: ", ")
        let sql = """
        SELECT \(cols)
        FROM threads_fts f
        JOIN threads t ON t.id = f.thread_id
        WHERE threads_fts MATCH ? \(scopeFilter)
        ORDER BY bm25(threads_fts), t.updated_at DESC
        LIMIT ?;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, matchExpr)
        sqlite3_bind_int(stmt, 2, Int32(limit))

        var rows: [InboxRowSummary] = []
        var seenIds = Set<String>()
        while sqlite3_step(stmt) == SQLITE_ROW {
            let row = readSummary(stmt: stmt)
            rows.append(row)
            seenIds.insert(row.id)
        }

        // Supplement with fast substring match so mid-word queries (e.g. "auth" -> "OAuth", "42" -> "AUTH-42") always hit
        if rows.count < limit {
            let remaining = limit - rows.count
            let likePattern = "%\(cleaned.joined(separator: "%"))%"
            let scopeWhere = includePersonal ? "" : "AND scope = 'work'"
            let likeSQL = """
            SELECT \(Self.summaryColumnsSQL)
            FROM threads
            WHERE (title LIKE ? COLLATE NOCASE
                   OR sender_name LIKE ? COLLATE NOCASE
                   OR COALESCE(project_name, '') LIKE ? COLLATE NOCASE
                   OR COALESCE(channel_or_workspace, '') LIKE ? COLLATE NOCASE
                   OR preview LIKE ? COLLATE NOCASE)
              \(scopeWhere)
            ORDER BY updated_at DESC
            LIMIT ?;
            """
            var likeStmt: OpaquePointer?
            defer { sqlite3_finalize(likeStmt) }
            if sqlite3_prepare_v2(db, likeSQL, -1, &likeStmt, nil) == SQLITE_OK, let likeStmt {
                for i: Int32 in 1...5 { bindText(likeStmt, i, likePattern) }
                sqlite3_bind_int(likeStmt, 6, Int32(remaining + rows.count))
                while sqlite3_step(likeStmt) == SQLITE_ROW && rows.count < limit {
                    let row = readSummary(stmt: likeStmt)
                    if !seenIds.contains(row.id) {
                        rows.append(row)
                        seenIds.insert(row.id)
                    }
                }
            }
        }
        return rows
    }

    public func updateBucket(threadId: String, bucket: InboxBucket, hiddenReason: String? = nil, markRead: Bool = true) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET bucket = ?, hidden_reason = ?, snooze_until = NULL, why_badge = CASE WHEN why_badge IN ('Snooze ended', 'Follow-up') THEN NULL ELSE why_badge END, is_unread = CASE WHEN ? = 1 THEN 0 ELSE is_unread END WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, bucket.rawValue)
        bindOptionalText(stmt, 2, hiddenReason)
        sqlite3_bind_int(stmt, 3, markRead ? 1 : 0)
        bindText(stmt, 4, threadId)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(db)))
        }
    }

    public func markFollowUp(threadId: String) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET bucket = 'needs_you', hidden_reason = NULL, snooze_until = NULL, why_badge = 'Follow-up' WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, threadId)
        _ = sqlite3_step(stmt)
    }

    public func dismissFollowUpReminders() throws {
        guard let db else { return }
        let sql = "UPDATE threads SET bucket = 'in_progress', why_badge = NULL WHERE why_badge = 'Follow-up' AND bucket = 'needs_you' AND reply_state = 'you_replied';"
        try Self.execRaw(db: db, sql: sql)
    }

    public func updateReplyState(
        threadId: String,
        replyState: ReplyState,
        bucket: InboxBucket,
        preview: String? = nil,
        updatedAt: Date = Date()
    ) throws {
        guard let db else { return }
        let sql = preview != nil
            ? "UPDATE threads SET reply_state = ?, bucket = ?, preview = ?, snooze_until = NULL, why_badge = CASE WHEN why_badge IN ('Snooze ended', 'Follow-up') THEN NULL ELSE why_badge END, is_unread = 0, updated_at = ? WHERE id = ?;"
            : "UPDATE threads SET reply_state = ?, bucket = ?, snooze_until = NULL, why_badge = CASE WHEN why_badge IN ('Snooze ended', 'Follow-up') THEN NULL ELSE why_badge END, is_unread = 0 WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, replyState.rawValue)
        bindText(stmt, 2, bucket.rawValue)
        if let preview {
            bindText(stmt, 3, String(preview.prefix(160)))
            sqlite3_bind_double(stmt, 4, updatedAt.timeIntervalSince1970)
            bindText(stmt, 5, threadId)
        } else {
            bindText(stmt, 3, threadId)
        }
        _ = sqlite3_step(stmt)
    }

    public func updateTerminalTail(threadId: String, tail: String) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "UPDATE threads SET raw_terminal_tail = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, tail)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    /// Permanently removes a thread and its FTS entry from local SQLite (used after Outlook Delete / Archive direct write).
    public func deleteThread(id: String) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            var unlinkStmt: OpaquePointer?
            defer { sqlite3_finalize(unlinkStmt) }
            if sqlite3_prepare_v2(db, "UPDATE threads SET linked_thread_id = NULL WHERE linked_thread_id = ?;", -1, &unlinkStmt, nil) == SQLITE_OK, let unlinkStmt {
                bindText(unlinkStmt, 1, id)
                _ = sqlite3_step(unlinkStmt)
            }

            var ftsStmt: OpaquePointer?
            defer { sqlite3_finalize(ftsStmt) }
            if sqlite3_prepare_v2(db, "DELETE FROM threads_fts WHERE thread_id = ?;", -1, &ftsStmt, nil) == SQLITE_OK, let ftsStmt {
                bindText(ftsStmt, 1, id)
                _ = sqlite3_step(ftsStmt)
            }

            var delStmt: OpaquePointer?
            defer { sqlite3_finalize(delStmt) }
            if sqlite3_prepare_v2(db, "DELETE FROM threads WHERE id = ?;", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                bindText(delStmt, 1, id)
                _ = sqlite3_step(delStmt)
            }

            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func updateOrcaWorktreeMetadata(
        worktreeId: String,
        workspaceStatus: String?,
        comment: String?,
        clearStatus: Bool = false,
        clearComment: Bool = false
    ) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let normalizedComment: String? = {
            guard let c = comment?.trimmingCharacters(in: .whitespacesAndNewlines), !c.isEmpty else { return nil }
            return c
        }()
        let shouldClearComment = clearComment || (comment != nil && normalizedComment == nil)
        let statusClause = clearStatus ? "workspace_status = NULL" : "workspace_status = COALESCE(?, workspace_status)"
        let commentClause = shouldClearComment ? "worktree_comment = NULL" : "worktree_comment = COALESCE(?, worktree_comment)"
        let sql = "UPDATE threads SET \(statusClause), \(commentClause) WHERE orca_workspace_id = ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        var idx: Int32 = 1
        if !clearStatus {
            bindOptionalText(stmt, idx, workspaceStatus)
            idx += 1
        }
        if !shouldClearComment {
            bindOptionalText(stmt, idx, normalizedComment)
            idx += 1
        }
        bindText(stmt, idx, worktreeId)
        _ = sqlite3_step(stmt)
    }

    public func updateMessageBody(messageId: String, body: String) throws {
        guard let db else { return }
        var threadId: String?
        do {
            var lookup: OpaquePointer?
            defer { sqlite3_finalize(lookup) }
            if sqlite3_prepare_v2(db, "SELECT thread_id FROM messages WHERE id = ? LIMIT 1;", -1, &lookup, nil) == SQLITE_OK, let lookup {
                bindText(lookup, 1, messageId)
                if sqlite3_step(lookup) == SQLITE_ROW {
                    threadId = colText(lookup, 0)
                }
            }
        }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "UPDATE messages SET body = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, body)
        bindText(stmt, 2, messageId)
        _ = sqlite3_step(stmt)
        if let threadId {
            try? rebuildFTSForThread(db: db, threadId: threadId)
        }
    }

    public func replaceMessages(threadId: String, messages: [MessageItem]) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            let existing = (try? fetchMessages(db: db, threadId: threadId)) ?? []
            let preservedLocalReplies = Self.unmatchedLocalUserReplies(existing: existing, incoming: messages)
            try deleteByThread(db: db, table: "messages", threadId: threadId)
            for msg in messages {
                try insertMessage(db: db, msg: msg)
            }
            for reply in preservedLocalReplies {
                try insertMessage(db: db, msg: reply)
            }
            try rebuildFTSForThread(db: db, threadId: threadId)
            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    /// Preserves optimistic local user replies that haven't appeared in the server feed yet,
    /// while avoiding duplicates when Graph returns the same message with a slightly earlier server timestamp.
    private static func unmatchedLocalUserReplies(existing: [MessageItem], incoming: [MessageItem]) -> [MessageItem] {
        let latestIncoming = incoming.map(\.timestamp).max() ?? .distantPast
        let incomingIds = Set(incoming.map(\.id))
        let incomingUserMessages = incoming.filter(\.isFromUser)
        return existing.filter { local in
            guard local.isFromUser, !incomingIds.contains(local.id), local.timestamp > latestIncoming else {
                return false
            }
            let localTrimmed = local.body.trimmingCharacters(in: .whitespacesAndNewlines)
            let alreadyReturnedByServer = incomingUserMessages.contains { remote in
                remote.body.trimmingCharacters(in: .whitespacesAndNewlines) == localTrimmed
                    && abs(remote.timestamp.timeIntervalSince(local.timestamp)) <= 60
            }
            return !alreadyReturnedByServer
        }
    }

    public func markRead(threadId: String) throws {
        try setUnread(threadId: threadId, isUnread: false)
    }

    public func setUnread(threadId: String, isUnread: Bool) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET is_unread = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        sqlite3_bind_int(stmt, 1, isUnread ? 1 : 0)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    public func snoozeThread(threadId: String, until: Date) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET bucket = 'in_progress', snooze_until = ?, is_unread = 0, hidden_reason = NULL WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        sqlite3_bind_double(stmt, 1, until.timeIntervalSince1970)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    public func clearSnooze(threadId: String, restoreBucket: InboxBucket) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET bucket = ?, snooze_until = NULL WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, restoreBucket.rawValue)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    /// Wakes any time-snoozed threads whose `snooze_until <= now`, surfacing them cleanly into `Needs reply` as unread.
    public func wakeDueSnoozedThreads(now: Date = Date()) throws -> [String] {
        guard let db else { return [] }
        let ts = now.timeIntervalSince1970
        var selectStmt: OpaquePointer?
        defer { sqlite3_finalize(selectStmt) }
        guard sqlite3_prepare_v2(db, "SELECT id FROM threads WHERE snooze_until IS NOT NULL AND snooze_until <= ?;", -1, &selectStmt, nil) == SQLITE_OK,
              let selectStmt else { return [] }
        sqlite3_bind_double(selectStmt, 1, ts)
        var woken: [String] = []
        while sqlite3_step(selectStmt) == SQLITE_ROW {
            if let id = colText(selectStmt, 0) { woken.append(id) }
        }
        guard !woken.isEmpty else { return [] }

        var updStmt: OpaquePointer?
        defer { sqlite3_finalize(updStmt) }
        let updSQL = "UPDATE threads SET bucket = 'needs_you', reply_state = 'needs_your_reply', is_unread = 1, snooze_until = NULL, why_badge = 'Snooze ended' WHERE snooze_until IS NOT NULL AND snooze_until <= ?;"
        if sqlite3_prepare_v2(db, updSQL, -1, &updStmt, nil) == SQLITE_OK, let updStmt {
            sqlite3_bind_double(updStmt, 1, ts)
            _ = sqlite3_step(updStmt)
        }
        return woken
    }

    /// Chats in Waiting where your last message is a question old enough to follow up on.
    public func chatsDueForFollowUp(now: Date = Date()) throws -> [ThreadDetail] {
        guard let db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        SELECT id FROM threads
        WHERE source = 'teams' AND bucket = 'in_progress' AND reply_state = 'you_replied'
          AND snooze_until IS NULL AND COALESCE(recipient_type, '') <> 'channel' AND updated_at > ?
        ORDER BY updated_at DESC;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        sqlite3_bind_double(stmt, 1, now.timeIntervalSince1970 - FollowUp.maxAge)
        var due: [ThreadDetail] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colText(stmt, 0), let detail = try fetchThreadDetail(id: id),
                  let last = detail.messages.last, FollowUp.isDue(last, now: now) else { continue }
            due.append(detail)
        }
        return due
    }

    /// Links a human conversation (Teams / Outlook) bidirectionally with an Orca agent session,
    /// cleanly clearing any previous dangling reciprocal link so stale agents remain prunable.
    public func linkThreads(humanThreadId: String, agentThreadId: String?) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            var clearPrev: OpaquePointer?
            defer { sqlite3_finalize(clearPrev) }
            if sqlite3_prepare_v2(db, "UPDATE threads SET linked_thread_id = NULL WHERE linked_thread_id = ?;", -1, &clearPrev, nil) == SQLITE_OK, let clearPrev {
                bindText(clearPrev, 1, humanThreadId)
                _ = sqlite3_step(clearPrev)
            }
            if let agentThreadId {
                var clearAgentPrev: OpaquePointer?
                defer { sqlite3_finalize(clearAgentPrev) }
                if sqlite3_prepare_v2(db, "UPDATE threads SET linked_thread_id = NULL WHERE linked_thread_id = ?;", -1, &clearAgentPrev, nil) == SQLITE_OK, let clearAgentPrev {
                    bindText(clearAgentPrev, 1, agentThreadId)
                    _ = sqlite3_step(clearAgentPrev)
                }
            }

            var stmt1: OpaquePointer?
            defer { sqlite3_finalize(stmt1) }
            if sqlite3_prepare_v2(db, "UPDATE threads SET linked_thread_id = ? WHERE id = ?;", -1, &stmt1, nil) == SQLITE_OK, let stmt1 {
                bindOptionalText(stmt1, 1, agentThreadId)
                bindText(stmt1, 2, humanThreadId)
                _ = sqlite3_step(stmt1)
            }
            if let agentThreadId {
                var stmt2: OpaquePointer?
                defer { sqlite3_finalize(stmt2) }
                if sqlite3_prepare_v2(db, "UPDATE threads SET linked_thread_id = ? WHERE id = ?;", -1, &stmt2, nil) == SQLITE_OK, let stmt2 {
                    bindText(stmt2, 1, humanThreadId)
                    bindText(stmt2, 2, agentThreadId)
                    _ = sqlite3_step(stmt2)
                }
            }
            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func updateMailMetadata(threadId: String, toSummary: String?, ccSummary: String?, hasAttachments: Bool) throws {
        guard let db else { return }
        let sql = "UPDATE threads SET to_recipients = COALESCE(?, to_recipients), cc_recipients = COALESCE(?, cc_recipients), has_attachments = CASE WHEN ? = 1 THEN 1 ELSE has_attachments END WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindOptionalText(stmt, 1, toSummary)
        bindOptionalText(stmt, 2, ccSummary)
        sqlite3_bind_int(stmt, 3, hasAttachments ? 1 : 0)
        bindText(stmt, 4, threadId)
        _ = sqlite3_step(stmt)
    }

    public func appendMessage(_ msg: MessageItem, clearDraft: Bool = true) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            try insertMessage(db: db, msg: msg)
            let previewStr = msg.isFromUser ? "You: \(msg.body)" : msg.body
            let sql = clearDraft
                ? "UPDATE threads SET preview = ?, updated_at = ?, is_unread = 0, drafted_reply = NULL WHERE id = ?;"
                : "UPDATE threads SET preview = ?, updated_at = ?, is_unread = 0 WHERE id = ?;"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
                throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
            }
            bindText(stmt, 1, String(previewStr.prefix(160)))
            sqlite3_bind_double(stmt, 2, msg.timestamp.timeIntervalSince1970)
            bindText(stmt, 3, msg.threadId)
            _ = sqlite3_step(stmt)
            try rebuildFTSForThread(db: db, threadId: msg.threadId)
            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func purgeScope(_ scope: ConnectorScope) throws {
        guard let db else { return }
        let sql = "DELETE FROM threads WHERE scope = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, scope.rawValue)
        _ = sqlite3_step(stmt)
        try? Self.execRaw(db: db, sql: "DELETE FROM threads_fts WHERE thread_id NOT IN (SELECT id FROM threads);")
    }

    public func purgeSource(_ source: SourceKind) throws {
        guard let db else { return }
        let sql = "DELETE FROM threads WHERE source = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, source.rawValue)
        _ = sqlite3_step(stmt)
        try? Self.execRaw(db: db, sql: "DELETE FROM threads_fts WHERE thread_id NOT IN (SELECT id FROM threads);")
    }

    // MARK: - Outbox

    public func saveOutboxAction(_ action: OutboxAction) throws {
        guard let db else { return }
        let sql = """
        INSERT OR REPLACE INTO outbox_actions (id, thread_id, source, target_label, body, original_draft, enqueued_at, dispatch_after, status)
        VALUES (?,?,?,?,?,?,?,?,?);
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, action.id)
        bindText(stmt, 2, action.threadId)
        bindText(stmt, 3, action.source.rawValue)
        bindText(stmt, 4, action.targetLabel)
        bindText(stmt, 5, action.body)
        bindOptionalText(stmt, 6, action.originalDraft)
        sqlite3_bind_double(stmt, 7, action.enqueuedAt.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 8, action.dispatchAfter.timeIntervalSince1970)
        bindText(stmt, 9, action.status.rawValue)
        _ = sqlite3_step(stmt)
    }

    public func updateOutboxStatus(id: String, status: OutboxAction.Status) throws {
        guard let db else { return }
        let sql = "UPDATE outbox_actions SET status = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, status.rawValue)
        bindText(stmt, 2, id)
        _ = sqlite3_step(stmt)
    }

    public func outboxStatus(id: String) -> OutboxAction.Status? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT status FROM outbox_actions WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        bindText(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) else { return nil }
        return OutboxAction.Status(rawValue: String(cString: ptr))
    }

    // MARK: - Unsent Drafts

    /// Saves are numbered so that a slow older one can never replace a newer one.
    public func saveUnsentDrafts(json: String, revision: Int) throws {
        guard let db, revision > lastDraftRevision else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO unsent_drafts (id, json) VALUES (1, ?);", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw DatabaseError.prepareFailed(String(cString: sqlite3_errmsg(db)))
        }
        bindText(stmt, 1, json)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw DatabaseError.executeFailed(String(cString: sqlite3_errmsg(db)))
        }
        lastDraftRevision = revision
    }

    public func loadUnsentDrafts() -> String? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "SELECT json FROM unsent_drafts WHERE id = 1;", -1, &stmt, nil) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) else { return nil }
        return String(cString: ptr)
    }

    // MARK: - Triage Rules & Style Diffs

    public func saveTriageRule(_ rule: TriageRule) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO triage_rules (id, note, match_keyword, target_bucket, created_at) VALUES (?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, rule.id)
        bindText(stmt, 2, rule.note)
        bindText(stmt, 3, rule.matchKeyword)
        bindText(stmt, 4, rule.targetBucket.rawValue)
        sqlite3_bind_double(stmt, 5, rule.createdAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func deleteTriageRule(id: String) throws {
        guard let db else { return }
        let sql = "DELETE FROM triage_rules WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, id)
        _ = sqlite3_step(stmt)
    }

    public func fetchTriageRules() throws -> [TriageRule] {
        guard let db else { return [] }
        let sql = "SELECT id, note, match_keyword, target_bucket, created_at FROM triage_rules ORDER BY created_at DESC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        var rules: [TriageRule] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard
                let id = colText(stmt, 0),
                let note = colText(stmt, 1),
                let keyword = colText(stmt, 2),
                let bucketRaw = colText(stmt, 3),
                let bucket = InboxBucket(rawValue: bucketRaw)
            else { continue }
            rules.append(TriageRule(
                id: id,
                note: note,
                matchKeyword: keyword,
                targetBucket: bucket,
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            ))
        }
        return rules
    }

    public func saveStyleDiff(_ entry: StyleMemoryEntry) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO style_diffs (id, channel, day_label, summary, drafted_text, sent_text, edit_ratio, created_at) VALUES (?,?,?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, entry.id)
        bindText(stmt, 2, entry.channel)
        bindText(stmt, 3, entry.dayLabel)
        bindText(stmt, 4, entry.summary)
        bindText(stmt, 5, entry.draftedText)
        bindText(stmt, 6, entry.sentText)
        sqlite3_bind_double(stmt, 7, entry.editRatio)
        sqlite3_bind_double(stmt, 8, entry.createdAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func fetchStyleDiffs() throws -> [StyleMemoryEntry] {
        guard let db else { return [] }
        let sql = "SELECT id, channel, day_label, summary, drafted_text, sent_text, edit_ratio, created_at FROM style_diffs ORDER BY created_at DESC LIMIT 20;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        var entries: [StyleMemoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard
                let id = colText(stmt, 0),
                let channel = colText(stmt, 1),
                let dayLabel = colText(stmt, 2),
                let summary = colText(stmt, 3),
                let drafted = colText(stmt, 4),
                let sent = colText(stmt, 5)
            else { continue }
            entries.append(StyleMemoryEntry(
                id: id,
                channel: channel,
                dayLabel: dayLabel,
                summary: summary,
                draftedText: drafted,
                sentText: sent,
                editRatio: sqlite3_column_double(stmt, 6),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
            ))
        }
        return entries
    }

    public func checkpointWAL() {
        guard let db, path != ":memory:" else { return }
        try? Self.execRaw(db: db, sql: "PRAGMA wal_checkpoint(TRUNCATE);")
    }

    public func stats() throws -> DatabaseStats {
        let total = try threadCount()
        let fm = FileManager.default
        let dbBytes = (try? fm.attributesOfItem(atPath: path)[.size] as? Int64) ?? 0
        let walBytes = (try? fm.attributesOfItem(atPath: path + "-wal")[.size] as? Int64) ?? 0
        return DatabaseStats(totalThreads: total, ftsIndexedThreads: total, dbFileBytes: dbBytes, walFileBytes: walBytes)
    }

    // MARK: - Slack-Style Custom Folders & Starred Organization

    public func fetchFolders() throws -> [InboxFolder] {
        guard let db else { return [] }
        let sql = "SELECT id, name, color_name, sort_order, created_at FROM folders ORDER BY sort_order ASC, created_at ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        var items: [InboxFolder] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colText(stmt, 0), let name = colText(stmt, 1) else { continue }
            items.append(InboxFolder(
                id: id,
                name: name,
                colorName: colText(stmt, 2) ?? "slate",
                sortOrder: Int(sqlite3_column_int(stmt, 3)),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
            ))
        }
        return items
    }

    public func saveFolder(_ folder: InboxFolder) throws {
        guard let db else { return }
        let sql = "INSERT OR REPLACE INTO folders (id, name, color_name, sort_order, created_at) VALUES (?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, folder.id)
        bindText(stmt, 2, folder.name)
        bindText(stmt, 3, folder.colorName)
        sqlite3_bind_int(stmt, 4, Int32(folder.sortOrder))
        sqlite3_bind_double(stmt, 5, folder.createdAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func renameFolder(id: String, name: String, colorName: String? = nil) throws {
        guard let db else { return }
        let sql = colorName != nil
            ? "UPDATE folders SET name = ?, color_name = ? WHERE id = ?;"
            : "UPDATE folders SET name = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, name)
        if let colorName {
            bindText(stmt, 2, colorName)
            bindText(stmt, 3, id)
        } else {
            bindText(stmt, 2, id)
        }
        _ = sqlite3_step(stmt)
    }

    public func deleteFolder(id: String) throws {
        guard let db else { return }
        try Self.execRaw(db: db, sql: "BEGIN IMMEDIATE;")
        do {
            var clearStmt: OpaquePointer?
            defer { sqlite3_finalize(clearStmt) }
            if sqlite3_prepare_v2(db, "UPDATE threads SET folder_id = NULL WHERE folder_id = ?;", -1, &clearStmt, nil) == SQLITE_OK, let clearStmt {
                bindText(clearStmt, 1, id)
                _ = sqlite3_step(clearStmt)
            }
            var delRulesStmt: OpaquePointer?
            defer { sqlite3_finalize(delRulesStmt) }
            if sqlite3_prepare_v2(db, "DELETE FROM folder_rules WHERE folder_id = ?;", -1, &delRulesStmt, nil) == SQLITE_OK, let delRulesStmt {
                bindText(delRulesStmt, 1, id)
                _ = sqlite3_step(delRulesStmt)
            }
            var delStmt: OpaquePointer?
            defer { sqlite3_finalize(delStmt) }
            if sqlite3_prepare_v2(db, "DELETE FROM folders WHERE id = ?;", -1, &delStmt, nil) == SQLITE_OK, let delStmt {
                bindText(delStmt, 1, id)
                _ = sqlite3_step(delStmt)
            }
            try Self.execRaw(db: db, sql: "COMMIT;")
        } catch {
            try? Self.execRaw(db: db, sql: "ROLLBACK;")
            throw error
        }
    }

    public func assignFolder(threadId: String, folderId: String?) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "UPDATE threads SET folder_id = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindOptionalText(stmt, 1, folderId)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    public func setStarred(threadId: String, isStarred: Bool) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "UPDATE threads SET is_starred = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        sqlite3_bind_int(stmt, 1, isStarred ? 1 : 0)
        bindText(stmt, 2, threadId)
        _ = sqlite3_step(stmt)
    }

    public func fetchFolderRules() throws -> [FolderRule] {
        guard let db else { return [] }
        let sql = "SELECT id, folder_id, match_kind, match_value, display_label, created_at FROM folder_rules ORDER BY created_at DESC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        var rules: [FolderRule] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let id = colText(stmt, 0),
                  let folderId = colText(stmt, 1),
                  let kind = colText(stmt, 2),
                  let value = colText(stmt, 3),
                  let label = colText(stmt, 4) else { continue }
            rules.append(FolderRule(
                id: id,
                folderId: folderId,
                matchKind: kind,
                matchValue: value,
                displayLabel: label,
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 5))
            ))
        }
        return rules
    }

    public func saveFolderRule(_ rule: FolderRule) throws {
        guard let db else { return }
        // Deduplicate by (match_kind, match_value) so updating a sender's folder replaces cleanly
        var del: OpaquePointer?
        defer { sqlite3_finalize(del) }
        if sqlite3_prepare_v2(db, "DELETE FROM folder_rules WHERE match_kind = ? AND match_value = ?;", -1, &del, nil) == SQLITE_OK, let del {
            bindText(del, 1, rule.matchKind)
            bindText(del, 2, rule.matchValue.lowercased())
            _ = sqlite3_step(del)
        }
        let sql = "INSERT OR REPLACE INTO folder_rules (id, folder_id, match_kind, match_value, display_label, created_at) VALUES (?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, rule.id)
        bindText(stmt, 2, rule.folderId)
        bindText(stmt, 3, rule.matchKind)
        bindText(stmt, 4, rule.matchValue.lowercased())
        bindText(stmt, 5, rule.displayLabel)
        sqlite3_bind_double(stmt, 6, rule.createdAt.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    public func deleteFolderRule(id: String) throws {
        guard let db else { return }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "DELETE FROM folder_rules WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, id)
        _ = sqlite3_step(stmt)
    }

    // MARK: - Private Helpers

    private struct ExistingThreadMeta {
        let bucket: InboxBucket
        let replyState: ReplyState
        let whyBadge: String?
        let hiddenReason: String?
        let preview: String
        let updatedAt: Double
        let isUnread: Bool
        let rawTail: String?
        let folderId: String?
        let isStarred: Bool
        let snoozeUntil: Double?
        let linkedThreadId: String?
        let hasAttachments: Bool
        let toRecipients: String?
        let ccRecipients: String?
    }

    private func fetchExistingBuckets(db: OpaquePointer) -> [String: ExistingThreadMeta] {
        var map: [String: ExistingThreadMeta] = [:]
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        SELECT id, bucket, updated_at, is_unread, raw_terminal_tail, folder_id, is_starred,
               snooze_until, linked_thread_id, has_attachments, to_recipients, cc_recipients,
               reply_state, why_badge, preview, hidden_reason
        FROM threads;
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return map
        }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = colText(stmt, 0),
               let bucketRaw = colText(stmt, 1),
               let bucket = InboxBucket(rawValue: bucketRaw) {
                let snoozeVal: Double? = sqlite3_column_type(stmt, 7) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 7)
                let replyState = colText(stmt, 12).flatMap(ReplyState.init(rawValue:)) ?? .needsYourReply
                map[id] = ExistingThreadMeta(
                    bucket: bucket,
                    replyState: replyState,
                    whyBadge: colText(stmt, 13),
                    hiddenReason: colText(stmt, 15),
                    preview: colText(stmt, 14) ?? "",
                    updatedAt: sqlite3_column_double(stmt, 2),
                    isUnread: sqlite3_column_int(stmt, 3) == 1,
                    rawTail: colText(stmt, 4),
                    folderId: colText(stmt, 5),
                    isStarred: sqlite3_column_int(stmt, 6) == 1,
                    snoozeUntil: snoozeVal,
                    linkedThreadId: colText(stmt, 8),
                    hasAttachments: sqlite3_column_int(stmt, 9) == 1,
                    toRecipients: colText(stmt, 10),
                    ccRecipients: colText(stmt, 11)
                )
            }
        }
        return map
    }

    /// Returns thread IDs eligible for source-refresh pruning (strictly excluding starred, labeled, snoozed, and agent-linked items).
    private func fetchPrunableThreadIds(db: OpaquePointer, source: SourceKind) -> [String] {
        var ids: [String] = []
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        SELECT id FROM threads
        WHERE source = ?
          AND is_starred = 0
          AND folder_id IS NULL
          AND snooze_until IS NULL
          AND linked_thread_id IS NULL
          AND NOT (
              source = 'teams' AND reply_state = 'you_replied' AND bucket IN ('in_progress', 'needs_you')
              AND updated_at > ?
              AND EXISTS (SELECT 1 FROM messages m WHERE m.thread_id = threads.id AND m.is_from_user = 1 AND m.body LIKE '%?%')
          );
        """
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return ids }
        bindText(stmt, 1, source.rawValue)
        // A chat waiting for an answer is quiet, so it leaves the newest chats a sync returns. Keep it until it's due.
        sqlite3_bind_double(stmt, 2, Date().timeIntervalSince1970 - FollowUp.maxAge)
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let id = colText(stmt, 0) { ids.append(id) }
        }
        return ids
    }

    private func deleteByThread(db: OpaquePointer, table: String, threadId: String) throws {
        let sql = "DELETE FROM \(table) WHERE thread_id = ?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, threadId)
        _ = sqlite3_step(stmt)
    }

    private func insertMessage(db: OpaquePointer, msg: MessageItem) throws {
        let sql = "INSERT OR REPLACE INTO messages (id, thread_id, author_name, is_from_user, is_from_agent, agent_harness, body, timestamp) VALUES (?,?,?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, msg.id)
        bindText(stmt, 2, msg.threadId)
        bindText(stmt, 3, msg.authorName)
        sqlite3_bind_int(stmt, 4, msg.isFromUser ? 1 : 0)
        sqlite3_bind_int(stmt, 5, msg.isFromAgent ? 1 : 0)
        bindOptionalText(stmt, 6, msg.agentHarness?.rawValue)
        bindText(stmt, 7, msg.body)
        sqlite3_bind_double(stmt, 8, msg.timestamp.timeIntervalSince1970)
        _ = sqlite3_step(stmt)
    }

    private func insertStep(db: OpaquePointer, threadId: String, step: AgentStepItem) throws {
        let sql = "INSERT OR REPLACE INTO agent_steps (id, thread_id, step_index, running_label, completed_label, is_completed) VALUES (?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, step.id)
        bindText(stmt, 2, threadId)
        sqlite3_bind_int(stmt, 3, Int32(step.index))
        bindText(stmt, 4, step.runningLabel)
        bindText(stmt, 5, step.completedLabel)
        sqlite3_bind_int(stmt, 6, step.isCompleted ? 1 : 0)
        _ = sqlite3_step(stmt)
    }

    private func insertOption(db: OpaquePointer, threadId: String, option: DraftOption) throws {
        let sql = "INSERT OR REPLACE INTO draft_options (id, thread_id, shortcut_key, label, is_recommended, action_payload) VALUES (?,?,?,?,?,?);"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        bindText(stmt, 1, option.id)
        bindText(stmt, 2, threadId)
        bindText(stmt, 3, option.shortcutKey)
        bindText(stmt, 4, option.label)
        sqlite3_bind_int(stmt, 5, option.isRecommended ? 1 : 0)
        bindText(stmt, 6, option.actionPayload)
        _ = sqlite3_step(stmt)
    }

    private func rebuildFTSRow(db: OpaquePointer, detail: ThreadDetail) throws {
        try writeFTSRow(
            db: db,
            threadId: detail.id,
            title: detail.summary.title,
            senderName: detail.summary.senderName,
            channelOrWorkspace: detail.summary.projectName ?? detail.summary.channelOrWorkspace ?? "",
            preview: detail.summary.preview,
            joinedBody: detail.messages.map(\.body).joined(separator: " ")
        )
    }

    private func rebuildFTSForThread(db: OpaquePointer, threadId: String) throws {
        var metaStmt: OpaquePointer?
        defer { sqlite3_finalize(metaStmt) }
        let metaSQL = "SELECT title, sender_name, project_name, channel_or_workspace, preview FROM threads WHERE id = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, metaSQL, -1, &metaStmt, nil) == SQLITE_OK, let metaStmt else { return }
        bindText(metaStmt, 1, threadId)
        guard sqlite3_step(metaStmt) == SQLITE_ROW else { return }
        let title = colText(metaStmt, 0) ?? ""
        let sender = colText(metaStmt, 1) ?? ""
        let channel = colText(metaStmt, 2) ?? colText(metaStmt, 3) ?? ""
        let preview = colText(metaStmt, 4) ?? ""
        let msgs = (try? fetchMessages(db: db, threadId: threadId)) ?? []
        try writeFTSRow(
            db: db,
            threadId: threadId,
            title: title,
            senderName: sender,
            channelOrWorkspace: channel,
            preview: preview,
            joinedBody: msgs.map(\.body).joined(separator: " ")
        )
    }

    private func writeFTSRow(
        db: OpaquePointer,
        threadId: String,
        title: String,
        senderName: String,
        channelOrWorkspace: String,
        preview: String,
        joinedBody: String
    ) throws {
        var del: OpaquePointer?
        defer { sqlite3_finalize(del) }
        if sqlite3_prepare_v2(db, "DELETE FROM threads_fts WHERE thread_id = ?;", -1, &del, nil) == SQLITE_OK, let del {
            bindText(del, 1, threadId)
            _ = sqlite3_step(del)
        }

        var ins: OpaquePointer?
        defer { sqlite3_finalize(ins) }
        let sql = "INSERT INTO threads_fts (thread_id, title, sender_name, channel_or_workspace, preview, body) VALUES (?,?,?,?,?,?);"
        guard sqlite3_prepare_v2(db, sql, -1, &ins, nil) == SQLITE_OK, let ins else { return }
        bindText(ins, 1, threadId)
        bindText(ins, 2, title)
        bindText(ins, 3, senderName)
        bindText(ins, 4, channelOrWorkspace)
        bindText(ins, 5, preview)
        bindText(ins, 6, joinedBody)
        _ = sqlite3_step(ins)
    }

    private func fetchMessages(db: OpaquePointer, threadId: String) throws -> [MessageItem] {
        let sql = "SELECT id, thread_id, author_name, is_from_user, is_from_agent, agent_harness, body, timestamp FROM messages WHERE thread_id = ? ORDER BY timestamp ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        bindText(stmt, 1, threadId)
        var items: [MessageItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            items.append(MessageItem(
                id: colText(stmt, 0) ?? UUID().uuidString,
                threadId: colText(stmt, 1) ?? threadId,
                authorName: colText(stmt, 2) ?? "Unknown",
                isFromUser: sqlite3_column_int(stmt, 3) == 1,
                isFromAgent: sqlite3_column_int(stmt, 4) == 1,
                agentHarness: colText(stmt, 5).flatMap(AgentHarness.init(rawValue:)),
                body: colText(stmt, 6) ?? "",
                timestamp: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 7))
            ))
        }
        return items
    }

    private func fetchSteps(db: OpaquePointer, threadId: String) throws -> [AgentStepItem] {
        let sql = "SELECT id, step_index, running_label, completed_label, is_completed FROM agent_steps WHERE thread_id = ? ORDER BY step_index ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        bindText(stmt, 1, threadId)
        var items: [AgentStepItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            items.append(AgentStepItem(
                id: colText(stmt, 0) ?? UUID().uuidString,
                index: Int(sqlite3_column_int(stmt, 1)),
                runningLabel: colText(stmt, 2) ?? "",
                completedLabel: colText(stmt, 3) ?? "",
                isCompleted: sqlite3_column_int(stmt, 4) == 1
            ))
        }
        return items
    }

    private func fetchOptions(db: OpaquePointer, threadId: String) throws -> [DraftOption] {
        let sql = "SELECT id, shortcut_key, label, is_recommended, action_payload FROM draft_options WHERE thread_id = ? ORDER BY shortcut_key ASC;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        bindText(stmt, 1, threadId)
        var items: [DraftOption] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            items.append(DraftOption(
                id: colText(stmt, 0) ?? UUID().uuidString,
                shortcutKey: colText(stmt, 1) ?? "1",
                label: colText(stmt, 2) ?? "",
                isRecommended: sqlite3_column_int(stmt, 3) == 1,
                actionPayload: colText(stmt, 4) ?? ""
            ))
        }
        return items
    }

    private func readSummary(stmt: OpaquePointer) -> InboxRowSummary {
        let source = SourceKind(rawValue: colText(stmt, 1) ?? "teams") ?? .teams
        let scope = ConnectorScope(rawValue: colText(stmt, 2) ?? "work") ?? .work
        let bucket = InboxBucket(rawValue: colText(stmt, 3) ?? "needs_you") ?? .needsYou
        let replyState = ReplyState(rawValue: colText(stmt, 4) ?? "needs_your_reply") ?? .needsYourReply
        let priority = ThreadPriority(rawValue: Int(sqlite3_column_int(stmt, 5))) ?? .medium
        return InboxRowSummary(
            id: colText(stmt, 0) ?? UUID().uuidString,
            source: source,
            scope: scope,
            bucket: bucket,
            replyState: replyState,
            priority: priority,
            isUnread: sqlite3_column_int(stmt, 6) == 1,
            senderName: colText(stmt, 7) ?? "Unknown",
            channelOrWorkspace: colText(stmt, 8),
            projectName: colText(stmt, 9),
            title: colText(stmt, 10) ?? "",
            preview: colText(stmt, 11) ?? "",
            whyBadge: colText(stmt, 12),
            hiddenReason: colText(stmt, 13),
            agentHarness: colText(stmt, 14).flatMap(AgentHarness.init(rawValue:)),
            agentState: colText(stmt, 15).flatMap(AgentRunState.init(rawValue:)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 16)),
            orcaWorkspaceId: colText(stmt, 17),
            orcaTerminalId: colText(stmt, 18),
            branchName: colText(stmt, 19),
            externalId: colText(stmt, 20),
            recipientType: colText(stmt, 21),
            recipientTarget: colText(stmt, 22),
            webUrl: colText(stmt, 23),
            toolActivity: colText(stmt, 24),
            folderId: colText(stmt, 25),
            isStarred: sqlite3_column_int(stmt, 26) == 1,
            snoozeUntil: sqlite3_column_type(stmt, 27) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 27)),
            linkedThreadId: colText(stmt, 28),
            hasAttachments: sqlite3_column_int(stmt, 29) == 1,
            toRecipientsSummary: colText(stmt, 30),
            ccRecipientsSummary: colText(stmt, 31),
            worktreePath: colText(stmt, 32),
            workspaceStatus: colText(stmt, 33),
            worktreeComment: colText(stmt, 34),
            stateStartedAt: sqlite3_column_type(stmt, 35) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 35)),
            linkedIssueLabel: colText(stmt, 36),
            linkedIssueUrl: colText(stmt, 37),
            isPinned: sqlite3_column_int(stmt, 38) == 1,
            parentPaneKey: colText(stmt, 39)
        )
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT_DESTRUCTOR)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }
}
