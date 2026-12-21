import Foundation

/// Strict URL validator preventing untrusted emails, chats, or invites from launching local schemes (`file://`, `smb://`, `ssh://`, etc.).
public enum SafeURL {
    public static func httpURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    public static func isAllowedProseLink(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "http" || scheme == "https" {
            return !(url.host ?? "").isEmpty
        }
        if scheme == "mailto" {
            return !url.absoluteString.dropFirst("mailto:".count).isEmpty
        }
        return false
    }
}

public enum ConnectorScope: String, Codable, CaseIterable, Sendable {
    case work
    case personal

    public var label: String {
        switch self {
        case .work: "Work"
        case .personal: "Personal"
        }
    }
}

public enum SourceKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case orca
    case teams
    case outlook
    case whatsapp
    case gmail

    public var id: String { rawValue }

    public var scope: ConnectorScope {
        switch self {
        case .orca, .teams, .outlook: .work
        case .whatsapp, .gmail: .personal
        }
    }

    public var displayName: String {
        switch self {
        case .orca: "Agents"
        case .teams: "Teams"
        case .outlook: "Outlook"
        case .whatsapp: "WhatsApp"
        case .gmail: "Gmail"
        }
    }

    public var fullConnectorName: String {
        switch self {
        case .orca: "Orca Live Agents"
        case .teams: "Microsoft Teams"
        case .outlook: "Microsoft Outlook"
        case .whatsapp: "Personal WhatsApp"
        case .gmail: "Personal Gmail"
        }
    }

    public var isCoreWork: Bool { scope == .work }
}

public enum AgentHarness: String, Codable, CaseIterable, Sendable {
    case antigravity
    case claude
    case codex
    case opencode
    case custom

    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .custom: "Agent"
        }
    }

    public var defaultModel: String {
        switch self {
        case .antigravity: "Antigravity"
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .custom: "Agent"
        }
    }

    public static func fromOrcaAgentType(_ raw: String?) -> AgentHarness {
        switch raw?.lowercased() {
        case "antigravity", "agy", "gemini": .antigravity
        case "claude", "claude-code": .claude
        case "codex", "openai": .codex
        case "opencode": .opencode
        default: .custom
        }
    }
}

/// Exact triage buckets reflecting real reply workflow.
public enum InboxBucket: String, Codable, CaseIterable, Identifiable, Sendable {
    case needsYou = "needs_you"
    case inProgress = "in_progress"
    case closed = "closed"
    case hidden = "hidden"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .needsYou: "Needs reply"
        case .inProgress: "Waiting"
        case .closed: "Done"
        case .hidden: "Muted"
        }
    }
}

/// Explicit turn/reply tracking across Teams, Outlook, and Orca agents.
public enum ReplyState: String, Codable, CaseIterable, Sendable {
    case needsYourReply = "needs_your_reply"
    case youReplied = "you_replied"
    case working = "working"
    case automated = "automated"
    case none = "none"

    public var shortLabel: String {
        switch self {
        case .needsYourReply: "Needs reply"
        case .youReplied: "You replied"
        case .working: "Working"
        case .automated: "Automated"
        case .none: ""
        }
    }
}

public enum ThreadPriority: Int, Codable, CaseIterable, Comparable, Sendable {
    case low = 1
    case medium = 2
    case high = 3
    case urgent = 4

    public static func < (lhs: ThreadPriority, rhs: ThreadPriority) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var label: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        case .urgent: "Urgent"
        }
    }
}

public enum AgentRunState: String, Codable, CaseIterable, Sendable {
    case waiting
    case working
    case blocked
    case later
    case queued
    case done

    public var label: String {
        switch self {
        case .waiting: "Needs reply"
        case .working: "Working"
        case .blocked: "Needs approval"
        case .later: "Later"
        case .queued: "Idle"
        case .done: "Idle"
        }
    }
}

public enum OrcaViewMode: String, Codable, CaseIterable, Sendable {
    case agentChats = "agent_chats"
    case unifiedFlow = "unified_flow"

    public var label: String {
        switch self {
        case .agentChats: "By Project"
        case .unifiedFlow: "Unified Flow"
        }
    }
}

public enum InboxGroupingMode: String, Codable, CaseIterable, Sendable {
    case bySource = "by_source"
    case chronological = "chronological"

    public var label: String {
        switch self {
        case .bySource: "By Source"
        case .chronological: "Timeline"
        }
    }
}

public enum SidebarDestination: String, Codable, CaseIterable, Identifiable, Sendable {
    case inbox
    case teams
    case outlook
    case agents
    case connections
    case settings

    public var id: String { rawValue }
}

/// Gmail-style auto-remember rule that automatically files future threads from a sender, channel, domain, or Orca project.
public struct FolderRule: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let folderId: String
    public let matchKind: String   // "sender", "channel", "project", "domain"
    public let matchValue: String
    public let displayLabel: String
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        folderId: String,
        matchKind: String,
        matchValue: String,
        displayLabel: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.folderId = folderId
        self.matchKind = matchKind
        self.matchValue = matchValue
        self.displayLabel = displayLabel
        self.createdAt = createdAt
    }
}

/// Slack-style custom inbox folder for organizing Teams, Outlook, and Orca conversations.
public struct InboxFolder: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String
    public var name: String
    public var colorName: String
    public var sortOrder: Int
    public let createdAt: Date

    public static let paletteNames: [String] = ["slate", "orange", "blue", "green", "purple", "amber"]

    public init(
        id: String = UUID().uuidString,
        name: String,
        colorName: String = "slate",
        sortOrder: Int = 0,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.colorName = colorName
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

/// Exact Orca project grouping model from `orca repo list --json`.
public struct OrcaProjectGroup: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let addedAt: Date

    public init(id: String, name: String, path: String, addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.path = path
        self.addedAt = addedAt
    }
}

/// Lightweight list row model (~350 bytes) — never holds full HTML or attachment payloads.
public struct InboxRowSummary: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let source: SourceKind
    public let scope: ConnectorScope
    public var bucket: InboxBucket
    public var replyState: ReplyState
    public var priority: ThreadPriority
    public var isUnread: Bool
    public let senderName: String
    public let channelOrWorkspace: String?
    public let projectName: String?
    public let title: String
    public var preview: String
    public var whyBadge: String?
    public var hiddenReason: String?
    public let agentHarness: AgentHarness?
    public var agentState: AgentRunState?
    public var updatedAt: Date
    public let orcaWorkspaceId: String?
    public let orcaTerminalId: String?
    public let branchName: String?
    public let externalId: String?
    public let recipientType: String?
    public let recipientTarget: String?
    public let webUrl: String?
    public let toolActivity: String?
    public var folderId: String?
    public var isStarred: Bool
    public var snoozeUntil: Date?
    public var linkedThreadId: String?
    public var hasAttachments: Bool
    public var toRecipientsSummary: String?
    public var ccRecipientsSummary: String?
    // Rich Orca ADE telemetry (synced from `orca worktree ps --json`)
    public var worktreePath: String?
    public var workspaceStatus: String?
    public var worktreeComment: String?
    public var stateStartedAt: Date?
    public var linkedIssueLabel: String?
    public var linkedIssueUrl: String?
    public var isPinned: Bool
    public var parentPaneKey: String?

    public init(
        id: String,
        source: SourceKind,
        scope: ConnectorScope,
        bucket: InboxBucket,
        replyState: ReplyState = .needsYourReply,
        priority: ThreadPriority,
        isUnread: Bool,
        senderName: String,
        channelOrWorkspace: String? = nil,
        projectName: String? = nil,
        title: String,
        preview: String,
        whyBadge: String? = nil,
        hiddenReason: String? = nil,
        agentHarness: AgentHarness? = nil,
        agentState: AgentRunState? = nil,
        updatedAt: Date,
        orcaWorkspaceId: String? = nil,
        orcaTerminalId: String? = nil,
        branchName: String? = nil,
        externalId: String? = nil,
        recipientType: String? = nil,
        recipientTarget: String? = nil,
        webUrl: String? = nil,
        toolActivity: String? = nil,
        folderId: String? = nil,
        isStarred: Bool = false,
        snoozeUntil: Date? = nil,
        linkedThreadId: String? = nil,
        hasAttachments: Bool = false,
        toRecipientsSummary: String? = nil,
        ccRecipientsSummary: String? = nil,
        worktreePath: String? = nil,
        workspaceStatus: String? = nil,
        worktreeComment: String? = nil,
        stateStartedAt: Date? = nil,
        linkedIssueLabel: String? = nil,
        linkedIssueUrl: String? = nil,
        isPinned: Bool = false,
        parentPaneKey: String? = nil
    ) {
        self.id = id
        self.source = source
        self.scope = scope
        self.bucket = bucket
        self.replyState = replyState
        self.priority = priority
        self.isUnread = isUnread
        self.senderName = senderName
        self.channelOrWorkspace = channelOrWorkspace
        self.projectName = projectName
        self.title = title
        self.preview = preview
        self.whyBadge = whyBadge
        self.hiddenReason = hiddenReason
        self.agentHarness = agentHarness
        self.agentState = agentState
        self.updatedAt = updatedAt
        self.orcaWorkspaceId = orcaWorkspaceId
        self.orcaTerminalId = orcaTerminalId
        self.branchName = branchName
        self.externalId = externalId
        self.recipientType = recipientType
        self.recipientTarget = recipientTarget
        self.webUrl = webUrl
        self.toolActivity = toolActivity
        self.folderId = folderId
        self.isStarred = isStarred
        self.snoozeUntil = snoozeUntil
        self.linkedThreadId = linkedThreadId
        self.hasAttachments = hasAttachments
        self.toRecipientsSummary = toRecipientsSummary
        self.ccRecipientsSummary = ccRecipientsSummary
        self.worktreePath = worktreePath
        self.workspaceStatus = workspaceStatus
        self.worktreeComment = worktreeComment
        self.stateStartedAt = stateStartedAt
        self.linkedIssueLabel = linkedIssueLabel
        self.linkedIssueUrl = linkedIssueUrl
        self.isPinned = isPinned
        self.parentPaneKey = parentPaneKey
    }
}

/// Orca board status ids (`orca worktree set --workspace-status <id>`).
public enum OrcaWorkspaceStatus: String, CaseIterable, Identifiable, Sendable {
    case todo = "todo"
    case inProgress = "in-progress"
    case inReview = "in-review"
    case completed = "completed"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .todo: "Todo"
        case .inProgress: "In progress"
        case .inReview: "In review"
        case .completed: "Completed"
        }
    }

    public static func from(raw: String?) -> OrcaWorkspaceStatus? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !raw.isEmpty else {
            return nil
        }
        switch raw {
        case "todo", "planned", "backlog": return .todo
        case "in-progress", "in_progress", "active": return .inProgress
        case "in-review", "in_review", "review": return .inReview
        case "completed", "done", "closed": return .completed
        default: return nil
        }
    }
}

/// Supported coding agent CLIs for spawning fresh Orca worktree sessions (`orca worktree create --agent <id>`).
public enum OrcaSpawnAgentChoice: String, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case gemini
    case grok

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .claude: "Claude Code"
        case .codex: "Codex"
        case .gemini: "Gemini CLI"
        case .grok: "Grok"
        }
    }
}

/// Single changed file in an Orca agent's git worktree (bounded preview — zero unbounded RAM).
public struct OrcaChangedFile: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let statusCode: String   // "M", "A", "D", "R", "?"
    public let additions: Int
    public let deletions: Int
    public let diffExcerpt: String

    public init(path: String, statusCode: String, additions: Int, deletions: Int, diffExcerpt: String) {
        self.path = path
        self.statusCode = statusCode
        self.additions = additions
        self.deletions = deletions
        self.diffExcerpt = diffExcerpt
    }

    public var fileName: String {
        (path as NSString).lastPathComponent
    }
}

/// On-demand git diff snapshot for an Orca worktree (loaded lazily only when the user views Diff).
public struct OrcaWorktreeDiffSnapshot: Equatable, Sendable {
    public let worktreePath: String
    public let branch: String?
    public let files: [OrcaChangedFile]
    public let totalAdditions: Int
    public let totalDeletions: Int
    public let truncatedFilesCount: Int
    public let loadedAt: Date
    public let errorMessage: String?

    public init(
        worktreePath: String,
        branch: String?,
        files: [OrcaChangedFile],
        totalAdditions: Int,
        totalDeletions: Int,
        truncatedFilesCount: Int = 0,
        loadedAt: Date = Date(),
        errorMessage: String? = nil
    ) {
        self.worktreePath = worktreePath
        self.branch = branch
        self.files = files
        self.totalAdditions = totalAdditions
        self.totalDeletions = totalDeletions
        self.truncatedFilesCount = truncatedFilesCount
        self.loadedAt = loadedAt
        self.errorMessage = errorMessage
    }

    public var isClean: Bool { files.isEmpty && errorMessage == nil }
}

/// Pending orchestration decision gate from `orca orchestration gate-list --json`.
public struct OrcaDecisionGate: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let prompt: String
    public let taskId: String?
    public let worktreeId: String?
    public let status: String

    public init(id: String, title: String, prompt: String, taskId: String? = nil, worktreeId: String? = nil, status: String = "pending") {
        self.id = id
        self.title = title
        self.prompt = prompt
        self.taskId = taskId
        self.worktreeId = worktreeId
        self.status = status
    }
}

/// Scheduled Orca automation summary from `orca automations list --json`.
public struct OrcaAutomationSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let schedule: String
    public let provider: String
    public let enabled: Bool
    public let lastRunStatus: String?

    public init(id: String, name: String, schedule: String, provider: String, enabled: Bool, lastRunStatus: String? = nil) {
        self.id = id
        self.name = name
        self.schedule = schedule
        self.provider = provider
        self.enabled = enabled
        self.lastRunStatus = lastRunStatus
    }
}

/// Discovered Microsoft Teams Channel that users can subscribe to inside Copycat.
public struct TeamsChannelDescriptor: Identifiable, Equatable, Hashable, Codable, Sendable {
    public let id: String        // "\(teamId)|\(channelId)"
    public let teamId: String
    public let teamName: String
    public let channelId: String
    public let displayName: String
    public let webUrl: String?

    public init(teamId: String, teamName: String, channelId: String, displayName: String, webUrl: String? = nil) {
        self.id = "\(teamId)|\(channelId)"
        self.teamId = teamId
        self.teamName = teamName
        self.channelId = channelId
        self.displayName = displayName
        self.webUrl = webUrl
    }
}

/// Lightweight upcoming calendar event powering Copycat's quiet "Up next" meeting strip.
public struct CalendarEventSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let subject: String
    public let startAt: Date
    public let endAt: Date
    public let joinUrl: String?
    public let location: String?
    public let organizerName: String?

    public init(
        id: String,
        subject: String,
        startAt: Date,
        endAt: Date,
        joinUrl: String? = nil,
        location: String? = nil,
        organizerName: String? = nil
    ) {
        self.id = id
        self.subject = subject
        self.startAt = startAt
        self.endAt = endAt
        self.joinUrl = joinUrl
        self.location = location
        self.organizerName = organizerName
    }
}

/// Lightweight Outlook mail attachment metadata (zero blob bytes in RAM).
public struct MailAttachmentSummary: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sizeBytes: Int
    public let contentType: String

    public init(id: String, name: String, sizeBytes: Int, contentType: String) {
        self.id = id
        self.name = name
        self.sizeBytes = sizeBytes
        self.contentType = contentType
    }

    public var formattedSize: String {
        if sizeBytes >= 1_048_576 {
            return String(format: "%.1f MB", Double(sizeBytes) / 1_048_576.0)
        }
        return "\(max(1, sizeBytes / 1024)) KB"
    }
}

/// Lightweight colleague contact for Quick Compose recipient autocomplete.
public struct ColleagueContact: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let email: String

    public init(name: String, email: String) {
        self.id = email.lowercased()
        self.name = name
        self.email = email
    }
}

/// Time-based Snooze presets with deterministic wake-up timestamps.
public enum SnoozePreset: String, CaseIterable, Identifiable, Sendable {
    case laterToday
    case tomorrowMorning
    case nextWeek

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .laterToday: "Later today"
        case .tomorrowMorning: "Tomorrow morning"
        case .nextWeek: "Next Monday"
        }
    }

    public var shortcutKey: String {
        switch self {
        case .laterToday: "1"
        case .tomorrowMorning: "2"
        case .nextWeek: "3"
        }
    }

    public func wakeDate(from now: Date = Date(), calendar: Calendar = .current) -> Date {
        switch self {
        case .laterToday:
            let inThreeHours = now.addingTimeInterval(3 * 3600)
            // Late in the evening, three hours from now is the middle of the night. Wait for morning instead.
            guard calendar.isDate(inThreeHours, inSameDayAs: now) else {
                return Self.tomorrowMorning.wakeDate(from: now, calendar: calendar)
            }
            return inThreeHours
        case .tomorrowMorning:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now.addingTimeInterval(86_400)
            return calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        case .nextWeek:
            var comps = DateComponents()
            comps.weekday = 2 // Monday
            comps.hour = 9
            comps.minute = 0
            // If it's already Monday (even before 9am), start searching from Tuesday so "Next Monday" never lands 1h from now.
            let searchAfter: Date = {
                if calendar.component(.weekday, from: now) == 2,
                   let tomorrowStart = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
                    return tomorrowStart
                }
                return now
            }()
            return calendar.nextDate(after: searchAfter, matching: comps, matchingPolicy: .nextTime)
                ?? now.addingTimeInterval(7 * 86_400)
        }
    }

    public static func shortWakeLabel(for date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if date <= now { return "Waking…" }
        if calendar.isDate(date, inSameDayAs: now) {
            let mins = Int(date.timeIntervalSince(now) / 60)
            if mins < 60 { return "In \(max(1, mins))m" }
            let hrs = Int(round(Double(mins) / 60.0))
            return "In \(hrs)h"
        }
        let hour = calendar.component(.hour, from: date)
        let minute = calendar.component(.minute, from: date)
        let hour12 = hour % 12 == 0 ? 12 : hour % 12
        let time = (minute == 0 ? "\(hour12)" : String(format: "%d:%02d", hour12, minute)) + (hour < 12 ? "am" : "pm")
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return "Tomorrow \(time)"
        }
        let weekday = calendar.shortWeekdaySymbols[max(0, min(6, calendar.component(.weekday, from: date) - 1))]
        return "\(weekday) \(time)"
    }
}

/// Real Microsoft Outlook mail folder returned by `graphs__list_mail_folders`.
public struct OutlookMailFolder: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let unreadItemCount: Int
    public let totalItemCount: Int

    public init(id: String, displayName: String, unreadItemCount: Int = 0, totalItemCount: Int = 0) {
        self.id = id
        self.displayName = displayName
        self.unreadItemCount = unreadItemCount
        self.totalItemCount = totalItemCount
    }
}

public struct MessageItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let threadId: String
    public let authorName: String
    public let isFromUser: Bool
    public let isFromAgent: Bool
    public let agentHarness: AgentHarness?
    public let body: String
    public let timestamp: Date
    /// In-memory provenance flag (not persisted in SQLite): `true` ONLY when synthesized from a server-truncated chat preview.
    public let isPreviewTruncated: Bool

    public init(
        id: String,
        threadId: String,
        authorName: String,
        isFromUser: Bool,
        isFromAgent: Bool = false,
        agentHarness: AgentHarness? = nil,
        body: String,
        timestamp: Date,
        isPreviewTruncated: Bool = false
    ) {
        self.id = id
        self.threadId = threadId
        self.authorName = authorName
        self.isFromUser = isFromUser
        self.isFromAgent = isFromAgent
        self.agentHarness = agentHarness
        self.body = body
        self.timestamp = timestamp
        self.isPreviewTruncated = isPreviewTruncated
    }
}

public struct AgentStepItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let index: Int
    public let runningLabel: String
    public let completedLabel: String
    public var isCompleted: Bool

    public init(
        id: String = UUID().uuidString,
        index: Int,
        runningLabel: String,
        completedLabel: String,
        isCompleted: Bool
    ) {
        self.id = id
        self.index = index
        self.runningLabel = runningLabel
        self.completedLabel = completedLabel
        self.isCompleted = isCompleted
    }
}

public struct DraftOption: Identifiable, Equatable, Sendable {
    public let id: String
    public let shortcutKey: String
    public let label: String
    public let isRecommended: Bool
    public let actionPayload: String

    public init(
        id: String = UUID().uuidString,
        shortcutKey: String,
        label: String,
        isRecommended: Bool = false,
        actionPayload: String
    ) {
        self.id = id
        self.shortcutKey = shortcutKey
        self.label = label
        self.isRecommended = isRecommended
        self.actionPayload = actionPayload
    }
}

public struct ThreadDetail: Identifiable, Equatable, Sendable {
    public var summary: InboxRowSummary
    public let whereLabel: String
    public let statusCallout: String?
    public let agentAskTitle: String?
    public let agentAskBody: String?
    public let messages: [MessageItem]
    public let steps: [AgentStepItem]
    public let draftRecipientLabel: String?
    public let draftedReply: String?
    public let optionsPrompt: String?
    public let options: [DraftOption]
    public let rawTerminalTail: String?

    public var id: String { summary.id }

    public init(
        summary: InboxRowSummary,
        whereLabel: String,
        statusCallout: String? = nil,
        agentAskTitle: String? = nil,
        agentAskBody: String? = nil,
        messages: [MessageItem],
        steps: [AgentStepItem] = [],
        draftRecipientLabel: String? = nil,
        draftedReply: String? = nil,
        optionsPrompt: String? = nil,
        options: [DraftOption] = [],
        rawTerminalTail: String? = nil
    ) {
        self.summary = summary
        self.whereLabel = whereLabel
        self.statusCallout = statusCallout
        self.agentAskTitle = agentAskTitle
        self.agentAskBody = agentAskBody
        self.messages = messages
        self.steps = steps
        self.draftRecipientLabel = draftRecipientLabel
        self.draftedReply = draftedReply
        self.optionsPrompt = optionsPrompt
        self.options = options
        self.rawTerminalTail = rawTerminalTail
    }
}

public struct OutboxAction: Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case pendingGrace = "pending_grace"
        /// Delivery has begun. If the app dies here, the message may or may not have arrived.
        case sending = "sending"
        case dispatched = "dispatched"
        case cancelled = "cancelled"
        case failed = "failed"
    }

    public let id: String
    public let threadId: String
    public let source: SourceKind
    public let targetLabel: String
    public let body: String
    public let originalDraft: String?
    public let enqueuedAt: Date
    public let dispatchAfter: Date
    public var status: Status

    public init(
        id: String = UUID().uuidString,
        threadId: String,
        source: SourceKind,
        targetLabel: String,
        body: String,
        originalDraft: String? = nil,
        enqueuedAt: Date = Date(),
        dispatchAfter: Date = Date().addingTimeInterval(5),
        status: Status = .pendingGrace
    ) {
        self.id = id
        self.threadId = threadId
        self.source = source
        self.targetLabel = targetLabel
        self.body = body
        self.originalDraft = originalDraft
        self.enqueuedAt = enqueuedAt
        self.dispatchAfter = dispatchAfter
        self.status = status
    }
}

public struct TriageRule: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let note: String
    public let matchKeyword: String
    public let targetBucket: InboxBucket
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        note: String,
        matchKeyword: String,
        targetBucket: InboxBucket,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.note = note
        self.matchKeyword = matchKeyword
        self.targetBucket = targetBucket
        self.createdAt = createdAt
    }
}

public struct StyleMemoryEntry: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let channel: String
    public let dayLabel: String
    public let summary: String
    public let draftedText: String
    public let sentText: String
    public let editRatio: Double
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        channel: String,
        dayLabel: String,
        summary: String,
        draftedText: String,
        sentText: String,
        editRatio: Double,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.channel = channel
        self.dayLabel = dayLabel
        self.summary = summary
        self.draftedText = draftedText
        self.sentText = sentText
        self.editRatio = editRatio
        self.createdAt = createdAt
    }
}

public struct ConnectorHealth: Identifiable, Equatable, Sendable {
    public enum State: String, Codable, Sendable {
        case live
        case syncing
        case stale
        case disconnected
    }

    public let source: SourceKind
    public var enabled: Bool
    public var state: State
    public var subtitle: String
    public var lastSyncedAt: Date?
    public var itemCount: Int

    public var id: SourceKind { source }

    public init(
        source: SourceKind,
        enabled: Bool,
        state: State,
        subtitle: String,
        lastSyncedAt: Date? = nil,
        itemCount: Int = 0
    ) {
        self.source = source
        self.enabled = enabled
        self.state = state
        self.subtitle = subtitle
        self.lastSyncedAt = lastSyncedAt
        self.itemCount = itemCount
    }
}

public struct DatabaseStats: Equatable, Sendable {
    public let totalThreads: Int
    public let ftsIndexedThreads: Int
    public let dbFileBytes: Int64
    public let walFileBytes: Int64

    public init(totalThreads: Int, ftsIndexedThreads: Int, dbFileBytes: Int64, walFileBytes: Int64) {
        self.totalThreads = totalThreads
        self.ftsIndexedThreads = ftsIndexedThreads
        self.dbFileBytes = dbFileBytes
        self.walFileBytes = walFileBytes
    }
}

public struct ExternalDeliveryResult: Equatable, Sendable {
    public let delivered: Bool
    public let serverMessageId: String?
    public let message: String

    public init(delivered: Bool, serverMessageId: String? = nil, message: String) {
        self.delivered = delivered
        self.serverMessageId = serverMessageId
        self.message = message
    }
}

public enum RelativeTimeFormatter {
    public static func shortAge(from date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 60 { return "now" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        let hours = minutes / 60
        if hours < 24 { return "\(hours)h" }
        let days = hours / 24
        return "\(days)d"
    }
}
