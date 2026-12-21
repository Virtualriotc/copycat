import AppKit
import Darwin
import Foundation
import SingleWorkspaceCore
import SwiftUI

public struct ToastPayload: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let message: String
    public let isError: Bool
    public let isPendingOutbox: Bool
    public let undoActionId: String?
    public let undoBucketRestore: (threadId: String, previousBucket: InboxBucket)?

    public init(
        message: String,
        isError: Bool = false,
        isPendingOutbox: Bool = false,
        undoActionId: String? = nil,
        undoBucketRestore: (threadId: String, previousBucket: InboxBucket)? = nil
    ) {
        self.message = message
        self.isError = isError
        self.isPendingOutbox = isPendingOutbox
        self.undoActionId = undoActionId
        self.undoBucketRestore = undoBucketRestore
    }

    public static func == (lhs: ToastPayload, rhs: ToastPayload) -> Bool {
        lhs.id == rhs.id && lhs.message == rhs.message && lhs.isError == rhs.isError && lhs.undoActionId == rhs.undoActionId
    }
}

public enum UndoEntry: Sendable {
    case bucket(threadId: String, previousBucket: InboxBucket, hadSnoozeUntil: Date?)
    case star(threadId: String, previousStarred: Bool)
    case folder(threadId: String, previousFolderId: String?)
    case unread(threadId: String, previousUnread: Bool)

    var threadId: String {
        switch self {
        case .bucket(let id, _, _), .star(let id, _), .folder(let id, _), .unread(let id, _):
            return id
        }
    }
}

/// The contents of the New Message window. Held by the controller so closing the window never discards it.
public struct ComposeDraft: Codable, Equatable, Sendable {
    public enum Channel: String, Codable, CaseIterable, Identifiable, Sendable {
        case outlook = "Email"
        case teams = "Teams"
        public var id: String { rawValue }
    }

    public enum TeamsMode: String, Codable, CaseIterable, Identifiable, Sendable {
        case existing = "Existing chat"
        case newDM = "New DM"
        public var id: String { rawValue }
    }

    public var channel: Channel = .outlook
    public var teamsMode: TeamsMode = .existing
    public var to: String = ""
    public var cc: String = ""
    public var subject: String = ""
    public var body: String = ""
    public var teamsThreadId: String = ""
    public var teamsDMRecipient: String = ""
    public var forwardSourceThreadId: String? = nil
    public var forwardMessageId: String? = nil

    public init() {}

    public var isForward: Bool { forwardSourceThreadId != nil }

    public var isEmpty: Bool {
        if isForward {
            return [to, body].allSatisfy {
                $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return [to, cc, subject, body, teamsDMRecipient].allSatisfy {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }
}

public struct KeyHUDPayload: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let keycap: String
    public let label: String
}

public enum OrcaAgentFilter: String, CaseIterable, Identifiable, Sendable {
    case active
    case needsReply
    case working
    case all

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .active: "Active"
        case .needsReply: "Needs reply"
        case .working: "Working"
        case .all: "All"
        }
    }
}

public struct GroupedOrcaProject: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let sessions: [InboxRowSummary]

    public var workingCount: Int { sessions.filter { $0.agentState == .working }.count }
    public var needsReplyCount: Int { sessions.filter { $0.replyState == .needsYourReply }.count }
}

/// Reads exact physical memory footprint of this native macOS process via Mach kernel APIs.
public enum ProcessMemoryProbe {
    public static func physicalFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0 }
        return Double(info.phys_footprint) / (1024.0 * 1024.0)
    }
}

/// Fast, local-first @Observable coordinator backed by local Orca CLI + OAuth 2.1 M365 MCP + SQLite WAL.
/// Zero fake seed data, sub-millisecond LRU detail switching, diff-gated sync, and live auto-terminal inspection.
@MainActor
@Observable
public final class WorkspaceController {
    private static let onboardingCompletedKey = "sw.onboardingCompleted"

    // Core actors
    public let database: LocalDatabase
    public let orcaBridge: OrcaBridge
    public let m365MCP: M365MCPClient
    public let connectorRegistry: ConnectorRegistry
    public let outboxEngine: OutboxEngine
    public let appUpdater: AppUpdater
    public let feedbackClient: FeedbackClient

    // Navigation, Onboarding, Folders & Theme
    public var destination: SidebarDestination = .inbox
    public var inboxGroupingMode: InboxGroupingMode = .bySource
    public var sidebarCollapsed: Bool = false
    public var themeMode: ThemeMode = .light {
        didSet {
            if !inMemoryMode { UserDefaults.standard.set(themeMode.rawValue, forKey: Self.themeModeKey) }
        }
    }
    private static let themeModeKey = "sw.themeMode"
    public var showOnboarding: Bool = false
    public var showShortcutsOverlay: Bool = false

    // Slack/Gmail-Style Labels, Auto-Remember Rules, Snooze, Compose & Agent Handoff
    public var folders: [InboxFolder] = []
    public var folderRules: [FolderRule] = []
    public var selectedFolderId: String? = nil
    public var starredOnlyFilter: Bool = false
    public var foldersSectionExpanded: Bool = true
    public var isCreatingFolderInline: Bool = false
    public var newFolderNameInput: String = ""
    var renamingFolderId: String? = nil
    var renameFolderDraft: String = ""
    public var quickLabelTargetRow: InboxRowSummary? = nil
    public var quickLabelSelectedIndex: Int = 0
    public var snoozeTargetRow: InboxRowSummary? = nil
    public var handoffSourceThread: ThreadDetail? = nil
    public var isComposeOpen: Bool = false
    public var composeDraft = ComposeDraft() { didSet { scheduleDraftSave() } }
    public var isNewAgentModalOpen: Bool = false
    public var collapsedInboxSections: Set<String> = []

    // Inline Quick Filter (`/`) + Unread Filter + Daily Triage Counter
    public var inlineFilterActive: Bool = false
    public var inlineFilterQuery: String = ""
    public var unreadOnlyFilter: Bool = false
    public var clearedTodayCount: Int = 0

    // Inbox list state (lightweight row summaries only)
    public var activeBucket: InboxBucket = .needsYou
    public var activeSourceFilter: SourceKind? = nil
    public var activeScopeFilter: ConnectorScope? = nil
    public var rows: [InboxRowSummary] = []
    public var allWorkRows: [InboxRowSummary] = []
    public var selectedRowIndex: Int = 0
    public var selectedThreadId: String? = nil
    public var openThreadId: String? = nil

    // Hydrated active thread state (instant swap from bounded LRU cache)
    public var activeThread: ThreadDetail? = nil
    public var activeThreadAttachments: [MailAttachmentSummary] = []
    public var isHydratingThread: Bool = false
    public var draftText: String = "" {
        didSet {
            scheduleDraftSave()
            if draftText.isEmpty, !isSwappingThreadDraft, let id = openThreadId {
                replyDrafter.forget(id)
            }
        }
    }
    public var outlookReplyAll: Bool = false
    public var composerExpanded: Bool = false
    public var focusComposerToken: Int = 0
    public var escapeInlineEditToken: Int = 0
    public var agentReplyText: String = "" { didSet { scheduleDraftSave() } }
    public enum AgentDetailTab: String, CaseIterable, Identifiable, Sendable {
        case chat
        case diff
        case terminal

        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .chat: "Chat"
            case .diff: "Diff"
            case .terminal: "Terminal"
            }
        }
    }

    public var showRawTerminal: Bool = false
    public var isLoadingTerminal: Bool = false
    public var activeAgentTab: AgentDetailTab = .chat
    public var activeWorktreeDiff: OrcaWorktreeDiffSnapshot? = nil
    public var selectedDiffFilePath: String? = nil
    public var isLoadingWorktreeDiff: Bool = false
    public private(set) var syncOutcomes: [SourceKind: SourceSyncOutcome] = [:]
    public var sendingThreadIds: Set<String> = []

    public func isSending(threadId: String) -> Bool {
        sendingThreadIds.contains(threadId)
    }

    // Teams Channels, Outlook Mail Folders, Direct Write Preferences & Fluid UI
    public var availableTeamsChannels: [TeamsChannelDescriptor] = []
    public var subscribedChannelIds: Set<String> = []
    public var isLoadingChannels: Bool = false
    public var outlookMailFolders: [OutlookMailFolder] = []
    public var isLoadingMailFolders: Bool = false
    public var isFluidUIModalOpen: Bool = false
    public var pendingRemovedThreadIds: Set<String> = []
    public var upcomingEvents: [CalendarEventSummary] = []
    public var knownContacts: [ColleagueContact] = []
    public var notificationsEnabled: Bool = UserDefaults.standard.object(forKey: "sw.notificationsEnabled") as? Bool ?? true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "sw.notificationsEnabled") }
    }
    public var dockBadgeEnabled: Bool = UserDefaults.standard.object(forKey: "sw.dockBadgeEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(dockBadgeEnabled, forKey: "sw.dockBadgeEnabled")
            NotificationBridge.shared.updateDockBadge(count: needsYouCount, enabled: dockBadgeEnabled)
        }
    }
    public var archiveOutlookOnDone: Bool = UserDefaults.standard.object(forKey: "sw.archiveOutlookOnDone") as? Bool ?? false {
        didSet { UserDefaults.standard.set(archiveOutlookOnDone, forKey: "sw.archiveOutlookOnDone") }
    }
    public var followUpRemindersEnabled: Bool = UserDefaults.standard.object(forKey: "sw.followUpRemindersEnabled") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(followUpRemindersEnabled, forKey: "sw.followUpRemindersEnabled")
            if !followUpRemindersEnabled {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    try? await self.database.dismissFollowUpReminders()
                    self.invalidateDetailCache()
                    await self.reloadAll()
                }
            }
        }
    }
    public var autoCheckUpdatesEnabled: Bool = UserDefaults.standard.object(forKey: "sw.updater.autoCheck") as? Bool ?? true {
        didSet {
            if !inMemoryMode { UserDefaults.standard.set(autoCheckUpdatesEnabled, forKey: "sw.updater.autoCheck") }
        }
    }
    public var availableUpdate: AppUpdateInfo? = nil
    public var isUpdatePopupVisible: Bool = false
    public var isCheckingForUpdates: Bool = false
    public var updateProgress: AppUpdateProgress? = nil
    public var updateErrorMessage: String? = nil
    @ObservationIgnored var pendingRelaunchAppURL: URL? = nil
    @ObservationIgnored private var lastUpdateCheckAt: Date? = nil
    @ObservationIgnored private var updateCheckTask: Task<Void, Never>? = nil
    @ObservationIgnored private var hydratedOutlookMailIds: Set<String> = []
    @ObservationIgnored private var cachedMailAttachments: [String: [MailAttachmentSummary]] = [:]
    @ObservationIgnored private var lastTeamsHydrationAt: [String: Date] = [:]
    @ObservationIgnored private var lastBackgroundM365SyncAt: Date? = nil
    @ObservationIgnored private var m365SessionEpoch: UInt64 = 0
    @ObservationIgnored private var applySourceQueueTail: Task<Void, Never>? = nil
    private static let skippedUpdateKey = "sw.updater.skippedUpdateId"
    private static let savedRepoPathKey = "sw.updater.localRepoPath"

    public var currentAppVersionLabel: String {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.0"
        if let sha = Bundle.main.infoDictionary?["CopycatBuildCommit"] as? String, sha.count >= 7 {
            return "\(ver) · \(sha.prefix(7))"
        }
        return ver
    }
    public var fluidUI: FluidUIConfig = .default
    public var fluidUIVersion: Int = 0
    private var lastFluidConfigModDate: Date? = nil

    public var isFeedbackModalOpen: Bool = false
    public var feedbackCategory: FeedbackCategory = .bug
    public var feedbackTitle: String = ""
    public var feedbackBody: String = ""
    public var feedbackIncludeDiagnostics: Bool = true
    public var feedbackRoute: FeedbackDeliveryRoute = .githubWebFallback
    public var isSubmittingFeedback: Bool = false
    public var feedbackErrorMessage: String? = nil
    public var lastSubmittedFeedbackURL: URL? = nil
    public var lastSubmittedFeedbackLabel: String = ""

    public var hasAnyModalOpen: Bool {
        isPaletteOpen || isOAuthModalVisible || quickLabelTargetRow != nil
            || snoozeTargetRow != nil || handoffSourceThread != nil
            || isComposeOpen || isNewAgentModalOpen || isFluidUIModalOpen
            || isFeedbackModalOpen || showShortcutsOverlay || showOnboarding
            || sendLaterTarget != nil || isScheduledListOpen
    }

    public var nextUpcomingMeeting: CalendarEventSummary? {
        let now = Date()
        return upcomingEvents.first { $0.endAt > now && $0.startAt.timeIntervalSince(now) <= 3 * 3600 }
    }

    public func shortMeetingCountdown(for event: CalendarEventSummary) -> String {
        let mins = Int(round(event.startAt.timeIntervalSinceNow / 60.0))
        if mins <= 0 { return "Live now" }
        if mins < 60 { return "In \(mins)m" }
        let hrs = mins / 60
        let rem = mins % 60
        return rem > 0 ? "In \(hrs)h \(rem)m" : "In \(hrs)h"
    }

    // Orca Project-Grouped & Dual View State
    public var orcaViewMode: OrcaViewMode = .agentChats
    public var orcaAgentFilter: OrcaAgentFilter = .active
    public var orcaProjects: [OrcaProjectGroup] = []
    public var orcaSessions: [InboxRowSummary] = []
    public var orcaPendingGates: [OrcaDecisionGate] = []
    public var orcaAutomations: [OrcaAutomationSummary] = []
    public var collapsedProjectNames: Set<String> = []
    public var selectedOrcaSessionId: String? = nil
    public var unifiedReplyTargetId: String? = nil
    public var unifiedComposerText: String = "" { didSet { scheduleDraftSave() } }

    /// Canonical visible reply target for `Agents -> Unified Flow` so the UI "To" pill, Send button,
    /// `⌘↵` keyboard send, and triage shortcuts NEVER disagree or target a filtered-out hidden agent.
    public var effectiveUnifiedReplyTargetId: String? {
        if let id = unifiedReplyTargetId, filteredOrcaSessions.contains(where: { $0.id == id }) {
            return id
        }
        return filteredOrcaSessions.first?.id
    }

    public enum AgentSendOrigin: Sendable {
        case agentChat
        case unifiedFlow
        case handoff
    }

    public var orcaRuntimeConnected: Bool = false
    public var orcaStatusNote: String = "Checking local Orca…"

    // Teams & Outlook MCP (OAuth 2.1, auto-discovers local Claude/Cursor/Codex/Antigravity MCP servers)
    public var mcpServerURLInput: String = ""
    public var discoveredMCPServers: [DiscoveredLocalMCPServer] = []
    public var m365Auth: M365AuthStatus = M365AuthStatus(
        signedIn: false,
        message: "Sign in to load live Teams chats and Outlook mail"
    )
    public var isSigningInM365: Bool = false
    public var isOAuthModalVisible: Bool = false
    public var pendingOAuthURL: URL? = nil
    public var isSyncing: Bool = false
    public var lastSyncedAt: Date? = nil

    // Command Palette (⌘K)
    public var isPaletteOpen: Bool = false
    public var paletteQuery: String = ""
    public var paletteResults: [InboxRowSummary] = []
    public var paletteSelectionIndex: Int = 0

    // Connections, Rules & Style Learning
    public var connectors: [ConnectorHealth] = []
    public var hasPersonalConnector: Bool = false
    public var triageRules: [TriageRule] = []
    public var styleDiffs: [StyleMemoryEntry] = []

    // Feedback (Toast + Keypress HUD)
    public var activeToast: ToastPayload? = nil
    public var keyHUD: KeyHUDPayload? = nil

    // Runtime Efficiency Telemetry (shown only in Settings, never cluttering sidebar)
    public var memoryFootprintMB: Double = 0
    public var dbStats: DatabaseStats = DatabaseStats(totalThreads: 0, ftsIndexedThreads: 0, dbFileBytes: 0, walFileBytes: 0)
    public var isWindowOccluded: Bool = false

    // Bounded in-memory LRU cache (max 40 ThreadDetails) for <0.5ms instant switching
    private var detailCache: [String: ThreadDetail] = [:]
    private var detailCacheOrder: [String] = []
    private let maxCachedThreads = 40

    // Per-thread unsent reply drafts & persistent 20-entry triage undo stack
    let replyDrafter = ReplyDrafter()
    let catchUp = CatchUpState()
    private var unsentDrafts: [String: String] = [:] { didSet { scheduleDraftSave() } }
    private var unsentReplyAll: Set<String> = []
    private var recentlyDeletedThreadIds: [String: Date] = [:]
    private var undoStack: [UndoEntry] = []
    /// Messages & direct writes in their undo window or on their way, newest last.
    private(set) var pendingSends: [UnsentDrafts.InFlight] = []
    /// Messages waiting for the time the user picked, soonest first.
    var scheduledMessages: [ScheduledMessage] = []
    var sendingScheduledIds: Set<String> = []
    var sendLaterTarget: SendLaterTarget? = nil
    var isScheduledListOpen: Bool = false
    @ObservationIgnored var scheduledSendTask: Task<Void, Never>?
    @ObservationIgnored var scheduledWakeObservers: [(NotificationCenter, NSObjectProtocol)] = []
    @ObservationIgnored private var isSwappingThreadDraft: Bool = false
    private var cancellingActionIds: Set<String> = []
    private var heldComposeDrafts: [ComposeDraft] = []
    private var didRestoreDrafts = false
    private var draftSaveTask: Task<Void, Never>?
    private var draftRevision = 0
    private var failedSendCount = 0
    private var knownNotifiedRowStamps: [String: Double] = [:]
    /// When each source started being watched. Only messages newer than this can alert.
    private var alertsLiveSince: [SourceKind: Date] = [:]
    private var didBootstrap: Bool = false

    private var toastDismissTask: Task<Void, Never>?
    private var hudDismissTask: Task<Void, Never>?
    private var syncLoopTask: Task<Void, Never>?
    private var activeTerminalPollTask: Task<Void, Never>?
    private var threadHydrationTask: Task<Void, Never>?
    private var threadHydrationGeneration: UInt64 = 0
    private var signInTask: Task<Void, Never>?
    private var paletteSearchTask: Task<Void, Never>?
    private var peopleSearchTask: Task<Void, Never>?
    private var occlusionObserver: NSObjectProtocol?
    private var isSyncingOrca: Bool = false
    private var isSyncingM365: Bool = false
    private var lastSyncedOrcaSessions: [DiscoveredOrcaSession]? = nil
    let inMemoryMode: Bool

    public var currentUserDisplayName: String {
        if let name = m365Auth.userName, !name.isEmpty { return name }
        return "You"
    }

    public convenience init(inMemory: Bool = false) {
        self.init(inMemory: inMemory, database: nil, undoWindowSeconds: 5.0)
    }

    init(inMemory: Bool, database: LocalDatabase?, undoWindowSeconds: Double) {
        self.inMemoryMode = inMemory
        let db: LocalDatabase
        if let database {
            db = database
        } else if inMemory {
            db = try! LocalDatabase(path: ":memory:")
        } else {
            db = (try? LocalDatabase()) ?? (try! LocalDatabase(path: ":memory:"))
        }
        self.database = db
        self.orcaBridge = OrcaBridge()
        self.m365MCP = M365MCPClient(autoDiscoverLocalMCP: !inMemory)
        self.connectorRegistry = ConnectorRegistry(database: db)
        self.outboxEngine = OutboxEngine(database: db, graceIntervalSeconds: undoWindowSeconds)
        self.appUpdater = AppUpdater()
        self.feedbackClient = FeedbackClient()
        if !inMemory {
            if let saved = UserDefaults.standard.string(forKey: Self.themeModeKey).flatMap(ThemeMode.init) {
                self.themeMode = saved
            }
            self.loadInitialFluidUIConfig()
        }
    }

    public func bootstrap() async {
        if didBootstrap {
            isWindowOccluded = false
            refreshTelemetry()
            return
        }
        didBootstrap = true

        if !inMemoryMode {
            loadInitialFluidUIConfig()
            try? await database.purgeLegacyDemoData()
            NotificationBridge.shared.configureIfBundled()
            if let detectedRepo = AppUpdater.detectLocalGitRepo(bundleURL: Bundle.main.bundleURL, savedRepoPath: nil) {
                UserDefaults.standard.set(detectedRepo, forKey: Self.savedRepoPathKey)
            }
        }
        await restoreDraftsFromDisk()
        discoveredMCPServers = await m365MCP.discoveredLocalServers()
        subscribedChannelIds = await m365MCP.subscribedChannelIds()
        m365Auth = await m365MCP.authStatus()
        mcpServerURLInput = m365Auth.configuredURL
        await reloadAll()
        if !inMemoryMode {
            NotificationBridge.shared.onAction = { [weak self] action, threadId in
                Task { await self?.handleNotification(action, threadId: threadId) }
            }
        }

        refreshTelemetry()
        startAdaptiveBackgroundSync()
        observeWindowOcclusion()
        startSendingScheduledMessages()
        if !inMemoryMode { catchUp.start() }

        // Run local Orca sync immediately — never block UI or Orca on macOS Keychain IPC.
        let orcaTask = Task { [weak self] in
            await self?.syncOrcaLive(silent: true)
        }

        // Hydrate Keychain OAuth session off the main thread, then run live Teams/Outlook sync.
        let m365Task = Task { [weak self] in
            guard let self, !self.inMemoryMode else { return }
            await self.m365MCP.restoreStoredSession()
            self.m365Auth = await self.m365MCP.authStatus()
            self.mcpServerURLInput = self.m365Auth.configuredURL
            await self.syncM365(silent: true)
        }

        await orcaTask.value

        // Seed Orca + local rows immediately; M365 sources become live only after initial sync finishes
        // so first-sync arrivals never spam old unread messages, while all subsequent new arrivals DO notify.
        for r in allWorkRows {
            knownNotifiedRowStamps[r.id] = r.updatedAt.timeIntervalSince1970
        }
        let baselineDate = Date()
        for source in Set(allWorkRows.map(\.source)).union([.orca]) {
            alertsLiveSince[source] = baselineDate
        }
        NotificationBridge.shared.updateDockBadge(count: needsYouCount, enabled: dockBadgeEnabled)

        Task { [weak self] in
            await m365Task.value
            guard let self, !self.inMemoryMode else { return }
            // Signed in with an empty inbox: the very first message should still alert.
            if self.m365Auth.signedIn {
                for source in [SourceKind.teams, .outlook] where self.alertsLiveSince[source] == nil {
                    self.alertsLiveSince[source] = Date()
                }
            }
            NotificationBridge.shared.updateDockBadge(count: self.needsYouCount, enabled: self.dockBadgeEnabled)
            let completed = UserDefaults.standard.bool(forKey: Self.onboardingCompletedKey)
            if !completed && !self.m365Auth.signedIn && !self.orcaRuntimeConnected {
                self.showOnboarding = true
            }
        }

        if !inMemoryMode && autoCheckUpdatesEnabled {
            updateCheckTask?.cancel()
            updateCheckTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self else { return }
                await self.checkForUpdates(userInitiated: false)
            }
        }
    }

    public func completeOnboarding() {
        UserDefaults.standard.set(true, forKey: Self.onboardingCompletedKey)
        withAnimation(DreamMotion.snappy) {
            showOnboarding = false
        }
    }

    public func reopenOnboarding() {
        dismissAllOverlays()
        withAnimation(DreamMotion.snappy) {
            showOnboarding = true
        }
    }

    /// Pauses only window-scoped tasks when the main window closes (`⌘W`) while keeping
    /// background sync alive at low-power cadence for the Menu Bar popover & unread badge.
    public func pauseWindowScopedTasks() {
        activeTerminalPollTask?.cancel()
        isWindowOccluded = true
    }

    public func stopBackgroundTasks() {
        syncLoopTask?.cancel()
        activeTerminalPollTask?.cancel()
        threadHydrationTask?.cancel()
        signInTask?.cancel()
        paletteSearchTask?.cancel()
        peopleSearchTask?.cancel()
        toastDismissTask?.cancel()
        hudDismissTask?.cancel()
        draftSaveTask?.cancel()
        updateCheckTask?.cancel()
        stopScheduledMessageTimers()
        catchUp.stop()
        if let occlusionObserver {
            NotificationCenter.default.removeObserver(occlusionObserver)
        }
    }

    public func focusReplyComposer() {
        composerExpanded = true
        focusComposerToken &+= 1
        if let openThreadId {
            Task { await markShownThreadRead(openThreadId) }
        }
    }

    public func dismissAllOverlays() {
        isPaletteOpen = false
        quickLabelTargetRow = nil
        snoozeTargetRow = nil
        handoffSourceThread = nil
        isComposeOpen = false
        clearEmptyForwardIfNeeded()
        isNewAgentModalOpen = false
        isFluidUIModalOpen = false
        isFeedbackModalOpen = false
        showShortcutsOverlay = false
        sendLaterTarget = nil
        isScheduledListOpen = false
    }

    /// Jumps directly to any thread while preserving the right dedicated workspace (Teams/Outlook/Agents split pane).
    /// Clears active filters and sets `openThreadId`/`selectedThreadId` synchronously so `ChannelSplitView.onAppear`
    /// cannot race and hijack selection back to row 0.
    public func jumpToThread(id: String) {
        dismissAllOverlays()
        showOnboarding = false
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        saveCurrentUnsentDraft()

        guard let row = allWorkRows.first(where: { $0.id == id }) else {
            openThreadId = id
            selectedThreadId = id
            Task { await openThread(id: id, forceLoad: true) }
            return
        }
        switch row.source {
        case .orca:
            destination = .agents
            orcaViewMode = .agentChats
            if let proj = row.projectName {
                collapsedProjectNames.remove(proj)
            }
            selectedOrcaSessionId = row.id
            if !filteredOrcaSessions.contains(where: { $0.id == row.id }) {
                orcaAgentFilter = .all
            }
            openThreadId = row.id
            selectedThreadId = row.id
            Task { await openThread(id: row.id, forceLoad: true) }
        case .teams:
            destination = .teams
            activeBucket = row.bucket
            selectedFolderId = nil
            starredOnlyFilter = false
            if row.recipientType == "channel" {
                collapsedInboxSections.remove("teams-ch")
            } else if row.channelOrWorkspace != nil {
                collapsedInboxSections.remove("teams-grp")
            } else {
                collapsedInboxSections.remove("teams-dm")
            }
            openThreadId = row.id
            selectedThreadId = row.id
            applyLocalFilter()
            Task { await openThread(id: row.id, forceLoad: true) }
        case .outlook:
            destination = .outlook
            activeBucket = row.bucket
            selectedFolderId = nil
            starredOnlyFilter = false
            openThreadId = row.id
            selectedThreadId = row.id
            applyLocalFilter()
            Task { await openThread(id: row.id, forceLoad: true) }
        default:
            destination = .inbox
            activeBucket = row.bucket
            collapsedInboxSections.remove("src-\(row.source.rawValue)")
            openThreadId = row.id
            selectedThreadId = row.id
            applyLocalFilter()
            Task { await openThread(id: row.id, forceLoad: true) }
        }
    }

    // MARK: - Bounded LRU Detail Cache

    private func cacheDetail(_ detail: ThreadDetail) {
        detailCache[detail.id] = detail
        detailCacheOrder.removeAll { $0 == detail.id }
        detailCacheOrder.append(detail.id)
        while detailCacheOrder.count > maxCachedThreads {
            let evicted = detailCacheOrder.removeFirst()
            detailCache.removeValue(forKey: evicted)
        }
    }

    private func invalidateDetailCache(id: String? = nil) {
        if let id {
            detailCache.removeValue(forKey: id)
            detailCacheOrder.removeAll { $0 == id }
        } else {
            detailCache.removeAll(keepingCapacity: false)
            detailCacheOrder.removeAll(keepingCapacity: false)
        }
    }

    // MARK: - Counts & Orca Project Grouping

    /// Inbox stays calm: includes all Teams & Outlook threads plus ONLY Orca sessions that actively need your reply, are blocked, or are working.
    private func isInboxEligible(_ row: InboxRowSummary) -> Bool {
        if row.source != .orca { return true }
        return row.agentState == .working || row.agentState == .blocked || row.replyState == .needsYourReply
    }

    public var inboxRowsPool: [InboxRowSummary] {
        allWorkRows.filter { !pendingRemovedThreadIds.contains($0.id) && isInboxEligible($0) }
    }

    public var needsYouCount: Int {
        inboxRowsPool.filter { $0.bucket == .needsYou }.count
    }

    public var waitingCount: Int {
        inboxRowsPool.filter { $0.bucket == .inProgress }.count
    }

    public var hiddenCount: Int {
        inboxRowsPool.filter { $0.bucket == .hidden }.count
    }

    public var starredCount: Int {
        allWorkRows.filter { $0.isStarred }.count
    }

    public var activeFolder: InboxFolder? {
        guard let selectedFolderId else { return nil }
        return folders.first(where: { $0.id == selectedFolderId })
    }

    public func itemCount(forFolder folderId: String) -> Int {
        allWorkRows.filter { $0.folderId == folderId && $0.bucket != .closed && $0.bucket != .hidden }.count
    }

    public func folderName(for folderId: String?) -> String? {
        guard let folderId else { return nil }
        return folders.first(where: { $0.id == folderId })?.name
    }

    public func folder(for folderId: String?) -> InboxFolder? {
        guard let folderId else { return nil }
        return folders.first(where: { $0.id == folderId })
    }

    public func selectInboxRoot() {
        dismissAllOverlays()
        showOnboarding = false
        destination = .inbox
        selectedFolderId = nil
        starredOnlyFilter = false
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        selectedRowIndex = 0
        closeThread()
        applyLocalFilter()
    }

    public func selectStarred() {
        dismissAllOverlays()
        showOnboarding = false
        destination = .inbox
        selectedFolderId = nil
        starredOnlyFilter = true
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        selectedRowIndex = 0
        closeThread()
        applyLocalFilter()
    }

    public func selectFolder(_ folderId: String) {
        dismissAllOverlays()
        showOnboarding = false
        destination = .inbox
        selectedFolderId = folderId
        starredOnlyFilter = false
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        selectedRowIndex = 0
        closeThread()
        applyLocalFilter()
    }

    public func selectAgentsView() {
        dismissAllOverlays()
        showOnboarding = false
        if destination != .agents {
            closeThread()
        }
        destination = .agents
    }

    public func selectConnectionsView() {
        dismissAllOverlays()
        showOnboarding = false
        closeThread()
        destination = .connections
    }

    public func selectSettingsView() {
        dismissAllOverlays()
        showOnboarding = false
        closeThread()
        destination = .settings
    }

    @discardableResult
    public func createFolder(name: String, colorName: String? = nil) async -> InboxFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let chosenColor = colorName ?? InboxFolder.paletteNames[(folders.count + 1) % InboxFolder.paletteNames.count]
        let folder = InboxFolder(name: trimmed, colorName: chosenColor, sortOrder: folders.count)
        try? await database.saveFolder(folder)
        isCreatingFolderInline = false
        newFolderNameInput = ""
        await reloadAll()
        showToast(ToastPayload(message: "Created label \"\(trimmed)\""))
        return folder
    }

    public func renameFolder(id: String, name: String, colorName: String? = nil) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try? await database.renameFolder(id: id, name: trimmed, colorName: colorName)
        await reloadAll()
    }

    public func updateFolderColor(id: String, colorName: String) async {
        guard let existing = folders.first(where: { $0.id == id }) else { return }
        try? await database.renameFolder(id: id, name: existing.name, colorName: colorName)
        await reloadAll()
    }

    public func deleteFolder(id: String) async {
        let name = folders.first(where: { $0.id == id })?.name ?? "label"
        try? await database.deleteFolder(id: id)
        if selectedFolderId == id {
            selectedFolderId = nil
        }
        invalidateDetailCache()
        await reloadAll()
        showToast(ToastPayload(message: "Deleted label \"\(name)\" · threads kept in Inbox"))
    }

    public func assignThread(_ threadId: String, toFolder folderId: String?) async {
        let prevFolderId = allWorkRows.first(where: { $0.id == threadId })?.folderId
        pushUndo(.folder(threadId: threadId, previousFolderId: prevFolderId))
        try? await database.assignFolder(threadId: threadId, folderId: folderId)
        invalidateDetailCache(id: threadId)
        if let idx = allWorkRows.firstIndex(where: { $0.id == threadId }) {
            allWorkRows[idx].folderId = folderId
        }
        if openThreadId == threadId, let refreshed = try? await database.fetchThreadDetail(id: threadId) {
            cacheDetail(refreshed)
            activeThread = refreshed
        }
        applyLocalFilter()
        if let folderId, let fname = folderName(for: folderId) {
            showToast(ToastPayload(message: "Labeled \"\(fname)\""))
        } else {
            showToast(ToastPayload(message: "Removed label"))
        }
    }

    public func toggleStar(threadId: String? = nil) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let idx = allWorkRows.firstIndex(where: { $0.id == id }) else { return }
        let prev = allWorkRows[idx].isStarred
        let nextVal = !prev
        pushUndo(.star(threadId: id, previousStarred: prev))
        try? await database.setStarred(threadId: id, isStarred: nextVal)
        invalidateDetailCache(id: id)
        allWorkRows[idx].isStarred = nextVal
        if openThreadId == id, let refreshed = try? await database.fetchThreadDetail(id: id) {
            cacheDetail(refreshed)
            activeThread = refreshed
        }
        applyLocalFilter()
        showKeyHUD("S", nextVal ? "Starred" : "Unstarred")
    }

    public func toggleUnread(threadId: String? = nil) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let idx = allWorkRows.firstIndex(where: { $0.id == id }) else { return }
        let prev = allWorkRows[idx].isUnread
        let nextVal = !prev
        pushUndo(.unread(threadId: id, previousUnread: prev))
        try? await database.setUnread(threadId: id, isUnread: nextVal)
        invalidateDetailCache(id: id)
        allWorkRows[idx].isUnread = nextVal
        if openThreadId == id, let refreshed = try? await database.fetchThreadDetail(id: id) {
            cacheDetail(refreshed)
            activeThread = refreshed
        }
        applyLocalFilter()
        showKeyHUD("U", nextVal ? "Marked unread" : "Marked read")

        // Two-way Outlook read-state sync
        let row = allWorkRows[idx]
        if row.source == .outlook, let extId = row.externalId, !extId.isEmpty {
            let mcp = self.m365MCP
            Task { await mcp.markOutlookMailRead(messageId: extId, isRead: !nextVal) }
        }
    }

    /// Resolves the target thread for triage shortcuts strictly from the currently visible surface
    /// (prevents Unified Flow or Connections/Settings from ever mutating a hidden Inbox row!).
    public func resolveTargetThreadId(explicit: String?) -> String? {
        if let explicit { return explicit }
        switch destination {
        case .connections, .settings:
            return nil
        case .agents:
            if orcaViewMode == .unifiedFlow {
                return effectiveUnifiedReplyTargetId
            }
            return selectedOrcaSessionId ?? activeThread?.id
        case .inbox, .teams, .outlook:
            if let openId = openThreadId, activeThread?.id == openId {
                return openId
            }
            return selectedThreadId ?? visibleOrderedRows[safe: selectedRowIndex]?.id ?? rows.first?.id
        }
    }

    private func pushUndo(_ entry: UndoEntry) {
        undoStack.append(entry)
        if undoStack.count > 20 {
            undoStack.removeFirst()
        }
    }

    public var activeOrcaAttentionCount: Int {
        orcaSessions.filter { $0.agentState == .working || $0.agentState == .blocked || $0.replyState == .needsYourReply }.count
    }

    public var teamsNeedsReplyCount: Int {
        allWorkRows.filter { $0.source == .teams && $0.bucket == .needsYou }.count
    }

    public var outlookNeedsReplyCount: Int {
        allWorkRows.filter { $0.source == .outlook && $0.bucket == .needsYou && !pendingRemovedThreadIds.contains($0.id) }.count
    }

    /// Bucket counts scoped to the current destination (All Inbox vs Teams vs Outlook).
    public var activeDestinationPool: [InboxRowSummary] {
        switch destination {
        case .teams:
            return allWorkRows.filter { $0.source == .teams && !pendingRemovedThreadIds.contains($0.id) }
        case .outlook:
            return allWorkRows.filter { $0.source == .outlook && !pendingRemovedThreadIds.contains($0.id) }
        default:
            return inboxRowsPool
        }
    }

    public func bucketCount(_ bucket: InboxBucket) -> Int {
        activeDestinationPool.filter { $0.bucket == bucket }.count
    }

    public var isSplitChannelDestination: Bool {
        destination == .teams || destination == .outlook
    }

    public func selectTeamsView() {
        dismissAllOverlays()
        showOnboarding = false
        destination = .teams
        selectedFolderId = nil
        starredOnlyFilter = false
        activeSourceFilter = nil
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        selectedRowIndex = 0
        closeThread()
        applyLocalFilter()
        ensureSplitSelection()
    }

    public func selectOutlookView() {
        dismissAllOverlays()
        showOnboarding = false
        destination = .outlook
        selectedFolderId = nil
        starredOnlyFilter = false
        activeSourceFilter = nil
        inlineFilterQuery = ""
        inlineFilterActive = false
        unreadOnlyFilter = false
        selectedRowIndex = 0
        closeThread()
        applyLocalFilter()
        ensureSplitSelection()
    }

    public func selectBucket(_ bucket: InboxBucket) {
        activeBucket = bucket
        selectedRowIndex = 0
        applyLocalFilter()
        if isSplitChannelDestination {
            ensureSplitSelection()
        }
    }

    public func ensureSplitSelection() {
        guard isSplitChannelDestination else { return }
        let ordered = visibleOrderedRows
        if let currentId = openThreadId, ordered.contains(where: { $0.id == currentId }) {
            return
        }
        if let first = ordered.first {
            selectedThreadId = first.id
            Task { await openThread(id: first.id, markingRead: false) }
        } else {
            selectedThreadId = nil
            closeThread()
        }
    }

    /// The first message of Teams or Outlook is shown without anyone choosing it, so it stays unread
    /// until the user acts on it.
    func markShownThreadRead(_ id: String) async {
        guard openThreadId == id, let row = allWorkRows.first(where: { $0.id == id }), row.isUnread else { return }
        try? await database.markRead(threadId: id)
        if let idx = allWorkRows.firstIndex(where: { $0.id == id }) { allWorkRows[idx].isUnread = false }
        if var detail = detailCache[id] {
            detail.summary.isUnread = false
            cacheDetail(detail)
            if activeThread?.id == id { activeThread?.summary.isUnread = false }
        }
        applyLocalFilter()
        if row.source == .outlook, let messageId = row.externalId {
            let mcp = m365MCP
            Task { await mcp.markOutlookMailRead(messageId: messageId, isRead: true) }
        }
    }

    public func toggleInboxSectionCollapsed(_ key: String) {
        if collapsedInboxSections.contains(key) {
            collapsedInboxSections.remove(key)
        } else {
            collapsedInboxSections.insert(key)
        }
        let ordered = visibleOrderedRows
        if let cur = selectedThreadId, let idx = ordered.firstIndex(where: { $0.id == cur }) {
            selectedRowIndex = idx
        } else {
            selectedRowIndex = 0
            selectedThreadId = ordered.first?.id
        }
        if isSplitChannelDestination {
            ensureSplitSelection()
        }
    }

    /// Canonical row order matching visual sections in All Inbox (`By Source`) and Teams (`DMs · Group Chats · Channels`),
    /// honoring collapsed sections ONLY when >1 non-empty section exists (matching `InboxListView` & `ChannelSplitView` verbatim).
    public var visibleOrderedRows: [InboxRowSummary] {
        guard !rows.isEmpty else { return [] }
        let isCustomCollection = destination == .inbox && (starredOnlyFilter || selectedFolderId != nil)
        if destination == .inbox && !isCustomCollection && inboxGroupingMode == .bySource && activeSourceFilter == nil {
            let order: [SourceKind] = [.teams, .outlook, .orca, .whatsapp, .gmail]
            let nonEmpty = order.compactMap { src -> (String, [InboxRowSummary])? in
                let list = rows.filter { $0.source == src }
                return list.isEmpty ? nil : ("src-\(src.rawValue)", list)
            }
            let allowCollapse = nonEmpty.count > 1
            var out: [InboxRowSummary] = []
            for (secId, list) in nonEmpty {
                if allowCollapse && collapsedInboxSections.contains(secId) { continue }
                out.append(contentsOf: list)
            }
            return out
        }
        if destination == .teams {
            let dms = rows.filter { $0.recipientType != "channel" && $0.channelOrWorkspace == nil }
            let groups = rows.filter { $0.recipientType != "channel" && $0.channelOrWorkspace != nil }
            let channels = rows.filter { $0.recipientType == "channel" }
            let sections: [(String, [InboxRowSummary])] = [
                ("teams-dm", dms),
                ("teams-grp", groups),
                ("teams-ch", channels)
            ].filter { !$0.1.isEmpty }
            let allowCollapse = sections.count > 1
            var out: [InboxRowSummary] = []
            for (secId, list) in sections {
                if allowCollapse && collapsedInboxSections.contains(secId) { continue }
                out.append(contentsOf: list)
            }
            return out
        }
        return rows
    }

    public func openQuickLabelPicker(for row: InboxRowSummary? = nil) {
        let target: InboxRowSummary? = row
            ?? resolveTargetThreadId(explicit: nil).flatMap { id in allWorkRows.first(where: { $0.id == id }) }
        guard let target else { return }
        dismissAllOverlays()
        quickLabelSelectedIndex = 0
        withAnimation(DreamMotion.modalEnter) {
            quickLabelTargetRow = target
        }
    }

    public func closeQuickLabelPicker() {
        withAnimation(DreamMotion.modalExit) {
            quickLabelTargetRow = nil
        }
    }

    // MARK: - Snooze (`H`), Human <-> Orca Agent Handoff (`A`), & Quick Compose (`C`)

    public func openSnoozePicker(for row: InboxRowSummary? = nil) {
        let target: InboxRowSummary? = row
            ?? resolveTargetThreadId(explicit: nil).flatMap { id in allWorkRows.first(where: { $0.id == id }) }
        guard let target else { return }
        dismissAllOverlays()
        withAnimation(DreamMotion.modalEnter) {
            snoozeTargetRow = target
        }
    }

    public func closeSnoozePicker() {
        withAnimation(DreamMotion.modalExit) {
            snoozeTargetRow = nil
        }
    }

    public func snoozeThread(_ threadId: String, preset: SnoozePreset) async {
        closeSnoozePicker()
        guard let current = allWorkRows.first(where: { $0.id == threadId }) else { return }
        let wakeAt = preset.wakeDate()
        pushUndo(.bucket(threadId: threadId, previousBucket: current.bucket, hadSnoozeUntil: current.snoozeUntil))
        await markShownThreadRead(threadId)
        try? await database.snoozeThread(threadId: threadId, until: wakeAt)
        invalidateDetailCache(id: threadId)
        clearedTodayCount += 1
        showKeyHUD("H", "Snoozed · \(SnoozePreset.shortWakeLabel(for: wakeAt))")
        showToast(ToastPayload(message: "Snoozed until \(SnoozePreset.shortWakeLabel(for: wakeAt))", undoBucketRestore: (threadId, current.bucket)))

        let wasOpen = openThreadId == threadId
        await reloadAll()
        if wasOpen {
            await advanceAfterClosingCurrentThread()
        }
    }

    public func openAgentHandoff(for thread: ThreadDetail? = nil) {
        let target = thread ?? activeThread
        guard let target, target.summary.source != .orca else { return }
        dismissAllOverlays()
        withAnimation(DreamMotion.modalEnter) {
            handoffSourceThread = target
        }
    }

    public func closeAgentHandoff() {
        withAnimation(DreamMotion.modalExit) {
            handoffSourceThread = nil
        }
    }

    public func dispatchHandoffToAgent(humanThread: ThreadDetail, agentThreadId: String, prompt: String) async {
        closeAgentHandoff()
        let delivered = await sendAgentReply(threadId: agentThreadId, text: prompt, origin: .handoff)
        guard delivered else { return }
        try? await database.linkThreads(humanThreadId: humanThread.id, agentThreadId: agentThreadId)
        invalidateDetailCache(id: humanThread.id)
        invalidateDetailCache(id: agentThreadId)
        await reloadAll()
        if let refreshed = try? await database.fetchThreadDetail(id: humanThread.id), openThreadId == humanThread.id {
            cacheDetail(refreshed)
            activeThread = refreshed
        }
    }

    /// From a linked Orca agent thread, pre-fills the linked Teams/Outlook composer with the agent's latest update (zero auto-send!).
    public func draftUpdateFromAgent(_ agentThread: ThreadDetail) {
        guard let linkedId = agentThread.summary.linkedThreadId else { return }
        let latestReply = agentThread.messages.last(where: { !$0.isFromUser })?.body
            ?? agentThread.summary.preview
        let branchNote = agentThread.summary.branchName.map { " (branch `\($0)`)" } ?? ""
        let update = "Update\(branchNote): \(OrcaBridge.cleanPreviewText(latestReply, maxLength: 360))"
        // Add to a reply already being written there instead of replacing it.
        let existing = unsentDrafts[linkedId] ?? ""
        let draft = existing.contains(update) ? existing : (existing.isEmpty ? update : "\(existing)\n\n\(update)")
        unsentDrafts[linkedId] = draft
        jumpToThread(id: linkedId)
        Task {
            try? await Task.sleep(nanoseconds: 120_000_000)
            await MainActor.run {
                if self.openThreadId == linkedId {
                    self.draftText = draft
                    self.focusReplyComposer()
                }
            }
        }
    }

    public func openCompose() {
        dismissAllOverlays()
        rebuildKnownContacts()
        if composeDraft.isEmpty {
            composeDraft = heldComposeDrafts.popLast() ?? ComposeDraft()
            if composeDraft.isEmpty && destination == .teams {
                composeDraft.channel = .teams
            }
        }
        withAnimation(DreamMotion.modalEnter) {
            isComposeOpen = true
        }
    }

    /// Opens the time picker for whatever the visible composer holds.
    func openSendLater() {
        func hasText(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let target: SendLaterTarget
        if isComposeOpen {
            guard canSendComposeDraft else { return }
            target = .compose
        } else {
            guard !hasAnyModalOpen, let thread = activeThread, thread.id == openThreadId,
                  thread.summary.source != .orca,
                  (m365Auth.signedIn || inMemoryMode),
                  !isSending(threadId: thread.id),
                  hasText(draftText) else { return }
            target = .reply(threadId: thread.id)
        }
        // Otherwise the keys 1 to 3 would be typed into the message behind the picker.
        NSApp?.keyWindow?.makeFirstResponder(nil)
        withAnimation(DreamMotion.modalEnter) { sendLaterTarget = target }
    }

    func closeSendLater() {
        withAnimation(DreamMotion.modalExit) { sendLaterTarget = nil }
    }

    var canSendComposeDraft: Bool {
        guard m365Auth.signedIn || inMemoryMode else { return false }
        if composeDraft.isForward {
            return composeDraft.to.contains("@") && !(composeDraft.forwardMessageId ?? "").isEmpty
        }
        guard !composeDraft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        if composeDraft.channel == .outlook {
            return composeDraft.to.contains("@")
        }
        if composeDraft.teamsMode == .newDM {
            return composeDraft.teamsDMRecipient.contains("@")
        }
        return !composeDraft.teamsThreadId.isEmpty && !isSending(threadId: composeDraft.teamsThreadId)
    }

    public func discardComposeDraft() {
        composeDraft = heldComposeDrafts.popLast() ?? ComposeDraft()
        closeCompose()
    }

    /// Sends what is in the New Message / Forward window. The draft comes back on undo or failed delivery.
    public func sendComposeDraft() async {
        let draft = composeDraft
        let body = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard draft.isForward || !body.isEmpty else { return }
        composeDraft = ComposeDraft()
        closeCompose()
        let queued: Bool
        if draft.isForward {
            queued = await forwardOutlookEmail(draft)
        } else {
            switch draft.channel {
            case .outlook:
                queued = await sendNewOutlookEmail(draft)
            case .teams:
                if draft.teamsMode == .newDM {
                    let email = draft.teamsDMRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
                    let matchedName = knownContacts.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame })?.name ?? email
                    queued = await sendNewTeamsDM(recipientEmail: email, recipientName: matchedName, text: body)
                } else {
                    queued = await sendComposedTeamsMessage(threadId: draft.teamsThreadId, text: body)
                }
            }
        }
        if !queued { returnComposeDraft(draft) }
    }

    /// Puts an unsent message back without touching anything written since.
    private func returnComposeDraft(_ draft: ComposeDraft) {
        if composeDraft.isEmpty {
            composeDraft = draft
        } else if composeDraft != draft {
            heldComposeDrafts.append(draft)
        }
    }

    /// Brings an edited or undone draft to the front of New Message, parking any existing draft safely.
    func promoteToComposeDraft(_ draft: ComposeDraft) {
        if !composeDraft.isEmpty && composeDraft != draft {
            heldComposeDrafts.append(composeDraft)
        }
        heldComposeDrafts.removeAll { $0 == draft }
        composeDraft = draft
    }

    public func openForwardCompose(for thread: ThreadDetail? = nil) {
        let summary: InboxRowSummary?
        if let thread, thread.summary.source == .outlook {
            summary = thread.summary
        } else if let active = activeThread, active.summary.source == .outlook {
            summary = active.summary
        } else if let targetId = resolveTargetThreadId(explicit: nil),
                  let row = allWorkRows.first(where: { $0.id == targetId && $0.source == .outlook }) {
            summary = row
        } else {
            summary = nil
        }
        guard let target = summary else { return }
        dismissAllOverlays()
        rebuildKnownContacts()
        if composeDraft.forwardSourceThreadId != target.id {
            if !composeDraft.isEmpty {
                heldComposeDrafts.append(composeDraft)
            }
            var draft = ComposeDraft()
            draft.channel = .outlook
            let rawSubj = target.title
            draft.subject = rawSubj.lowercased().hasPrefix("fwd:") ? rawSubj : "Fwd: \(rawSubj)"
            draft.forwardSourceThreadId = target.id
            draft.forwardMessageId = target.externalId
            composeDraft = draft
        }
        withAnimation(DreamMotion.modalEnter) {
            isComposeOpen = true
        }
    }

    private func clearEmptyForwardIfNeeded() {
        if composeDraft.isForward && composeDraft.isEmpty {
            composeDraft = heldComposeDrafts.popLast() ?? ComposeDraft()
        }
    }

    public func closeCompose() {
        clearEmptyForwardIfNeeded()
        withAnimation(DreamMotion.modalExit) {
            isComposeOpen = false
        }
    }

    private func rebuildKnownContacts() {
        var map: [String: ColleagueContact] = [:]
        for c in knownContacts { map[c.id] = c }
        for row in allWorkRows where row.source == .outlook || row.source == .teams {
            if let target = row.recipientTarget, target.contains("@"), !target.contains(",") {
                let c = ColleagueContact(name: row.senderName, email: target)
                map[c.id] = c
            }
        }
        knownContacts = map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func searchComposeContacts(query: String) {
        peopleSearchTask?.cancel()
        peopleSearchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 220_000_000)
            guard !Task.isCancelled, let self else { return }
            let fetched = await self.m365MCP.searchPeople(query: query)
            guard !Task.isCancelled, !fetched.isEmpty else { return }
            await MainActor.run {
                var map: [String: ColleagueContact] = [:]
                for c in self.knownContacts { map[c.id] = c }
                for c in fetched { map[c.id] = c }
                self.knownContacts = map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            }
        }
    }

    private func addressList(_ field: String) -> [String] {
        field.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Returns whether the email was queued.
    @discardableResult
    private func sendNewOutlookEmail(_ draft: ComposeDraft) async -> Bool {
        guard await m365MCP.isSignedIn() else {
            showToast(ToastPayload(message: "Sign in to Microsoft 365 in Connections to send email", isError: true))
            return false
        }
        let to = addressList(draft.to)
        let cc = addressList(draft.cc)
        let body = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLabel = to.first ?? "Recipient"
        let mcp = self.m365MCP
        showKeyHUD("⌘↵", "Sending in 5s")
        let mailTempId = "compose-mail-\(UUID().uuidString)"
        let actionId = UUID().uuidString
        pendingSends.append(.init(actionId: actionId, targetLabel: targetLabel, content: .compose(draft)))
        guard let action = try? await outboxEngine.enqueue(
            id: actionId,
            threadId: mailTempId,
            source: .outlook,
            targetLabel: targetLabel,
            body: body,
            originalDraft: nil,
            performDelivery: { _ in
                await mcp.sendNewOutlookMail(to: to, cc: cc, subject: draft.subject, body: body)
            },
            onResult: { [weak self] completedAction, result in
                await MainActor.run {
                    guard let self else { return }
                    self.finishPendingSend(actionId: completedAction.id)
                    if result.delivered {
                        self.showToast(ToastPayload(message: result.message))
                        Task { await self.syncM365(silent: true) }
                    } else {
                        self.failedSendCount += 1
                        self.returnComposeDraft(draft)
                        self.showToast(ToastPayload(message: "Not sent: \(result.message). Press C to get it back", isError: true))
                        NotificationBridge.shared.postNotSent(to: targetLabel, reason: result.message, threadId: nil)
                    }
                }
            }
        ) else {
            finishPendingSend(actionId: actionId)
            showToast(ToastPayload(message: "Couldn't queue the email", isError: true))
            return false
        }
        await saveDraftsNow()
        showToast(ToastPayload(message: "Sending email to \(targetLabel) in 5s…", isPendingOutbox: true, undoActionId: action.id))
        return true
    }

    /// Sends a Teams message directly from Quick Compose (`C`) without overwriting any existing draft for that chat.
    /// Returns whether the message was queued.
    @discardableResult
    public func sendComposedTeamsMessage(threadId: String, text: String) async -> Bool {
        guard allWorkRows.contains(where: { $0.id == threadId }),
              let detail = try? await database.fetchThreadDetail(id: threadId) else {
            showToast(ToastPayload(message: "Conversation not found — sync and try again", isError: true))
            return false
        }
        if destination == .inbox || destination == .teams {
            await openThread(id: threadId)
        }
        return await enqueueHumanReply(thread: detail, text: text, replyAll: false, clearComposerDraft: false) != nil
    }

    // MARK: - Teams Channels Subscription

    public func loadAvailableTeamsChannels(forceRefresh: Bool = false) async {
        guard await m365MCP.isSignedIn() else { return }
        isLoadingChannels = true
        let fetched = (try? await m365MCP.fetchAvailableTeamsChannels(forceRefresh: forceRefresh)) ?? []
        let subIds = await m365MCP.subscribedChannelIds()
        isLoadingChannels = false
        availableTeamsChannels = fetched
        subscribedChannelIds = subIds
    }

    public func toggleTeamsChannelSubscription(_ channel: TeamsChannelDescriptor) async {
        let currentlySub = subscribedChannelIds.contains(channel.id)
        await m365MCP.setChannelSubscribed(channel, subscribed: !currentlySub)
        subscribedChannelIds = await m365MCP.subscribedChannelIds()
        showToast(ToastPayload(message: currentlySub ? "Unsubscribed from #\(channel.displayName)" : "Subscribed to #\(channel.displayName) · syncing…"))
        await syncM365(silent: true)
    }

    public func toggleInlineFilter() {
        guard (destination == .inbox && openThreadId == nil) || isSplitChannelDestination else { return }
        inlineFilterActive.toggle()
        if !inlineFilterActive {
            inlineFilterQuery = ""
            unreadOnlyFilter = false
            applyLocalFilter()
            if isSplitChannelDestination { ensureSplitSelection() }
        }
    }

    public func applyQuickLabel(row: InboxRowSummary, folderId: String?, rememberRule: Bool) async {
        closeQuickLabelPicker()
        await assignThread(row.id, toFolder: folderId)

        guard rememberRule, let folderId, let candidate = SmartLabelEngine.recommendedRule(for: row) else {
            return
        }
        let rule = FolderRule(
            folderId: folderId,
            matchKind: candidate.matchKind,
            matchValue: candidate.matchValue,
            displayLabel: candidate.displayLabel
        )
        try? await database.saveFolderRule(rule)

        // Immediately backfill matching existing conversations (Gmail "Also apply to matching conversations")
        let updatedRules = (try? await database.fetchFolderRules()) ?? [rule]
        var backfilled = 0
        for item in allWorkRows where item.id != row.id && item.folderId == nil {
            if SmartLabelEngine.matchFolderId(for: item, rules: [rule]) == folderId {
                try? await database.assignFolder(threadId: item.id, folderId: folderId)
                backfilled += 1
            }
        }
        folderRules = updatedRules
        if backfilled > 0 {
            invalidateDetailCache()
            await reloadAll()
        }
        if let fname = folderName(for: folderId) {
            let extra = backfilled > 0 ? " (+\(backfilled) matching)" : ""
            let preposition = candidate.matchKind == "sender" ? "messages from" : "messages in"
            showToast(ToastPayload(message: "Labeled \"\(fname)\"\(extra) · auto-labeling future \(preposition) \(candidate.displayLabel)"))
        }
    }

    public func createAndApplyQuickLabel(row: InboxRowSummary, name: String, rememberRule: Bool) async {
        guard let created = await createFolder(name: name) else { return }
        await applyQuickLabel(row: row, folderId: created.id, rememberRule: rememberRule)
    }

    public func deleteFolderRule(id: String) async {
        try? await database.deleteFolderRule(id: id)
        await reloadAll()
        showToast(ToastPayload(message: "Removed auto-label rule"))
    }

    public func countForSource(_ source: SourceKind) -> Int {
        inboxRowsPool.filter { $0.bucket == activeBucket && $0.source == source }.count
    }

    /// Filtered Orca sessions based on calm filter pill (`Active`, `Needs reply`, `Working`, `All`).
    public var filteredOrcaSessions: [InboxRowSummary] {
        let now = Date()
        return orcaSessions.filter { s in
            switch orcaAgentFilter {
            case .active:
                return s.agentState == .working
                    || s.agentState == .blocked
                    || s.replyState == .needsYourReply
                    || now.timeIntervalSince(s.updatedAt) < 12 * 3600
            case .needsReply:
                return s.replyState == .needsYourReply || s.agentState == .blocked
            case .working:
                return s.agentState == .working
            case .all:
                return true
            }
        }
    }

    /// Exact Orca sidebar project grouping.
    public var groupedOrcaProjects: [GroupedOrcaProject] {
        let sessions = filteredOrcaSessions
        var byProject: [String: [InboxRowSummary]] = [:]
        for s in sessions {
            let key = s.projectName ?? s.channelOrWorkspace ?? "Other"
            byProject[key, default: []].append(s)
        }

        var orderedNames: [String] = []
        var seen = Set<String>()
        for proj in orcaProjects {
            if byProject[proj.name] != nil {
                orderedNames.append(proj.name)
                seen.insert(proj.name)
            }
        }
        for key in byProject.keys.sorted() where !seen.contains(key) {
            orderedNames.append(key)
        }

        return orderedNames.compactMap { name in
            guard let list = byProject[name], !list.isEmpty else { return nil }
            let sorted = list.sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                let lActive = (lhs.agentState == .working || lhs.agentState == .blocked) ? 2 : (lhs.replyState == .needsYourReply ? 1 : 0)
                let rActive = (rhs.agentState == .working || rhs.agentState == .blocked) ? 2 : (rhs.replyState == .needsYourReply ? 1 : 0)
                if lActive != rActive { return lActive > rActive }
                return lhs.updatedAt > rhs.updatedAt
            }
            return GroupedOrcaProject(id: name, name: name, sessions: sorted)
        }.sorted { lhs, rhs in
            let lHasActive = lhs.workingCount > 0 || lhs.needsReplyCount > 0
            let rHasActive = rhs.workingCount > 0 || rhs.needsReplyCount > 0
            if lHasActive != rHasActive { return lHasActive }
            let lMax = lhs.sessions.first?.updatedAt ?? .distantPast
            let rMax = rhs.sessions.first?.updatedAt ?? .distantPast
            return lMax > rMax
        }
    }

    public func setOrcaFilter(_ filter: OrcaAgentFilter) {
        orcaAgentFilter = filter
        // When browsing `All`, auto-collapse quiet idle projects so 30+ historical tabs stay calm and scannable
        if filter == .all {
            let groups = groupedOrcaProjects
            var quiet: Set<String> = []
            for (idx, group) in groups.enumerated() {
                if idx > 0 && group.workingCount == 0 && group.needsReplyCount == 0 {
                    quiet.insert(group.name)
                }
            }
            collapsedProjectNames = quiet
        } else {
            collapsedProjectNames.removeAll()
        }
        if let selected = selectedOrcaSessionId,
           !filteredOrcaSessions.contains(where: { $0.id == selected }) {
            selectedOrcaSessionId = filteredOrcaSessions.first?.id
        }
        if selectedOrcaSessionId == nil && destination == .agents && orcaViewMode == .agentChats {
            closeThread()
        }
        if let target = unifiedReplyTargetId,
           !filteredOrcaSessions.contains(where: { $0.id == target }) {
            unifiedReplyTargetId = filteredOrcaSessions.first?.id
        } else if unifiedReplyTargetId == nil {
            unifiedReplyTargetId = filteredOrcaSessions.first?.id
        }
    }

    public func toggleProjectCollapsed(_ projectName: String) {
        if collapsedProjectNames.contains(projectName) {
            collapsedProjectNames.remove(projectName)
        } else {
            collapsedProjectNames.insert(projectName)
        }
    }

    // MARK: - Local-First Reload (<2ms SQLite read, diff-gated to prevent SwiftUI stutter)

    public func reloadAll() async {
        // Wake any due time-based Snoozed items automatically
        if let woken = try? await database.wakeDueSnoozedThreads(), !woken.isEmpty {
            for wid in woken { invalidateDetailCache(id: wid) }
            showToast(ToastPayload(message: woken.count == 1 ? "1 snoozed thread returned to Needs reply" : "\(woken.count) snoozed threads returned to Needs reply"))
        }

        let includePersonal = await connectorRegistry.hasAnyPersonalConnectorEnabled()
        if hasPersonalConnector != includePersonal { hasPersonalConnector = includePersonal }

        let nextConnectors = await connectorRegistry.allHealth()
        if connectors != nextConnectors { connectors = nextConnectors }

        let fetchedAll = (try? await database.fetchSummaries(includePersonal: includePersonal)) ?? []
        if fetchedAll != allWorkRows {
            allWorkRows = fetchedAll
        }

        let nextOrca = fetchedAll.filter { $0.source == .orca }
        if nextOrca != orcaSessions {
            orcaSessions = nextOrca
        }

        if selectedOrcaSessionId == nil || !nextOrca.contains(where: { $0.id == selectedOrcaSessionId }) {
            selectedOrcaSessionId = filteredOrcaSessions.first?.id ?? nextOrca.first?.id
        }
        if unifiedReplyTargetId == nil || !nextOrca.contains(where: { $0.id == unifiedReplyTargetId }) {
            unifiedReplyTargetId = filteredOrcaSessions.first?.id ?? nextOrca.first?.id
        }

        let fetchedFolders = (try? await database.fetchFolders()) ?? []
        if fetchedFolders != folders { folders = fetchedFolders }
        if let selectedFolderId, !fetchedFolders.contains(where: { $0.id == selectedFolderId }) {
            self.selectedFolderId = nil
        }

        let fetchedFolderRules = (try? await database.fetchFolderRules()) ?? []
        if fetchedFolderRules != folderRules { folderRules = fetchedFolderRules }

        applyLocalFilter()

        // Keep currently open thread detail fresh after sync, undo, snooze, star, label, or triage mutations.
        if let openId = openThreadId,
           let refreshed = try? await database.fetchThreadDetail(id: openId),
           refreshed != activeThread {
            cacheDetail(refreshed)
            activeThread = refreshed
        }

        NotificationBridge.shared.updateDockBadge(count: needsYouCount, enabled: dockBadgeEnabled)

        if !alertsLiveSince.isEmpty && !inMemoryMode {
            notifyNewHighSignalRows(fetchedAll)
        }

        let rules = (try? await database.fetchTriageRules()) ?? []
        if rules != triageRules { triageRules = rules }
    }

    private func notifyNewHighSignalRows(_ rows: [InboxRowSummary]) {
        let important = AlertPolicy.rowsToAlert(rows, seen: &knownNotifiedRowStamps, liveSince: &alertsLiveSince)
        NotificationBridge.shared.postHighSignalAlerts(for: important, enabled: notificationsEnabled)
    }

    public func applyLocalFilter() {
        let pool: [InboxRowSummary]
        if destination == .teams {
            pool = allWorkRows.filter { $0.source == .teams && $0.bucket == activeBucket }
        } else if destination == .outlook {
            pool = allWorkRows.filter { $0.source == .outlook && $0.bucket == activeBucket }
        } else if starredOnlyFilter {
            pool = allWorkRows.filter { $0.isStarred }
        } else if let selectedFolderId {
            pool = allWorkRows.filter { $0.folderId == selectedFolderId }
        } else {
            pool = inboxRowsPool.filter { $0.bucket == activeBucket }
        }

        let q = inlineFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = pool.filter { row in
            if pendingRemovedThreadIds.contains(row.id) { return false }
            if destination == .inbox, let source = activeSourceFilter, row.source != source { return false }
            if let scope = activeScopeFilter, row.scope != scope { return false }
            if unreadOnlyFilter && !row.isUnread { return false }
            if !q.isEmpty {
                let hay = "\(row.senderName) \(row.channelOrWorkspace ?? "") \(row.projectName ?? "") \(row.title) \(row.preview)".lowercased()
                if !hay.contains(q) { return false }
            }
            return true
        }
        if filtered != rows {
            rows = filtered
        }
        let ordered = visibleOrderedRows
        if let cur = selectedThreadId, let idx = ordered.firstIndex(where: { $0.id == cur }) {
            selectedRowIndex = idx
        } else if let first = ordered.first {
            selectedRowIndex = 0
            selectedThreadId = first.id
        } else {
            selectedRowIndex = 0
            selectedThreadId = nil
        }
    }

    // MARK: - Drafts That Survive Quitting

    private var currentDrafts: UnsentDrafts {
        var replies = unsentDrafts
        if let open = activeThread, open.id == openThreadId {
            let text = open.summary.source == .orca ? agentReplyText : draftText
            replies[open.id] = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
        }
        return UnsentDrafts(
            replies: replies,
            unifiedComposer: unifiedComposerText,
            compose: ([composeDraft] + heldComposeDrafts.reversed()).filter { !$0.isEmpty },
            inFlight: pendingSends,
            scheduled: scheduledMessages
        )
    }

    /// Saves shortly after the user stops typing.
    private func scheduleDraftSave() {
        guard didRestoreDrafts else { return }
        draftSaveTask?.cancel()
        draftSaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self?.saveDraftsNow()
        }
    }

    func saveDraftsNow() async {
        // Saving before the stored drafts are loaded would erase them.
        guard didRestoreDrafts,
              let data = try? JSONEncoder().encode(currentDrafts),
              let json = String(data: data, encoding: .utf8) else { return }
        draftRevision += 1
        try? await database.saveUnsentDrafts(json: json, revision: draftRevision)
    }

    func restoreDraftsFromDisk() async {
        guard !didRestoreDrafts else { return }
        let saved = await database.loadUnsentDrafts()
            .flatMap { try? JSONDecoder().decode(UnsentDrafts.self, from: Data($0.utf8)) } ?? UnsentDrafts()

        var notSent: [String] = []
        var unconfirmed: [String] = []
        var returned: [UnsentDrafts.InFlight] = []
        for message in saved.inFlight {
            switch await database.outboxStatus(id: message.actionId) {
            case .dispatched, .cancelled:
                continue
            case .sending:
                if case .outlookMutation = message.content {
                    try? await database.updateOutboxStatus(id: message.actionId, status: .failed)
                    continue
                }
                unconfirmed.append(message.targetLabel)
            case .pendingGrace, .failed, nil:
                if case .outlookMutation = message.content {
                    try? await database.updateOutboxStatus(id: message.actionId, status: .failed)
                    continue
                }
                notSent.append(message.targetLabel)
            }
            try? await database.updateOutboxStatus(id: message.actionId, status: .failed)
            returned.append(message)
        }

        unsentDrafts.merge(saved.replies) { current, _ in current }
        if unifiedComposerText.isEmpty { unifiedComposerText = saved.unifiedComposer }
        saved.compose.first.map(returnComposeDraft)
        saved.compose.dropFirst().reversed().forEach(returnComposeDraft)
        scheduledMessages = saved.scheduled ?? []
        returned.forEach { returnToDrafts($0.content) }
        didRestoreDrafts = true
        await saveDraftsNow()

        if let target = unconfirmed.first {
            showToast(ToastPayload(
                message: "Copycat closed while sending to \(target). Check if it arrived. Your text is back as a draft",
                isError: true
            ))
        } else if let target = notSent.first {
            showToast(ToastPayload(
                message: notSent.count == 1
                    ? "Your message to \(target) wasn't sent. It's back as a draft"
                    : "\(notSent.count) messages weren't sent. They're back as drafts",
                isError: true
            ))
        }
    }

    var hasMessagesInFlight: Bool { !pendingSends.isEmpty || !sendingThreadIds.isEmpty }

    /// Settles every unsent message before the app quits. Returns false if it should stay open.
    func prepareToQuit(
        deliveryTimeout: TimeInterval = 20,
        confirmScheduled: @MainActor ([ScheduledMessage]) async -> Bool = { _ in true },
        ask: @MainActor ([String]) async -> QuitChoice
    ) async -> Bool {
        let failuresBefore = failedSendCount
        // Pause all in-grace outbox countdowns BEFORE any modal prompt so nothing sends while the user reads alerts.
        let waiting = await outboxEngine.pauseAll()
        if !scheduledMessages.isEmpty, await !confirmScheduled(scheduledMessages) {
            await outboxEngine.resumeAll()
            return false
        }
        let mutationActionIds = Set(pendingSends.compactMap { send -> String? in
            if case .outlookMutation = send.content { return send.actionId }
            return nil
        })
        let messageWaiting = waiting.filter { !mutationActionIds.contains($0.id) }
        let mutationWaiting = waiting.filter { mutationActionIds.contains($0.id) }

        if !messageWaiting.isEmpty {
            switch await ask(messageWaiting.map(\.targetLabel)) {
            case .stay:
                await outboxEngine.resumeAll()
                return false
            case .keepAsDrafts:
                for action in waiting {
                    guard let send = pendingSends.first(where: { $0.actionId == action.id }),
                          await outboxEngine.cancel(actionId: action.id) else { continue }
                    finishPendingSend(actionId: action.id)
                    returnToDrafts(send.content)
                }
            case .sendNow:
                // Only flush actual unsent messages; safely cancel undoable Outlook delete/archive mutations so nothing disappears unexpectedly.
                for action in mutationWaiting {
                    guard let send = pendingSends.first(where: { $0.actionId == action.id }),
                          await outboxEngine.cancel(actionId: action.id) else { continue }
                    finishPendingSend(actionId: action.id)
                    returnToDrafts(send.content)
                }
                for action in messageWaiting { await outboxEngine.sendNow(actionId: action.id) }
            }
        } else if !mutationWaiting.isEmpty {
            // Never delete or move an Outlook email behind the user's back on quit while it is still undoable.
            for action in mutationWaiting {
                guard let send = pendingSends.first(where: { $0.actionId == action.id }),
                      await outboxEngine.cancel(actionId: action.id) else { continue }
                finishPendingSend(actionId: action.id)
                returnToDrafts(send.content)
            }
        }

        // A delivery that had already begun gets time to finish. If it doesn't, the next launch says so.
        let deadline = Date().addingTimeInterval(deliveryTimeout)
        while hasMessagesInFlight && Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        await saveDraftsNow()
        await database.checkpointWAL()
        return failedSendCount == failuresBefore
    }

    // MARK: - Sub-Millisecond Thread Hydration + Live Working-Agent Auto-Terminal

    private func saveCurrentUnsentDraft() {
        // While a thread is still loading, the composer does not hold its draft yet — saving now would erase it.
        guard let prevId = openThreadId, let thread = activeThread, thread.id == prevId else { return }
        let isAgent = thread.summary.source == .orca
        let current = isAgent ? agentReplyText : draftText
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            unsentDrafts.removeValue(forKey: prevId)
        } else {
            unsentDrafts[prevId] = current
        }
    }

    public func openThread(id: String, forceLoad: Bool = false, markingRead: Bool = true) async {
        if !forceLoad && openThreadId == id && activeThread?.id == id {
            if markingRead {
                await markShownThreadRead(id)
            }
            return
        }
        let isSwitchingThread = (openThreadId != id || activeThread?.id != id)
        if isSwitchingThread {
            saveCurrentUnsentDraft()
            replyDrafter.cancel()
            sendLaterTarget = nil
            // Reset per-agent inspector tabs, git diff, and composer whenever switching active thread.
            activeAgentTab = .chat
            activeWorktreeDiff = nil
            selectedDiffFilePath = nil
            isLoadingWorktreeDiff = false
            composerExpanded = false
            outlookReplyAll = unsentReplyAll.contains(id)
            isSwappingThreadDraft = true
            agentReplyText = ""
            draftText = ""
            isSwappingThreadDraft = false
        }
        activeTerminalPollTask?.cancel()
        threadHydrationTask?.cancel()
        openThreadId = id
        selectedThreadId = id
        activeThreadAttachments = []
        isHydratingThread = false

        // 1. Instant <0.5ms swap from bounded RAM cache when warm
        var needsDraft = isSwitchingThread
        if let cached = detailCache[id] {
            activeThread = cached
            if needsDraft {
                isSwappingThreadDraft = true
                restoreDraft(for: cached)
                isSwappingThreadDraft = false
                needsDraft = false
            }
        }

        let wasUnread = allWorkRows.first(where: { $0.id == id })?.isUnread ?? false
        guard var detail = try? await database.fetchThreadDetail(id: id) else { return }
        // Stale-load guard: if the user switched threads or pressed Esc during the async read, discard stale result
        // and leave a skipped-past thread unread.
        guard openThreadId == id else { return }

        if markingRead { detail.summary.isUnread = false }
        cacheDetail(detail)
        activeThread = detail
        if let idx = visibleOrderedRows.firstIndex(where: { $0.id == id }) {
            selectedRowIndex = idx
        }
        if needsDraft {
            isSwappingThreadDraft = true
            restoreDraft(for: detail)
            isSwappingThreadDraft = false
        }

        if markingRead {
            try? await database.markRead(threadId: id)
            if let idx = allWorkRows.firstIndex(where: { $0.id == id }), allWorkRows[idx].isUnread {
                allWorkRows[idx].isUnread = false
                applyLocalFilter()
            }
        }
        guard openThreadId == id else { return }

        // 2. For Orca sessions that are actively working OR have no assistant summary yet,
        //    auto-expand & stream cleaned terminal output so the right pane is NEVER a blank void!
        let hasAssistantReply = detail.messages.contains { !$0.isFromUser }
        let shouldAutoShowTerminal = detail.summary.source == .orca
            && detail.summary.orcaTerminalId != nil
            && (detail.summary.agentState == .working || !hasAssistantReply)
        showRawTerminal = shouldAutoShowTerminal

        if shouldAutoShowTerminal {
            Task { [weak self] in
                await self?.loadTerminalOutputIfNeeded(for: detail)
            }
            if detail.summary.agentState == .working {
                startLiveTerminalPolling(threadId: id, handle: detail.summary.orcaTerminalId!)
            }
        }

        // 3. Debounced, cancellable lazy background hydration of full Outlook body/To/CC/Attachments or latest Teams messages
        if detail.summary.source == .outlook, let msgId = detail.summary.externalId, await m365MCP.isSignedIn() {
            guard openThreadId == id else { return }
            let sessionEpoch = m365SessionEpoch
            let missingExpectedAttachments = detail.summary.hasAttachments && cachedMailAttachments[msgId] == nil
            let hasBody = !(detail.messages.first?.body.isEmpty ?? true)
            let alreadyHydrated = !forceLoad && hydratedOutlookMailIds.contains(msgId) && hasBody && !missingExpectedAttachments
            if alreadyHydrated {
                activeThreadAttachments = cachedMailAttachments[msgId] ?? []
                if wasUnread && markingRead {
                    threadHydrationTask = Task { [weak self] in
                        try? await Task.sleep(nanoseconds: 120_000_000)
                        guard !Task.isCancelled, let self, self.openThreadId == id, self.m365SessionEpoch == sessionEpoch else { return }
                        await self.m365MCP.markOutlookMailRead(messageId: msgId, isRead: true)
                    }
                }
            } else {
                isHydratingThread = true
                threadHydrationGeneration &+= 1
                let hydrationGen = threadHydrationGeneration
                threadHydrationTask = Task { [weak self] in
                    defer {
                        if let self, self.openThreadId == id, self.threadHydrationGeneration == hydrationGen {
                            self.isHydratingThread = false
                        }
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled, let self, self.openThreadId == id, self.m365SessionEpoch == sessionEpoch else { return }
                    if wasUnread && markingRead {
                        await self.m365MCP.markOutlookMailRead(messageId: msgId, isRead: true)
                    }
                    guard !Task.isCancelled, self.openThreadId == id, self.m365SessionEpoch == sessionEpoch else { return }
                    let payload = try? await self.m365MCP.fetchFullMailDetail(messageId: msgId)
                    guard !Task.isCancelled, self.m365SessionEpoch == sessionEpoch else { return }
                    if let payload {
                        if let fullBody = payload.body, !fullBody.isEmpty, let firstMsgId = detail.messages.first?.id {
                            try? await self.database.updateMessageBody(messageId: firstMsgId, body: fullBody)
                        }
                        try? await self.database.updateMailMetadata(
                            threadId: id,
                            toSummary: payload.toSummary,
                            ccSummary: payload.ccSummary,
                            hasAttachments: !payload.attachments.isEmpty || (payload.attachmentsLoadFailed && detail.summary.hasAttachments)
                        )
                        guard !Task.isCancelled, self.m365SessionEpoch == sessionEpoch else { return }
                        // Only mark fully hydrated when body succeeded AND attachment listing didn't fail.
                        if payload.body != nil && !payload.attachmentsLoadFailed {
                            if self.hydratedOutlookMailIds.count >= 60 {
                                self.hydratedOutlookMailIds.removeAll(keepingCapacity: true)
                                self.cachedMailAttachments.removeAll(keepingCapacity: true)
                            }
                            self.hydratedOutlookMailIds.insert(msgId)
                            self.cachedMailAttachments[msgId] = payload.attachments
                        }
                        if let refreshed = try? await self.database.fetchThreadDetail(id: id),
                           self.m365SessionEpoch == sessionEpoch {
                            self.cacheDetail(refreshed)
                            if self.openThreadId == id {
                                self.activeThread = refreshed
                                self.activeThreadAttachments = payload.attachments
                            }
                        }
                    }
                }
            }
        } else if detail.summary.source == .teams, let extId = detail.summary.externalId, await m365MCP.isSignedIn() {
            guard openThreadId == id else { return }
            let sessionEpoch = m365SessionEpoch
            let isPreviewOnly = detail.messages.count <= 1
            let hasNewerActivity = lastTeamsHydrationAt[id].map { detail.summary.updatedAt > $0 } ?? true
            let recentlyHydrated = !forceLoad
                && !isPreviewOnly
                && !hasNewerActivity
                && (lastTeamsHydrationAt[id].map { Date().timeIntervalSince($0) < 20 } ?? false)
            if !recentlyHydrated {
                if isPreviewOnly {
                    isHydratingThread = true
                }
                threadHydrationGeneration &+= 1
                let hydrationGen = threadHydrationGeneration
                threadHydrationTask = Task { [weak self] in
                    defer {
                        if let self, self.openThreadId == id, self.threadHydrationGeneration == hydrationGen {
                            self.isHydratingThread = false
                        }
                    }
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard !Task.isCancelled, let self, self.openThreadId == id, self.m365SessionEpoch == sessionEpoch else { return }
                    let freshMsgs: [MessageItem]?
                    if detail.summary.recipientType == "channel" {
                        let parts = extId.split(separator: "|").map(String.init)
                        if parts.count >= 2 {
                            freshMsgs = try? await self.m365MCP.fetchLatestChannelMessages(teamId: parts[0], channelId: parts[1], threadId: id)
                        } else {
                            freshMsgs = nil
                        }
                    } else {
                        freshMsgs = try? await self.m365MCP.fetchLatestTeamsMessages(chatId: extId, threadId: id)
                    }
                    guard !Task.isCancelled, self.m365SessionEpoch == sessionEpoch, let freshMsgs, !freshMsgs.isEmpty else { return }
                    if self.lastTeamsHydrationAt.count >= 40 {
                        self.lastTeamsHydrationAt.removeAll(keepingCapacity: true)
                    }
                    self.lastTeamsHydrationAt[id] = Date()
                    try? await self.database.replaceMessages(threadId: id, messages: freshMsgs)
                    if let refreshed = try? await self.database.fetchThreadDetail(id: id),
                       self.m365SessionEpoch == sessionEpoch {
                        self.cacheDetail(refreshed)
                        if self.openThreadId == id { self.activeThread = refreshed }
                    }
                }
            }
        }
    }

    private func startLiveTerminalPolling(threadId: String, handle: String) {
        activeTerminalPollTask?.cancel()
        activeTerminalPollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 3_500_000_000)
                guard !Task.isCancelled, let self else { break }
                let shouldPoll = await MainActor.run {
                    self.destination == .agents
                        && self.orcaViewMode == .agentChats
                        && self.openThreadId == threadId
                        && (self.showRawTerminal || self.activeAgentTab == .terminal)
                        && !self.isWindowOccluded
                        && (self.activeThread?.summary.agentState == .working || self.activeThread?.summary.replyState == .working)
                }
                guard shouldPoll else { break }
                if let tail = await self.orcaBridge.readTerminal(handle: handle, limit: 80) {
                    let previousTail = await MainActor.run { self.activeThread?.rawTerminalTail }
                    if tail != previousTail {
                        try? await self.database.updateTerminalTail(threadId: threadId, tail: tail)
                        if let refreshed = try? await self.database.fetchThreadDetail(id: threadId) {
                            await MainActor.run {
                                self.cacheDetail(refreshed)
                                if self.openThreadId == threadId {
                                    self.activeThread = refreshed
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    public func loadTerminalOutputIfNeeded(for thread: ThreadDetail) async {
        guard let handle = thread.summary.orcaTerminalId, !handle.isEmpty else { return }
        isLoadingTerminal = true
        let tail = await orcaBridge.readTerminal(handle: handle, limit: 80)
        isLoadingTerminal = false
        if let tail {
            try? await database.updateTerminalTail(threadId: thread.id, tail: tail)
            if let refreshed = try? await database.fetchThreadDetail(id: thread.id) {
                cacheDetail(refreshed)
                if activeThread?.id == thread.id {
                    activeThread = refreshed
                }
            }
        }
    }

    private func restoreDraft(for detail: ThreadDetail) {
        if let saved = unsentDrafts[detail.id], !saved.isEmpty {
            if detail.summary.source == .orca {
                agentReplyText = saved
            } else {
                draftText = saved
            }
        } else if let drafted = detail.draftedReply, !drafted.isEmpty, detail.summary.source != .orca {
            draftText = drafted
        }
    }

    public func closeThread() {
        saveCurrentUnsentDraft()
        replyDrafter.cancel()
        sendLaterTarget = nil
        activeTerminalPollTask?.cancel()
        threadHydrationTask?.cancel()
        openThreadId = nil
        activeThread = nil
        draftText = ""
        agentReplyText = ""
        composerExpanded = false
    }

    public func stepThread(delta: Int) async {
        // Support crisp J/K / ↑↓ stepping in Agents view as well as Inbox / Teams / Outlook
        if destination == .agents {
            await stepOrcaSession(delta: delta)
            return
        }
        let ordered = visibleOrderedRows
        guard !ordered.isEmpty else { return }
        let currentIdx = selectedThreadId.flatMap { id in ordered.firstIndex(where: { $0.id == id }) } ?? selectedRowIndex
        let next = max(0, min(ordered.count - 1, currentIdx + delta))
        if next == currentIdx && selectedThreadId == ordered[next].id {
            return
        }
        selectedRowIndex = next
        selectedThreadId = ordered[next].id
        if openThreadId != nil || isSplitChannelDestination {
            await openThread(id: ordered[next].id)
        }
    }

    public func stepOrcaSession(delta: Int) async {
        let visibleList: [InboxRowSummary]
        if orcaViewMode == .agentChats {
            visibleList = groupedOrcaProjects.flatMap { group in
                collapsedProjectNames.contains(group.name) ? [] : group.sessions
            }
        } else {
            visibleList = filteredOrcaSessions
        }
        guard !visibleList.isEmpty else { return }

        let currentId = orcaViewMode == .agentChats ? selectedOrcaSessionId : effectiveUnifiedReplyTargetId
        let currentIdx = visibleList.firstIndex(where: { $0.id == currentId }) ?? 0
        let nextIdx = max(0, min(visibleList.count - 1, currentIdx + delta))
        if nextIdx == currentIdx && currentId == visibleList[nextIdx].id {
            return
        }
        let nextSession = visibleList[nextIdx]

        if orcaViewMode == .agentChats {
            selectedOrcaSessionId = nextSession.id
            await openThread(id: nextSession.id)
        } else {
            unifiedReplyTargetId = nextSession.id
        }
    }

    // MARK: - Triage Actions (Done E, Mute L, Snooze H, Promote, Persistent Undo Z)

    private func advanceAfterClosingCurrentThread() async {
        let ordered = visibleOrderedRows
        if destination == .inbox || isSplitChannelDestination {
            if let nextRow = ordered[safe: selectedRowIndex] ?? ordered.first {
                selectedThreadId = nextRow.id
                // Done from a notification moves on too, but nobody has seen the next message yet.
                await openThread(id: nextRow.id, markingRead: inMemoryMode || NSApp.isActive)
            } else {
                selectedThreadId = nil
                closeThread()
            }
        }
    }

    public func markDone(threadId: String? = nil, allowRemoteArchive: Bool = true) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let current = allWorkRows.first(where: { $0.id == id }) else { return }

        if allowRemoteArchive && current.source == .outlook && archiveOutlookOnDone && m365Auth.signedIn {
            await archiveOutlookEmail(threadId: id)
            return
        }

        let previousBucket = current.bucket
        pushUndo(.bucket(threadId: id, previousBucket: previousBucket, hadSnoozeUntil: current.snoozeUntil))
        await markShownThreadRead(id)
        try? await database.updateBucket(threadId: id, bucket: .closed, hiddenReason: nil)
        invalidateDetailCache(id: id)
        clearedTodayCount += 1
        showKeyHUD("E", "Done")
        showToast(ToastPayload(message: "Marked done", undoBucketRestore: (id, previousBucket)))

        let wasOpen = openThreadId == id
        await reloadAll()
        if wasOpen {
            await advanceAfterClosingCurrentThread()
        }
    }

    // MARK: - Direct Write into Outlook & Teams (Delete, Archive, Move Folder, Forward, New Teams DM)

    public func loadOutlookMailFolders(forceRefresh: Bool = false) async {
        guard m365Auth.signedIn else { return }
        isLoadingMailFolders = true
        let fetched = await m365MCP.fetchOutlookMailFolders(forceRefresh: forceRefresh)
        isLoadingMailFolders = false
        if !fetched.isEmpty {
            outlookMailFolders = fetched
        }
    }

    public func deleteOutlookEmail(threadId: String? = nil) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let row = allWorkRows.first(where: { $0.id == id }),
              row.source == .outlook else { return }
        await enqueueOutlookDirectMutation(
            row: row,
            hudKey: "⌘⌫",
            hudLabel: "Deleting",
            pendingToast: "Deleting \"\(row.title.prefix(34))\" in Outlook in 5s…",
            perform: { mcp, msgId in
                await mcp.deleteOutlookMail(messageId: msgId, subject: row.title)
            }
        )
    }

    public func archiveOutlookEmail(threadId: String? = nil) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let row = allWorkRows.first(where: { $0.id == id }),
              row.source == .outlook else { return }
        await enqueueOutlookDirectMutation(
            row: row,
            hudKey: "⇧E",
            hudLabel: "Archiving",
            pendingToast: "Archiving in Outlook in 5s…",
            perform: { mcp, msgId in
                await mcp.moveOutlookMail(messageId: msgId, destinationId: "archive", destinationLabel: "Archive")
            }
        )
    }

    public func moveOutlookEmail(threadId: String, destinationId: String, destinationLabel: String) async {
        guard let row = allWorkRows.first(where: { $0.id == threadId }),
              row.source == .outlook else { return }
        await enqueueOutlookDirectMutation(
            row: row,
            hudKey: nil,
            hudLabel: destinationLabel,
            pendingToast: "Moving to \(destinationLabel) in Outlook in 5s…",
            perform: { mcp, msgId in
                await mcp.moveOutlookMail(messageId: msgId, destinationId: destinationId, destinationLabel: destinationLabel)
            }
        )
    }

    private func enqueueOutlookDirectMutation(
        row: InboxRowSummary,
        hudKey: String?,
        hudLabel: String,
        pendingToast: String,
        perform: @escaping @Sendable (M365MCPClient, String) async -> ExternalDeliveryResult
    ) async {
        guard !sendingThreadIds.contains(row.id) else {
            showToast(ToastPayload(message: "An action is already pending for this email", isError: true))
            return
        }
        guard await m365MCP.isSignedIn() else {
            showToast(ToastPayload(message: "Sign in to Microsoft 365 in Connections first", isError: true))
            return
        }
        guard let msgId = row.externalId, !msgId.isEmpty else {
            showToast(ToastPayload(message: "Missing Outlook message ID — sync first", isError: true))
            return
        }

        sendingThreadIds.insert(row.id)
        pendingRemovedThreadIds.insert(row.id)
        let wasOpen = (openThreadId == row.id)
        applyLocalFilter()
        if wasOpen {
            await advanceAfterClosingCurrentThread()
        }
        if let hudKey {
            showKeyHUD(hudKey, hudLabel)
        }

        let mcp = self.m365MCP
        let threadId = row.id
        let db = self.database
        let actionId = UUID().uuidString
        pendingSends.append(.init(
            actionId: actionId,
            targetLabel: row.title,
            content: .outlookMutation(threadId: threadId)
        ))
        if let action = try? await outboxEngine.enqueue(
            id: actionId,
            threadId: threadId,
            source: .outlook,
            targetLabel: row.title,
            body: hudLabel,
            originalDraft: nil,
            performDelivery: { _ in
                await perform(mcp, msgId)
            },
            onResult: { [weak self] completed, result in
                if result.delivered {
                    try? await db.deleteThread(id: threadId)
                }
                await MainActor.run {
                    guard let self else { return }
                    if result.delivered {
                        self.recentlyDeletedThreadIds[threadId] = Date()
                        self.invalidateDetailCache(id: threadId)
                        self.clearedTodayCount += 1
                    } else {
                        self.failedSendCount += 1
                    }
                    self.pendingRemovedThreadIds.remove(threadId)
                    self.finishPendingSend(actionId: completed.id)
                    if result.delivered {
                        Task {
                            await self.reloadAll()
                            self.showToast(ToastPayload(message: result.message))
                        }
                    } else {
                        self.applyLocalFilter()
                        self.showToast(ToastPayload(message: "Outlook write failed: \(result.message)", isError: true))
                    }
                }
            }
        ) {
            await saveDraftsNow()
            showToast(ToastPayload(
                message: pendingToast,
                isPendingOutbox: true,
                undoActionId: action.id
            ))
        } else {
            finishPendingSend(actionId: actionId)
            pendingRemovedThreadIds.remove(threadId)
            applyLocalFilter()
            showToast(ToastPayload(message: "Could not schedule Outlook action", isError: true))
        }
    }

    @discardableResult
    public func forwardOutlookEmail(_ draft: ComposeDraft) async -> Bool {
        guard await m365MCP.isSignedIn() else {
            showToast(ToastPayload(message: "Sign in to Microsoft 365 in Connections to forward email", isError: true))
            return false
        }
        guard let threadId = draft.forwardSourceThreadId,
              let msgId = draft.forwardMessageId, !msgId.isEmpty else {
            showToast(ToastPayload(message: "Missing Outlook message ID", isError: true))
            return false
        }
        let to = addressList(draft.to)
        guard !to.isEmpty else {
            showToast(ToastPayload(message: "Add at least one valid recipient email address", isError: true))
            return false
        }
        let comment = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetLabel = to.first ?? "Recipient"
        let mcp = self.m365MCP
        showKeyHUD("⌘↵", "Forwarding in 5s")
        let actionId = UUID().uuidString
        pendingSends.append(.init(
            actionId: actionId,
            targetLabel: targetLabel,
            content: .compose(draft)
        ))
        guard let action = try? await outboxEngine.enqueue(
            id: actionId,
            threadId: "forward-\(threadId)",
            source: .outlook,
            targetLabel: targetLabel,
            body: comment,
            originalDraft: nil,
            performDelivery: { _ in
                await mcp.forwardOutlookMail(messageId: msgId, to: to, comment: comment)
            },
            onResult: { [weak self] completed, result in
                await MainActor.run {
                    guard let self else { return }
                    self.finishPendingSend(actionId: completed.id)
                    if result.delivered {
                        self.showToast(ToastPayload(message: result.message))
                    } else {
                        self.failedSendCount += 1
                        self.returnComposeDraft(draft)
                        self.showToast(ToastPayload(message: "Not forwarded: \(result.message). Press C to get it back", isError: true))
                        NotificationBridge.shared.postNotSent(to: targetLabel, reason: result.message, threadId: threadId)
                    }
                }
            }
        ) else {
            finishPendingSend(actionId: actionId)
            showToast(ToastPayload(message: "Couldn't queue the forward", isError: true))
            return false
        }
        await saveDraftsNow()
        showToast(ToastPayload(
            message: "Forwarding to \(targetLabel) in 5s…",
            isPendingOutbox: true,
            undoActionId: action.id
        ))
        return true
    }

    public func forwardOutlookEmail(sourceThread: ThreadDetail, to: [String], comment: String) async {
        var draft = ComposeDraft()
        draft.channel = .outlook
        let rawSubj = sourceThread.summary.title
        draft.subject = rawSubj.lowercased().hasPrefix("fwd:") ? rawSubj : "Fwd: \(rawSubj)"
        draft.to = to.joined(separator: ", ")
        draft.body = comment
        draft.forwardSourceThreadId = sourceThread.id
        draft.forwardMessageId = sourceThread.summary.externalId
        if !(await forwardOutlookEmail(draft)) {
            returnComposeDraft(draft)
        }
    }

    @discardableResult
    public func sendNewTeamsDM(recipientEmail: String, recipientName: String, text: String) async -> Bool {
        guard await m365MCP.isSignedIn() else {
            showToast(ToastPayload(message: "Sign in to Microsoft 365 in Connections to send on Teams", isError: true))
            return false
        }
        let cleanEmail = recipientEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleanEmail.contains("@") else {
            showToast(ToastPayload(message: "Enter a colleague's work email address", isError: true))
            return false
        }
        let label = recipientName.isEmpty ? cleanEmail : recipientName
        let mcp = self.m365MCP
        showKeyHUD("⌘↵", "Sending in 5s")
        let actionId = UUID().uuidString
        pendingSends.append(.init(
            actionId: actionId,
            targetLabel: label,
            content: .newTeamsDM(recipientEmail: cleanEmail, recipientName: label, text: text)
        ))
        guard let action = try? await outboxEngine.enqueue(
            id: actionId,
            threadId: "new-teams-dm-\(UUID().uuidString)",
            source: .teams,
            targetLabel: label,
            body: text,
            originalDraft: nil,
            performDelivery: { _ in
                await mcp.createAndSendTeamsDM(recipientEmail: cleanEmail, recipientName: label, text: text)
            },
            onResult: { [weak self] completed, result in
                await MainActor.run {
                    guard let self else { return }
                    self.finishPendingSend(actionId: completed.id)
                    if result.delivered {
                        self.showToast(ToastPayload(message: result.message))
                        Task { await self.syncM365(silent: true) }
                    } else {
                        self.failedSendCount += 1
                        self.returnToDrafts(.newTeamsDM(recipientEmail: cleanEmail, recipientName: label, text: text))
                        self.showToast(ToastPayload(message: "Not sent: \(result.message). Press C to get it back", isError: true))
                        NotificationBridge.shared.postNotSent(to: label, reason: result.message, threadId: nil)
                    }
                }
            }
        ) else {
            finishPendingSend(actionId: actionId)
            showToast(ToastPayload(message: "Couldn't queue the Teams DM", isError: true))
            return false
        }
        await saveDraftsNow()
        showToast(ToastPayload(
            message: "Sending Teams DM to \(label) in 5s…",
            isPendingOutbox: true,
            undoActionId: action.id
        ))
        return true
    }

    // MARK: - Fluid UI Live Engine (`~/.config/copycat/ui.json`) & Local Maintainer Agent

    private func loadInitialFluidUIConfig() {
        let url = FluidUIConfig.configFileURL
        if let loaded = FluidUIConfig.loadFromDisk(url: url) {
            fluidUI = loaded
            DreamFont.activeChoice = loaded.fontFamily
            DreamFont.activeScale = loaded.textScale.multiplier
            lastFluidConfigModDate = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        } else if !FileManager.default.fileExists(atPath: url.path) {
            fluidUI.saveToDisk(url: url)
            lastFluidConfigModDate = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
        }
    }

    public func reloadFluidUIFromDiskIfChanged() {
        guard !inMemoryMode else { return }
        let url = FluidUIConfig.configFileURL
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modDate = attrs[.modificationDate] as? Date else { return }
        if let last = lastFluidConfigModDate, modDate <= last { return }
        lastFluidConfigModDate = modDate
        if let loaded = FluidUIConfig.loadFromDisk(url: url), loaded != fluidUI {
            fluidUI = loaded
            DreamFont.activeChoice = loaded.fontFamily
            DreamFont.activeScale = loaded.textScale.multiplier
            fluidUIVersion &+= 1
            showToast(ToastPayload(message: "Adapted Fluid UI from ui.json"))
        }
    }

    public func applyFluidUI(_ next: FluidUIConfig, toast: String? = nil) {
        fluidUI = next
        DreamFont.activeChoice = next.fontFamily
        DreamFont.activeScale = next.textScale.multiplier
        fluidUIVersion &+= 1
        if !inMemoryMode {
            next.saveToDisk()
            lastFluidConfigModDate = (try? FileManager.default.attributesOfItem(atPath: FluidUIConfig.configFileURL.path)[.modificationDate]) as? Date
        }
        if let toast {
            showToast(ToastPayload(message: toast))
        }
    }

    public func resetFluidUI() {
        applyFluidUI(.default, toast: "Reset Fluid UI to defaults")
    }

    public func openFluidUICustomizer() {
        dismissAllOverlays()
        withAnimation(DreamMotion.modalEnter) {
            isFluidUIModalOpen = true
        }
    }

    public func closeFluidUICustomizer() {
        withAnimation(DreamMotion.modalExit) {
            isFluidUIModalOpen = false
        }
    }

    /// Applies instant local token adaptations for any matching plain-English request (`<1ms`, zero rebuild).
    @discardableResult
    public func applyFluidPrompt(_ prompt: String) -> [String] {
        let parsed = fluidUI.applyingNaturalLanguage(prompt)
        if let requestedTheme = parsed.requestedTheme {
            themeMode = requestedTheme
        }
        if !parsed.changes.isEmpty {
            applyFluidUI(parsed.config, toast: "Fluid UI updated: \(parsed.changes.joined(separator: " · "))")
        }
        return parsed.changes
    }

    public func buildMaintainerAgentPrompt(request: String) -> String {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        return """
        Copycat local UI customization request:
        "\(trimmed)"

        Live token file (hot-reloaded with zero rebuild):
        ~/.config/copycat/ui.json

        If this needs SwiftUI layout/component changes beyond ui.json:
        - Tokens & typography: Sources/SingleWorkspaceApp/Theme/DreamTokens.swift
        - Sidebar & shell: Sources/SingleWorkspaceApp/Views/RootShellView.swift
        - Inbox list & rows: Sources/SingleWorkspaceApp/Views/InboxListView.swift
        - Teams / Outlook split view: Sources/SingleWorkspaceApp/Views/ChannelSplitView.swift
        - Thread reader & composer: Sources/SingleWorkspaceApp/Views/ThreadDetailView.swift
        - Orca Agents view: Sources/SingleWorkspaceApp/Views/OrcaAgentsView.swift

        Preserve Copycat's strict invariants: pure Swift 6 + SwiftUI + AppKit, <50 MB idle RAM, Light + Dark parity, zero auto-send.
        Verify with `./scripts/test.sh && ./scripts/bundle-app.sh`.
        """
    }

    public func copyMaintainerPrompt(request: String) {
        let prompt = buildMaintainerAgentPrompt(request: request)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(prompt, forType: .string)
        showToast(ToastPayload(message: "Copied Maintainer Agent prompt — paste into Claude Code, Codex, or Antigravity"))
    }

    public func launchMaintainerAgent(request: String, agent: OrcaSpawnAgentChoice = .claude) async {
        let trimmed = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let fullPrompt = buildMaintainerAgentPrompt(request: trimmed)

        // Find the local Copycat repo in Orca if Orca is actively running and repo is registered
        let copycatRepo = orcaRuntimeConnected ? orcaProjects.first {
            let n = $0.name.lowercased()
            let p = $0.path.lowercased()
            return n.contains("copycat") || n.contains("single-workspace") || p.contains("copycat") || p.contains("single-workspace")
        } : nil
        if let repo = copycatRepo {
            closeFluidUICustomizer()
            let base = OrcaBridge.sanitizeWorktreeSlug(String(trimmed.prefix(18)))
            let suffix = String(UUID().uuidString.prefix(4)).lowercased()
            let slug = base.isEmpty ? "ui-tweak-\(suffix)" : "ui-\(base)-\(suffix)"
            await spawnNewOrcaAgent(
                repoId: repo.id,
                name: slug,
                agent: agent,
                prompt: fullPrompt,
                comment: "Fluid UI tweak: \(String(trimmed.prefix(64)))"
            )
        } else {
            copyMaintainerPrompt(request: trimmed)
            closeFluidUICustomizer()
        }
    }

    public func snoozeLater(threadId: String? = nil) async {
        guard let id = resolveTargetThreadId(explicit: threadId),
              let current = allWorkRows.first(where: { $0.id == id }) else { return }

        let previousBucket = current.bucket
        pushUndo(.bucket(threadId: id, previousBucket: previousBucket, hadSnoozeUntil: current.snoozeUntil))
        await markShownThreadRead(id)
        try? await database.updateBucket(threadId: id, bucket: .hidden, hiddenReason: "Muted by you")
        invalidateDetailCache(id: id)
        clearedTodayCount += 1
        showKeyHUD("L", "Muted")
        showToast(ToastPayload(message: "Moved to Muted", undoBucketRestore: (id, previousBucket)))

        let wasOpen = openThreadId == id
        await reloadAll()
        if wasOpen {
            await advanceAfterClosingCurrentThread()
        }
    }

    public func promoteToNeedsYou(threadId: String) async {
        try? await database.updateBucket(threadId: threadId, bucket: .needsYou, hiddenReason: nil, markRead: false)
        invalidateDetailCache(id: threadId)
        showToast(ToastPayload(message: "Moved to Needs reply"))
        await reloadAll()
    }

    // MARK: - REAL External Delivery (Teams / Outlook via OAuth 2.1 MCP, Orca via `orca terminal send`)
    // Strict zero-fake-send rule: NEVER marks a message delivered unless the real API / CLI confirms it.

    public func sendHumanReply() async {
        guard let thread = activeThread, thread.id == openThreadId else { return }
        let useReplyAll = outlookReplyAll
        _ = await enqueueHumanReply(thread: thread, text: draftText, replyAll: useReplyAll, clearComposerDraft: true)
    }

    /// Queues `text` for exactly `thread`, whatever the user opens in the meantime.
    /// Returns the outbox action ID if queued, or nil otherwise.
    @discardableResult
    func enqueueHumanReply(
        thread: ThreadDetail,
        text: String,
        replyAll: Bool,
        clearComposerDraft: Bool
    ) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // Synchronous per-thread reentrancy lock BEFORE any await prevents double-send on rapid ⌘↵ / double-click.
        guard !sendingThreadIds.contains(thread.id) else {
            showToast(ToastPayload(message: "A message is already sending to this conversation", isError: true))
            return nil
        }
        sendingThreadIds.insert(thread.id)

        if thread.summary.source == .teams || thread.summary.source == .outlook {
            guard await m365MCP.isSignedIn() else {
                sendingThreadIds.remove(thread.id)
                showToast(ToastPayload(message: "Sign in to Microsoft 365 in Connections to send", isError: true))
                return nil
            }
            guard let extId = thread.summary.externalId, !extId.isEmpty else {
                sendingThreadIds.remove(thread.id)
                showToast(ToastPayload(message: "Missing external conversation ID — refresh sync first", isError: true))
                return nil
            }
        }

        let targetLabel = thread.summary.channelOrWorkspace ?? thread.summary.senderName
        let original = thread.draftedReply
        let threadSummary = thread.summary
        let mcp = self.m365MCP

        // Clear only the text being sent; another draft in this thread or composer stays put.
        if clearComposerDraft {
            if activeThread?.id == thread.id && draftText == text {
                draftText = ""
                outlookReplyAll = false
            }
            if unsentDrafts[thread.id] == text {
                unsentDrafts.removeValue(forKey: thread.id)
            }
            replyDrafter.forget(thread.id)
        }
        await markShownThreadRead(thread.id)
        showKeyHUD("⌘↵", "Sending in 5s")

        let actionId = UUID().uuidString
        pendingSends.append(.init(
            actionId: actionId,
            targetLabel: targetLabel,
            content: .reply(threadId: thread.id, text: trimmed, replyAll: replyAll)
        ))

        guard let action = try? await outboxEngine.enqueue(
            id: actionId,
            threadId: thread.id,
            source: thread.summary.source,
            targetLabel: targetLabel,
            body: trimmed,
            originalDraft: original,
            performDelivery: { _ in
                switch threadSummary.source {
                case .teams:
                    if threadSummary.recipientType == "channel" {
                        let parts = (threadSummary.recipientTarget ?? threadSummary.externalId ?? "").split(separator: "|").map(String.init)
                        let teamId = parts[safe: 0] ?? ""
                        let channelId = parts[safe: 1] ?? ""
                        let replyMsgId = parts[safe: 2]
                        return await mcp.sendTeamsChannelMessage(
                            teamId: teamId,
                            channelId: channelId,
                            replyToMessageId: replyMsgId,
                            channelLabel: targetLabel,
                            text: trimmed
                        )
                    }
                    return await mcp.sendTeamsMessage(
                        chatId: threadSummary.externalId ?? "",
                        recipientType: threadSummary.recipientType ?? "chat",
                        recipientTarget: threadSummary.recipientTarget ?? targetLabel,
                        text: trimmed
                    )
                case .outlook:
                    return await mcp.replyToOutlookMail(
                        messageId: threadSummary.externalId ?? "",
                        comment: trimmed,
                        replyAll: replyAll
                    )
                default:
                    return ExternalDeliveryResult(delivered: false, message: "\(threadSummary.source.fullConnectorName) sending is not yet connected")
                }
            },
            onResult: { [weak self] completedAction, result in
                if result.delivered, let db = await MainActor.run(body: { self?.database }) {
                    let sentMsg = MessageItem(
                        id: result.serverMessageId ?? "sent-\(UUID().uuidString)",
                        threadId: threadSummary.id,
                        authorName: "You",
                        isFromUser: true,
                        body: trimmed,
                        timestamp: Date()
                    )
                    try? await db.appendMessage(sentMsg, clearDraft: true)
                    try? await db.updateReplyState(
                        threadId: threadSummary.id,
                        replyState: .youReplied,
                        bucket: .inProgress,
                        preview: "You: \(trimmed)"
                    )
                }
                await MainActor.run {
                    guard let self else { return }
                    self.finishPendingSend(actionId: completedAction.id)
                    if result.delivered {
                        self.unsentReplyAll.remove(threadSummary.id)
                        self.lastTeamsHydrationAt.removeValue(forKey: threadSummary.id)
                        self.invalidateDetailCache(id: threadSummary.id)
                        self.clearedTodayCount += 1
                        Task {
                            await self.reloadAll()
                            self.showToast(ToastPayload(message: result.message))
                        }
                    } else {
                        self.failedSendCount += 1
                        self.returnReplyText(trimmed, threadId: threadSummary.id, replyAll: replyAll)
                        self.showToast(ToastPayload(message: "Not sent: \(result.message)", isError: true))
                        NotificationBridge.shared.postNotSent(
                            to: targetLabel, reason: result.message, threadId: threadSummary.id
                        )
                    }
                }
            }
        ) else {
            finishPendingSend(actionId: actionId)
            if clearComposerDraft {
                returnReplyText(trimmed, threadId: thread.id, replyAll: replyAll)
            }
            showToast(ToastPayload(message: "Could not enqueue reply", isError: true))
            return nil
        }

        await saveDraftsNow()
        showToast(ToastPayload(
            message: "Sending to \(targetLabel) in 5s…",
            isPendingOutbox: true,
            undoActionId: action.id
        ))
        return action.id
    }

    /// Gives unsent text back to its conversation, above anything typed there since.
    func returnReplyText(_ text: String, threadId: String, replyAll: Bool) {
        func merged(with current: String) -> String {
            current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? text : "\(text)\n\n\(current)"
        }
        if openThreadId == threadId && activeThread?.id == threadId {
            draftText = merged(with: draftText)
            outlookReplyAll = replyAll
        } else {
            unsentDrafts[threadId] = merged(with: unsentDrafts[threadId] ?? "")
            if replyAll { unsentReplyAll.insert(threadId) }
        }
    }

    private func finishPendingSend(actionId: String) {
        guard let index = pendingSends.firstIndex(where: { $0.actionId == actionId }) else { return }
        let finished = pendingSends.remove(at: index)
        NotificationBridge.shared.removeSending(actionId: actionId)
        let releasedThreadId: String?
        switch finished.content {
        case .reply(let threadId, _, _), .outlookMutation(let threadId):
            releasedThreadId = threadId
        case .compose, .forward, .newTeamsDM:
            releasedThreadId = nil
        }
        if let threadId = releasedThreadId {
            let stillSending = pendingSends.contains {
                switch $0.content {
                case .reply(threadId, _, _), .outlookMutation(threadId): return true
                default: return false
                }
            }
            if !stillSending { sendingThreadIds.remove(threadId) }
        }
        Task { await self.saveDraftsNow() }
    }

    func returnToDrafts(_ content: UnsentDrafts.InFlight.Content) {
        switch content {
        case .reply(let threadId, let text, let replyAll):
            returnReplyText(text, threadId: threadId, replyAll: replyAll)
        case .compose(let draft):
            returnComposeDraft(draft)
        case .outlookMutation(let threadId):
            pendingRemovedThreadIds.remove(threadId)
            applyLocalFilter()
        case .forward(let threadId, let to, let comment):
            var draft = ComposeDraft()
            draft.channel = .outlook
            draft.to = to.joined(separator: ", ")
            draft.body = comment
            draft.forwardSourceThreadId = threadId
            if let row = allWorkRows.first(where: { $0.id == threadId }) {
                draft.forwardMessageId = row.externalId
                draft.subject = row.title.lowercased().hasPrefix("fwd:") ? row.title : "Fwd: \(row.title)"
            }
            returnComposeDraft(draft)
        case .newTeamsDM(let email, _, let text):
            var draft = ComposeDraft()
            draft.channel = .teams
            draft.teamsMode = .newDM
            draft.teamsDMRecipient = email
            draft.body = text
            returnComposeDraft(draft)
        }
    }

    private func cancelSend(_ send: UnsentDrafts.InFlight) async {
        guard !cancellingActionIds.contains(send.actionId) else { return }
        cancellingActionIds.insert(send.actionId)
        defer { cancellingActionIds.remove(send.actionId) }

        showKeyHUD("Z", "Undo")
        guard await outboxEngine.cancel(actionId: send.actionId) else {
            showToast(ToastPayload(message: "Too late to undo — already sending to \(send.targetLabel)"))
            return
        }
        finishPendingSend(actionId: send.actionId)
        switch send.content {
        case .compose(let draft):
            promoteToComposeDraft(draft)
            openCompose()
            showToast(ToastPayload(message: "Not sent. Your message to \(send.targetLabel) is back as a draft"))
        case .newTeamsDM(let email, _, let text):
            var draft = ComposeDraft()
            draft.channel = .teams
            draft.teamsMode = .newDM
            draft.teamsDMRecipient = email
            draft.body = text
            promoteToComposeDraft(draft)
            openCompose()
            showToast(ToastPayload(message: "Not sent. Your message to \(send.targetLabel) is back as a draft"))
        case .forward(let threadId, let to, let comment):
            var draft = ComposeDraft()
            draft.channel = .outlook
            draft.to = to.joined(separator: ", ")
            draft.body = comment
            draft.forwardSourceThreadId = threadId
            if let row = allWorkRows.first(where: { $0.id == threadId }) {
                draft.forwardMessageId = row.externalId
                draft.subject = row.title.lowercased().hasPrefix("fwd:") ? row.title : "Fwd: \(row.title)"
            }
            promoteToComposeDraft(draft)
            openCompose()
            showToast(ToastPayload(message: "Not forwarded. Your draft to \(send.targetLabel) is back"))
        case .outlookMutation:
            returnToDrafts(send.content)
            showToast(ToastPayload(message: "Cancelled — email kept in Outlook"))
        case .reply:
            returnToDrafts(send.content)
            showToast(ToastPayload(message: "Not sent. Your message to \(send.targetLabel) is back as a draft"))
        }
    }

    func undoSend(actionId: String) async {
        guard let send = pendingSends.first(where: { $0.actionId == actionId }) else {
            showToast(ToastPayload(message: "Too late to undo"))
            return
        }
        await cancelSend(send)
    }

    /// Goes through the same undo window as any other reply. Text that can't be sent is kept as a draft.
    func sendReplyInBackground(_ text: String, threadId: String, replyAll: Bool = false) async {
        guard let thread = try? await database.fetchThreadDetail(id: threadId) else {
            var draft = ComposeDraft()
            draft.channel = threadId.hasPrefix("outlook-") ? .outlook : .teams
            draft.body = text
            returnComposeDraft(draft)
            showToast(ToastPayload(message: "Not sent: the conversation is no longer in Copycat. Press C to get your text back", isError: true))
            NotificationBridge.shared.postNotSent(
                to: "this conversation", reason: "It's no longer in Copycat", threadId: threadId
            )
            return
        }
        let recipient = thread.summary.channelOrWorkspace ?? thread.summary.senderName

        if thread.summary.source == .teams || thread.summary.source == .outlook {
            guard await waitForSignIn(), thread.summary.externalId?.isEmpty == false else {
                returnReplyText(text, threadId: threadId, replyAll: replyAll)
                let reason = "Sign in to Microsoft 365 in Connections to send"
                showToast(ToastPayload(message: "Not sent: \(reason)", isError: true))
                NotificationBridge.shared.postNotSent(to: recipient, reason: reason, threadId: threadId)
                return
            }
        }

        if let actionId = await enqueueHumanReply(thread: thread, text: text, replyAll: replyAll, clearComposerDraft: false) {
            NotificationBridge.shared.postSending(to: recipient, threadId: threadId, actionId: actionId)
        } else {
            returnReplyText(text, threadId: threadId, replyAll: replyAll)
            NotificationBridge.shared.postNotSent(
                to: recipient, reason: "The message couldn't be queued", threadId: threadId
            )
        }
    }

    /// Copycat may have been launched by this message; coalesce on the shared Keychain restore task (zero polling).
    private func waitForSignIn() async -> Bool {
        if !inMemoryMode {
            await m365MCP.restoreStoredSession()
        }
        return await m365MCP.isSignedIn()
    }

    func sendComposeInBackground(_ draft: ComposeDraft, recipient: String) async {
        let signedIn = await waitForSignIn()
        if signedIn {
            if draft.isForward {
                if await forwardOutlookEmail(draft) { return }
            } else if draft.channel == .teams {
                if draft.teamsMode == .newDM {
                    let email = draft.teamsDMRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
                    if await sendNewTeamsDM(recipientEmail: email, recipientName: recipient, text: draft.body) { return }
                } else if let thread = try? await database.fetchThreadDetail(id: draft.teamsThreadId),
                          await enqueueHumanReply(thread: thread, text: draft.body, replyAll: false, clearComposerDraft: false) != nil {
                    return
                }
            } else if await sendNewOutlookEmail(draft) {
                return
            }
        }
        returnComposeDraft(draft)
        let reason = signedIn ? "The message couldn't be queued" : "Sign in to Microsoft 365 in Connections to send"
        showToast(ToastPayload(message: "Not sent to \(recipient): \(reason). Press C to get it back", isError: true))
        NotificationBridge.shared.postNotSent(to: recipient, reason: reason, threadId: nil)
    }

    /// The toast's own Undo button reverses what that toast describes.
    public func undoFromToast(_ toast: ToastPayload) async {
        guard let actionId = toast.undoActionId else {
            await undoLastTriage()
            return
        }
        if let send = pendingSends.first(where: { $0.actionId == actionId }) {
            await cancelSend(send)
        } else {
            showToast(ToastPayload(message: "Too late to undo"))
        }
    }

    @discardableResult
    public func sendAgentReply(threadId: String, text: String, origin: AgentSendOrigin = .agentChat) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard !sendingThreadIds.contains(threadId) else {
            showToast(ToastPayload(message: "Already sending a prompt to this agent", isError: true))
            return false
        }
        sendingThreadIds.insert(threadId)

        guard let detail = try? await database.fetchThreadDetail(id: threadId) else {
            sendingThreadIds.remove(threadId)
            return false
        }

        let sessionLabel = detail.summary.title
        switch origin {
        case .agentChat:
            agentReplyText = ""
            unsentDrafts.removeValue(forKey: threadId)
            composerExpanded = false
        case .unifiedFlow:
            unifiedComposerText = ""
            composerExpanded = false
        case .handoff:
            break
        }

        let result = await orcaBridge.sendReply(
            terminalHandle: detail.summary.orcaTerminalId,
            sessionName: sessionLabel,
            text: trimmed
        )
        sendingThreadIds.remove(threadId)

        if result.delivered {
            let userMsg = MessageItem(
                id: "msg-you-\(UUID().uuidString)",
                threadId: threadId,
                authorName: "You",
                isFromUser: true,
                body: trimmed,
                timestamp: Date()
            )
            try? await database.appendMessage(userMsg, clearDraft: false)
            try? await database.updateReplyState(
                threadId: threadId,
                replyState: .working,
                bucket: .inProgress,
                preview: "You: \(trimmed)"
            )
            invalidateDetailCache(id: threadId)
            showKeyHUD("⌘↵", "Sent to \(sessionLabel)")
            showToast(ToastPayload(message: result.message))

            await reloadAll()
            if openThreadId == threadId, let handle = activeThread?.summary.orcaTerminalId {
                showRawTerminal = true
                startLiveTerminalPolling(threadId: threadId, handle: handle)
            }

            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                await self?.syncOrcaLive(silent: true)
            }
            return true
        } else {
            failedSendCount += 1
            switch origin {
            case .agentChat:
                if openThreadId == threadId && agentReplyText.isEmpty {
                    agentReplyText = trimmed
                } else if unsentDrafts[threadId] == nil {
                    unsentDrafts[threadId] = trimmed
                }
            case .unifiedFlow:
                if unifiedComposerText.isEmpty {
                    unifiedComposerText = trimmed
                }
            case .handoff:
                break
            }
            showToast(ToastPayload(message: "Not sent: \(result.message)", isError: true))
            return false
        }
    }

    public func interruptAgent(threadId: String) async {
        guard let detail = activeThread?.id == threadId ? activeThread : (try? await database.fetchThreadDetail(id: threadId)) else {
            return
        }
        let result = await orcaBridge.interruptTerminal(
            terminalHandle: detail.summary.orcaTerminalId,
            sessionName: detail.summary.title
        )
        showToast(ToastPayload(message: result.message, isError: !result.delivered))
        if result.delivered {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await self?.syncOrcaLive(silent: true)
                if let current = self?.activeThread, current.id == threadId {
                    await self?.loadTerminalOutputIfNeeded(for: current)
                }
            }
        }
    }

    public func undoLastAction() async {
        // A queued send can't be taken back later, so it comes before triage, whichever toast is showing.
        if let send = pendingSends.last(where: { !cancellingActionIds.contains($0.actionId) }) {
            await cancelSend(send)
            return
        }
        await undoLastTriage()
    }

    /// Pops the persistent 20-item undo stack (works even after the toast fades).
    private func undoLastTriage() async {
        guard let entry = undoStack.popLast() else { return }
        showKeyHUD("Z", "Undo")

        switch entry {
        case .bucket(let threadId, let previousBucket, let hadSnoozeUntil):
            if let hadSnoozeUntil, hadSnoozeUntil > Date() {
                try? await database.snoozeThread(threadId: threadId, until: hadSnoozeUntil)
            } else {
                try? await database.clearSnooze(threadId: threadId, restoreBucket: previousBucket)
            }
            invalidateDetailCache(id: threadId)
            clearedTodayCount = max(0, clearedTodayCount - 1)
            await reloadAll()
            showToast(ToastPayload(message: "Restored to \(previousBucket.label)"))
        case .star(let threadId, let previousStarred):
            try? await database.setStarred(threadId: threadId, isStarred: previousStarred)
            invalidateDetailCache(id: threadId)
            await reloadAll()
            showToast(ToastPayload(message: previousStarred ? "Restored star" : "Removed star"))
        case .folder(let threadId, let previousFolderId):
            try? await database.assignFolder(threadId: threadId, folderId: previousFolderId)
            invalidateDetailCache(id: threadId)
            await reloadAll()
            showToast(ToastPayload(message: "Restored label"))
        case .unread(let threadId, let previousUnread):
            try? await database.setUnread(threadId: threadId, isUnread: previousUnread)
            invalidateDetailCache(id: threadId)
            await reloadAll()
            showToast(ToastPayload(message: previousUnread ? "Restored unread" : "Restored read"))
        }
    }

    // MARK: - REAL Live Orca Discovery (`orca repo list`, `worktree ps`, `terminal list`)

    public func toggleOrcaViewMode() {
        // 0ms instant toggle for high-frequency keyboard shortcut (Emil Kowalski / Raycast rule)
        orcaViewMode = (orcaViewMode == .agentChats) ? .unifiedFlow : .agentChats
        showKeyHUD("⌘⇧O", orcaViewMode.label)
    }

    public func syncOrcaLive(silent: Bool = false, forceRefresh: Bool = false) async {
        guard !isSyncingOrca else { return }
        isSyncingOrca = true
        defer { isSyncingOrca = false }

        let snapshot = await orcaBridge.discoverLiveSnapshot(forceRefreshSlowLists: forceRefresh || !silent)
        orcaRuntimeConnected = snapshot.runtimeRunning
        syncOutcomes[.orca] = snapshot.runtimeRunning ? .updated : (snapshot.cliAvailable ? .notRunning : .notConnected)

        if snapshot.projects != orcaProjects {
            orcaProjects = snapshot.projects
        }
        if snapshot.gates != orcaPendingGates {
            orcaPendingGates = snapshot.gates
        }
        if snapshot.automations != orcaAutomations {
            orcaAutomations = snapshot.automations
        }

        var didMutateThreads = false
        if snapshot.runtimeRunning {
            let sessionsUnchanged = !forceRefresh && lastSyncedOrcaSessions == snapshot.sessions
            if !sessionsUnchanged {
                let fRules = (try? await database.fetchFolderRules()) ?? []
                let threadDetails = applyFolderRules(fRules, to: snapshot.sessions.map(Self.makeThreadDetail(from:)))
                try? await database.upsertThreads(threadDetails, preserveUserBucket: true, pruneSource: .orca)
                lastSyncedOrcaSessions = snapshot.sessions
                didMutateThreads = true
                // Refresh cached Orca entries cleanly
                for d in threadDetails {
                    if detailCache[d.id] != nil {
                        detailCache.removeValue(forKey: d.id)
                    }
                }
            }

            let workingCount = snapshot.sessions.filter { $0.state == .working }.count
            let projWord = snapshot.projects.count == 1 ? "project" : "projects"
            let sessWord = snapshot.sessions.count == 1 ? "live session" : "live sessions"
            let note = "\(snapshot.projects.count) \(projWord) · \(snapshot.sessions.count) \(sessWord)" + (workingCount > 0 ? " (\(workingCount) working)" : "")
            orcaStatusNote = note

            await connectorRegistry.updateHealth(ConnectorHealth(
                source: .orca,
                enabled: true,
                state: .live,
                subtitle: note,
                lastSyncedAt: Date(),
                itemCount: snapshot.sessions.count
            ))
            lastSyncedAt = Date()
        } else {
            lastSyncedOrcaSessions = nil
            let note = snapshot.errorMessage ?? "Open Orca to sync live agents"
            orcaStatusNote = note
            await connectorRegistry.updateHealth(ConnectorHealth(
                source: .orca,
                enabled: snapshot.cliAvailable,
                state: .disconnected,
                subtitle: note,
                lastSyncedAt: nil,
                itemCount: 0
            ))
        }

        if didMutateThreads || !silent || forceRefresh {
            await reloadAll()
        }
        if let openId = openThreadId, openId.hasPrefix("orca-pane-"),
           let refreshed = try? await database.fetchThreadDetail(id: openId),
           refreshed != activeThread {
            cacheDetail(refreshed)
            activeThread = refreshed
        }

        if !silent {
            let sessWord = snapshot.sessions.count == 1 ? "Orca session" : "Orca sessions"
            showToast(ToastPayload(
                message: snapshot.runtimeRunning ? "Synced \(snapshot.sessions.count) \(sessWord)" : orcaStatusNote,
                isError: !snapshot.runtimeRunning
            ))
        }
    }

    private static func makeThreadDetail(from s: DiscoveredOrcaSession) -> ThreadDetail {
        let bucket: InboxBucket
        switch s.state {
        case .working: bucket = .inProgress
        case .blocked, .waiting: bucket = .needsYou
        case .done, .later, .queued: bucket = .closed
        }

        let priority: ThreadPriority
        switch s.state {
        case .blocked: priority = .urgent
        case .working: priority = .high
        case .waiting: priority = .medium
        default: priority = .low
        }

        var msgs: [MessageItem] = []
        if let prompt = s.prompt, !prompt.isEmpty {
            msgs.append(MessageItem(
                id: "\(s.id)-prompt",
                threadId: s.id,
                authorName: "You",
                isFromUser: true,
                body: prompt,
                timestamp: s.lastActivityAt.addingTimeInterval(-1)
            ))
        }
        if let reply = s.lastAssistantMessage, !reply.isEmpty {
            msgs.append(MessageItem(
                id: "\(s.id)-reply",
                threadId: s.id,
                authorName: s.harness.displayName,
                isFromUser: false,
                isFromAgent: true,
                agentHarness: s.harness,
                body: reply,
                timestamp: s.lastActivityAt
            ))
        }

        let toolActivity: String? = (s.state == .working && s.toolName != nil)
            ? (s.toolInput.map { "\(s.toolName!): \($0.prefix(80))" } ?? s.toolName)
            : nil

        let whereLabel = "\(s.projectName) · \(s.branch ?? s.worktreeName) · \(s.harness.displayName)"

        return ThreadDetail(
            summary: InboxRowSummary(
                id: s.id,
                source: .orca,
                scope: .work,
                bucket: bucket,
                replyState: s.replyState,
                priority: priority,
                isUnread: s.isUnread,
                senderName: s.harness.displayName,
                channelOrWorkspace: s.projectName,
                projectName: s.projectName,
                title: s.tabTitle,
                preview: s.preview,
                whyBadge: s.state == .working ? "Working" : (s.replyState == .needsYourReply ? "Needs reply" : nil),
                agentHarness: s.harness,
                agentState: s.state,
                updatedAt: s.lastActivityAt,
                orcaWorkspaceId: s.worktreeId,
                orcaTerminalId: s.terminalHandle,
                branchName: s.branch,
                toolActivity: toolActivity,
                worktreePath: s.path.isEmpty ? nil : s.path,
                workspaceStatus: s.workspaceStatus,
                worktreeComment: s.worktreeComment,
                stateStartedAt: s.stateStartedAt,
                linkedIssueLabel: s.linkedIssueLabel,
                linkedIssueUrl: s.linkedIssueUrl,
                isPinned: s.isPinned,
                parentPaneKey: s.parentPaneKey
            ),
            whereLabel: whereLabel,
            statusCallout: toolActivity,
            messages: msgs
        )
    }

    public func openInOrca(terminalHandle: String?) async {
        let focused = await orcaBridge.focusTerminal(handle: terminalHandle)
        if !focused {
            showToast(ToastPayload(message: "Could not focus Orca tab", isError: true))
        }
    }

    // MARK: - Orca ADE Controls (Diff Review, Worktree Status/Comments, New Worktree Agent, Gates, Automations)

    public func selectAgentTab(_ tab: AgentDetailTab) {
        activeAgentTab = tab
        guard let thread = activeThread, thread.summary.source == .orca else { return }
        switch tab {
        case .chat:
            break
        case .diff:
            Task { await refreshActiveWorktreeDiff(force: activeWorktreeDiff == nil) }
        case .terminal:
            showRawTerminal = true
            Task { await loadTerminalOutputIfNeeded(for: thread) }
            if (thread.summary.agentState == .working || thread.summary.replyState == .working),
               let handle = thread.summary.orcaTerminalId {
                startLiveTerminalPolling(threadId: thread.id, handle: handle)
            }
        }
    }

    public func refreshActiveWorktreeDiff(force: Bool = true) async {
        guard let thread = activeThread, thread.summary.source == .orca else { return }
        guard let path = thread.summary.worktreePath, !path.isEmpty else {
            activeWorktreeDiff = OrcaWorktreeDiffSnapshot(
                worktreePath: "",
                branch: thread.summary.branchName,
                files: [],
                totalAdditions: 0,
                totalDeletions: 0,
                errorMessage: "No local git worktree path reported for this session."
            )
            return
        }
        if !force, let existing = activeWorktreeDiff, existing.worktreePath == path {
            return
        }
        isLoadingWorktreeDiff = true
        let targetId = thread.id
        let branch = thread.summary.branchName
        let snapshot = await orcaBridge.loadWorktreeDiff(path: path, branch: branch)
        guard openThreadId == targetId else { return }
        isLoadingWorktreeDiff = false
        activeWorktreeDiff = snapshot
        if selectedDiffFilePath == nil || !snapshot.files.contains(where: { $0.path == selectedDiffFilePath }) {
            selectedDiffFilePath = snapshot.files.first?.path
        }
    }

    /// Pre-fills the agent composer with exact file context from Diff Review (strictly zero auto-send!).
    public func commentOnChangedFile(_ file: OrcaChangedFile) {
        let prefix = "In `\(file.path)` (+\(file.additions)/-\(file.deletions)): "
        if agentReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            agentReplyText = prefix
        } else if !agentReplyText.contains(file.path) {
            agentReplyText += "\n\(prefix)"
        }
        activeAgentTab = .chat
        focusReplyComposer()
    }

    public func openChangedDiffInOrca(worktreeId: String?) async {
        let ok = await orcaBridge.openChangedDiffInOrca(worktreeId: worktreeId)
        if !ok {
            showToast(ToastPayload(message: "Could not open diff in Orca", isError: true))
        }
    }

    public func updateWorktreeStatus(threadId: String, worktreeId: String, status: OrcaWorkspaceStatus) async {
        let prevStatus = allWorkRows.first(where: { $0.id == threadId })?.workspaceStatus
        try? await database.updateOrcaWorktreeMetadata(worktreeId: worktreeId, workspaceStatus: status.rawValue, comment: nil)
        invalidateWorktreeCaches(worktreeId: worktreeId)
        await reloadAll()
        let res = await orcaBridge.setWorktreeMetadata(worktreeId: worktreeId, workspaceStatus: status.rawValue)
        if !res.delivered {
            try? await database.updateOrcaWorktreeMetadata(
                worktreeId: worktreeId,
                workspaceStatus: prevStatus,
                comment: nil,
                clearStatus: prevStatus == nil
            )
            invalidateWorktreeCaches(worktreeId: worktreeId)
            await reloadAll()
        }
        showToast(ToastPayload(
            message: res.delivered ? "Status set to \(status.label) in Orca" : res.message,
            isError: !res.delivered
        ))
    }

    public func updateWorktreeComment(threadId: String, worktreeId: String, comment: String) async {
        let prevComment = allWorkRows.first(where: { $0.id == threadId })?.worktreeComment
        let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        try? await database.updateOrcaWorktreeMetadata(
            worktreeId: worktreeId,
            workspaceStatus: nil,
            comment: trimmed,
            clearComment: trimmed.isEmpty
        )
        invalidateWorktreeCaches(worktreeId: worktreeId)
        await reloadAll()
        let res = await orcaBridge.setWorktreeMetadata(worktreeId: worktreeId, comment: trimmed)
        if !res.delivered {
            try? await database.updateOrcaWorktreeMetadata(
                worktreeId: worktreeId,
                workspaceStatus: nil,
                comment: prevComment,
                clearComment: prevComment == nil
            )
            invalidateWorktreeCaches(worktreeId: worktreeId)
            await reloadAll()
        }
        showToast(ToastPayload(
            message: res.delivered ? (trimmed.isEmpty ? "Cleared checkpoint note in Orca" : "Saved checkpoint note in Orca") : res.message,
            isError: !res.delivered
        ))
    }

    private func invalidateWorktreeCaches(worktreeId: String) {
        for row in allWorkRows where row.orcaWorkspaceId == worktreeId {
            invalidateDetailCache(id: row.id)
        }
    }

    public func openNewAgentModal() {
        dismissAllOverlays()
        withAnimation(DreamMotion.modalEnter) {
            isNewAgentModalOpen = true
        }
    }

    public func closeNewAgentModal() {
        withAnimation(DreamMotion.modalExit) {
            isNewAgentModalOpen = false
        }
    }

    public func spawnNewOrcaAgent(
        repoId: String,
        name: String,
        agent: OrcaSpawnAgentChoice,
        prompt: String,
        comment: String? = nil,
        linkedHumanThreadId: String? = nil
    ) async {
        closeNewAgentModal()
        closeAgentHandoff()
        let displaySlug = OrcaBridge.sanitizeWorktreeSlug(name)
        let label = displaySlug.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : displaySlug
        if !label.isEmpty {
            showToast(ToastPayload(message: "Creating worktree \"\(label)\"… this can take a minute"))
        }
        let created = await orcaBridge.createWorktreeAgent(
            repoId: repoId,
            name: name,
            agent: agent,
            prompt: prompt,
            comment: comment
        )
        showToast(ToastPayload(message: created.result.message, isError: !created.result.delivered))
        if created.result.delivered {
            await orcaBridge.invalidateDiscoveryCache()
            lastSyncedOrcaSessions = nil
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await self?.syncOrcaLive(silent: true, forceRefresh: true)
                if let humanId = linkedHumanThreadId,
                   let self,
                   let newest = self.orcaSessions.first(where: { row in
                       if let wtId = created.worktreeId, !wtId.isEmpty, row.orcaWorkspaceId == wtId {
                           return true
                       }
                       return row.title.localizedCaseInsensitiveContains(created.slug)
                           || (row.branchName?.localizedCaseInsensitiveContains(created.slug) ?? false)
                   }) {
                    try? await self.database.linkThreads(humanThreadId: humanId, agentThreadId: newest.id)
                    self.invalidateDetailCache(id: humanId)
                    self.invalidateDetailCache(id: newest.id)
                    await self.reloadAll()
                }
            }
        }
    }

    public func pendingGates(for thread: ThreadDetail) -> [OrcaDecisionGate] {
        guard thread.summary.source == .orca else { return [] }
        return orcaPendingGates.filter { gate in
            if let wt = gate.worktreeId, let threadWt = thread.summary.orcaWorkspaceId, wt == threadWt {
                return true
            }
            return gate.worktreeId == nil
        }
    }

    public func resolveOrcaDecisionGate(gateId: String, resolution: String) async {
        let res = await orcaBridge.resolveDecisionGate(gateId: gateId, resolution: resolution)
        if res.delivered {
            orcaPendingGates.removeAll { $0.id == gateId }
            await orcaBridge.invalidateDiscoveryCache()
            showToast(ToastPayload(message: "Resolved decision gate in Orca"))
            Task { await syncOrcaLive(silent: true, forceRefresh: true) }
        } else {
            showToast(ToastPayload(message: res.message, isError: true))
        }
    }

    public func runOrcaAutomation(_ automation: OrcaAutomationSummary) async {
        let res = await orcaBridge.runAutomation(id: automation.id, name: automation.name)
        showToast(ToastPayload(message: res.message, isError: !res.delivered))
        if res.delivered {
            await orcaBridge.invalidateDiscoveryCache()
            Task {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                await syncOrcaLive(silent: true, forceRefresh: true)
            }
        }
    }

    /// Formats Orca-style run duration (`Working for 4m 12s` / `Worked for 48s`).
    public func elapsedDurationLabel(since start: Date?, state: AgentRunState?) -> String? {
        guard let start, let state else { return nil }
        let secs = max(1, Int(Date().timeIntervalSince(start)))
        guard secs < 86_400 else { return nil }
        let formatted: String
        if secs < 60 {
            formatted = "\(secs)s"
        } else if secs < 3600 {
            let m = secs / 60
            let s = secs % 60
            formatted = s > 0 && m < 10 ? "\(m)m \(s)s" : "\(m)m"
        } else {
            let h = secs / 3600
            let m = (secs % 3600) / 60
            formatted = m > 0 ? "\(h)h \(m)m" : "\(h)h"
        }
        return state == .working ? "Working for \(formatted)" : "Worked for \(formatted)"
    }

    // MARK: - REAL OAuth 2.1 MCP + Live Microsoft Teams & Outlook Sync

    public func selectDiscoveredMCPServer(_ server: DiscoveredLocalMCPServer) async {
        mcpServerURLInput = server.url
        _ = await saveMCPEndpointURL(server.url, serverName: server.name)
    }

    public func saveMCPEndpointURL(_ rawURL: String, serverName: String? = nil) async -> Bool {
        let wasSignedIn = m365Auth.signedIn
        do {
            try await m365MCP.setEndpointURL(rawURL, serverName: serverName)
            m365Auth = await m365MCP.authStatus()
            mcpServerURLInput = m365Auth.configuredURL
            if wasSignedIn && !m365Auth.signedIn {
                let cancelled = await clearLocalM365State(subtitle: "Endpoint changed · sign in to sync")
                showToast(ToastPayload(
                    message: cancelled == 0
                        ? "Switched MCP server · signed out of previous session"
                        : "Switched MCP server · signed out & cancelled \(cancelled) scheduled message\(cancelled == 1 ? "" : "s")"
                ))
            } else {
                showToast(ToastPayload(message: "Selected \(m365Auth.serverName)"))
            }
            return true
        } catch {
            showToast(ToastPayload(message: error.localizedDescription, isError: true))
            return false
        }
    }

    public func signInM365() async {
        // Cancel any lingering attempt cleanly before starting a fresh OAuth handshake
        signInTask?.cancel()
        signInTask = nil

        let targetURL = mcpServerURLInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if targetURL.isEmpty {
            selectConnectionsView()
            showToast(ToastPayload(message: "Select or paste your MCP server URL first", isError: true))
            return
        }

        // Validate and apply the typed endpoint URL first so OAuthSignInOverlay displays the exact server name.
        do {
            try await m365MCP.setEndpointURL(targetURL)
            m365Auth = await m365MCP.authStatus()
            mcpServerURLInput = m365Auth.configuredURL
        } catch {
            showToast(ToastPayload(message: error.localizedDescription, isError: true))
            return
        }

        dismissAllOverlays()
        isSigningInM365 = true
        isOAuthModalVisible = true
        pendingOAuthURL = nil

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                let profile = try await self.m365MCP.signIn(endpointURL: targetURL) { url in
                    Task { @MainActor [weak self] in
                        self?.pendingOAuthURL = url
                        NSWorkspace.shared.open(url)
                    }
                }
                guard !Task.isCancelled else { return }
                self.m365Auth = await self.m365MCP.authStatus()
                self.isSigningInM365 = false
                self.isOAuthModalVisible = false
                self.pendingOAuthURL = nil
                self.showToast(ToastPayload(message: "Signed in as \(profile.displayName) — syncing Teams & Outlook…"))
                // Reset M365 alert baseline so the first post-sign-in sync records history quietly without bursting alerts.
                self.alertsLiveSince[.teams] = nil
                self.alertsLiveSince[.outlook] = nil
                await self.syncM365(silent: false)
                if self.m365Auth.signedIn {
                    for source in [SourceKind.teams, .outlook] where self.alertsLiveSince[source] == nil {
                        self.alertsLiveSince[source] = Date()
                    }
                }
            } catch is CancellationError {
                self.isSigningInM365 = false
                self.isOAuthModalVisible = false
                self.pendingOAuthURL = nil
            } catch {
                self.isSigningInM365 = false
                self.isOAuthModalVisible = false
                self.pendingOAuthURL = nil
                self.m365Auth = await self.m365MCP.authStatus()
                self.showToast(ToastPayload(message: error.localizedDescription, isError: true))
            }
        }
        signInTask = task
    }

    public func cancelSignInM365() {
        signInTask?.cancel()
        signInTask = nil
        isSigningInM365 = false
        isOAuthModalVisible = false
        pendingOAuthURL = nil
        showToast(ToastPayload(message: "Sign-in cancelled"))
    }

    public func copyPendingOAuthURL() {
        guard let url = pendingOAuthURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
        showToast(ToastPayload(message: "Copied sign-in link — paste into your browser"))
    }

    public func reopenPendingOAuthURL() {
        guard let url = pendingOAuthURL else { return }
        NSWorkspace.shared.open(url)
    }

    public func signOutM365() async {
        await m365MCP.signOut()
        let cancelled = await clearLocalM365State(subtitle: "Signed out")
        showToast(ToastPayload(
            message: cancelled == 0
                ? "Signed out · local Microsoft 365 cache cleared"
                : "Signed out · \(cancelled) scheduled message\(cancelled == 1 ? "" : "s") cancelled"
        ))
    }

    @discardableResult
    private func clearLocalM365State(subtitle: String) async -> Int {
        // Advance epoch and cancel in-flight hydration/apply tasks BEFORE purging SQLite so no
        // mid-flight sync or hydration can resurrect private emails/chats after sign-out.
        m365SessionEpoch &+= 1
        threadHydrationTask?.cancel()
        threadHydrationTask = nil
        applySourceQueueTail?.cancel()
        applySourceQueueTail = nil
        // Cancel any in-grace M365 outbox actions first so their failure callbacks never re-insert private drafts after sign-out.
        for send in pendingSends {
            let isM365: Bool
            switch send.content {
            case .reply(let tid, _, _): isM365 = tid.hasPrefix("teams-") || tid.hasPrefix("outlook-")
            case .compose, .outlookMutation, .forward, .newTeamsDM: isM365 = true
            }
            if isM365 {
                _ = await outboxEngine.cancel(actionId: send.actionId)
                finishPendingSend(actionId: send.actionId)
            }
        }
        try? await database.purgeSource(.teams)
        try? await database.purgeSource(.outlook)
        invalidateDetailCache()
        replyDrafter.reset()
        undoStack.removeAll { $0.threadId.hasPrefix("teams-") || $0.threadId.hasPrefix("outlook-") }
        catchUp.close()
        paletteQuery = ""
        paletteResults = []
        activeThreadAttachments = []
        upcomingEvents = []
        knownContacts = []
        availableTeamsChannels = []
        subscribedChannelIds = []
        outlookMailFolders = []
        pendingRemovedThreadIds = []
        recentlyDeletedThreadIds = [:]
        hydratedOutlookMailIds.removeAll()
        cachedMailAttachments.removeAll()
        lastTeamsHydrationAt.removeAll()
        lastBackgroundM365SyncAt = nil
        unsentReplyAll = []
        alertsLiveSince[.teams] = nil
        alertsLiveSince[.outlook] = nil
        syncOutcomes[.teams] = .notConnected
        syncOutcomes[.outlook] = .notConnected
        knownNotifiedRowStamps = knownNotifiedRowStamps.filter { !$0.key.hasPrefix("teams-") && !$0.key.hasPrefix("outlook-") }
        m365Auth = await m365MCP.authStatus()
        await connectorRegistry.updateHealth(ConnectorHealth(
            source: .teams, enabled: false, state: .disconnected, subtitle: subtitle
        ))
        await connectorRegistry.updateHealth(ConnectorHealth(
            source: .outlook, enabled: false, state: .disconnected, subtitle: subtitle
        ))
        closeThread()
        // Drafts and scheduled messages quote private conversations, so they leave with the account's cached messages.
        let cancelledScheduled = scheduledMessages.count
        scheduledMessages = []
        stopScheduledMessageTimers()
        unsentDrafts = unsentDrafts.filter { !$0.key.hasPrefix("teams-") && !$0.key.hasPrefix("outlook-") }
        composeDraft = ComposeDraft()
        heldComposeDrafts = []
        await saveDraftsNow()
        await reloadAll()
        return cancelledScheduled
    }

    @discardableResult
    public func syncM365(silent: Bool = false, forceFull: Bool = false) async -> [SourceKind: SourceSyncOutcome] {
        guard !isSyncingM365 else { return syncOutcomes }
        isSyncingM365 = true
        let syncEpoch = m365SessionEpoch
        defer {
            isSyncingM365 = false
            // Always stamp lastBackgroundM365SyncAt (even on error/429) while signed in so the 12s loop never retry-storms!
            if m365SessionEpoch == syncEpoch && m365Auth.signedIn {
                lastBackgroundM365SyncAt = Date()
            }
        }

        guard await m365MCP.isSignedIn() else {
            m365Auth = await m365MCP.authStatus()
            // Messages from an account that is no longer signed in are out of date, and the user should know.
            let expired = SourceSyncOutcome.failed("you're signed out. Sign in again in Connections")
            for source in [SourceKind.teams, .outlook] {
                syncOutcomes[source] = allWorkRows.contains { $0.source == source } ? expired : .notConnected
            }
            return syncOutcomes
        }

        isSyncing = true
        let syncStartedAt = Date()
        let activeExtId = activeThread?.summary.externalId
        let effectiveForceFull = forceFull || !silent
        do {
            async let eventsTask = m365MCP.fetchTodayEvents(forceRefresh: effectiveForceFull)
            let result = try await m365MCP.syncTeamsAndOutlook(
                chatLimit: 18,
                mailLimit: 25,
                forceFull: effectiveForceFull,
                activeExternalId: activeExtId
            ) { @MainActor [weak self] source, fetched, profile in
                // Progressive streaming paint serialized on MainActor so Outlook & Teams never interleave.
                guard let self, self.m365SessionEpoch == syncEpoch else { return }
                await self.enqueueApplySource(
                    source: source,
                    fetched: fetched,
                    profile: profile,
                    startedAt: syncStartedAt,
                    expectedEpoch: syncEpoch
                )
            }
            guard m365SessionEpoch == syncEpoch, await m365MCP.isSignedIn() else {
                isSyncing = false
                return syncOutcomes
            }
            m365Auth = await m365MCP.authStatus()
            subscribedChannelIds = await m365MCP.subscribedChannelIds()
            let freshEvents = await eventsTask
            if m365SessionEpoch == syncEpoch {
                upcomingEvents = freshEvents
            }
            isSyncing = false
            if !silent {
                let report = SyncReport([.teams: result.teams.outcome, .outlook: result.outlook.outcome])
                let tCount = result.teams.totalActiveCount
                let eCount = result.outlook.totalActiveCount
                let tWord = tCount == 1 ? "Teams conversation" : "Teams conversations"
                let eWord = eCount == 1 ? "email" : "emails"
                showToast(ToastPayload(
                    message: report.hasProblem ? report.message : "Synced \(tCount) \(tWord) & \(eCount) \(eWord)",
                    isError: report.hasProblem
                ))
            }
        } catch {
            isSyncing = false
            // If user signed out mid-sync, do NOT overwrite `.notConnected`/`.disconnected` with `.failed`/`.stale`.
            guard m365SessionEpoch == syncEpoch else { return syncOutcomes }
            m365Auth = await m365MCP.authStatus()
            guard m365Auth.signedIn || allWorkRows.contains(where: { $0.source == .teams || $0.source == .outlook }) else {
                return syncOutcomes
            }
            for source in [SourceKind.teams, .outlook] {
                syncOutcomes[source] = .failed(error.localizedDescription)
                await connectorRegistry.updateHealth(ConnectorHealth(
                    source: source, enabled: false, state: .stale, subtitle: error.localizedDescription
                ))
            }
            await reloadAll()
            if !silent {
                showToast(ToastPayload(message: error.localizedDescription, isError: true))
            }
        }
        return syncOutcomes
    }

    private func enqueueApplySource(
        source: SourceKind,
        fetched: M365SourceSync,
        profile: M365UserProfile,
        startedAt: Date,
        expectedEpoch: UInt64
    ) async {
        let prev = applySourceQueueTail
        let next = Task { @MainActor [weak self] in
            _ = await prev?.value
            guard let self, !Task.isCancelled, self.m365SessionEpoch == expectedEpoch else { return }
            await self.applySource(
                source: source,
                fetched: fetched,
                profile: profile,
                startedAt: startedAt,
                expectedEpoch: expectedEpoch
            )
        }
        applySourceQueueTail = next
        await next.value
        if applySourceQueueTail == next {
            applySourceQueueTail = nil
        }
    }

    /// Applies one synced source (Outlook or Teams) to SQLite & UI with selective cache invalidation.
    func applySource(
        source: SourceKind,
        fetched: M365SourceSync,
        profile: M365UserProfile,
        startedAt: Date = Date(),
        expectedEpoch: UInt64? = nil
    ) async {
        let rules = (try? await database.fetchTriageRules()) ?? []
        let folderRules = (try? await database.fetchFolderRules()) ?? []
        if let expectedEpoch, m365SessionEpoch != expectedEpoch { return }
        let now = Date()
        recentlyDeletedThreadIds = recentlyDeletedThreadIds.filter { now.timeIntervalSince($0.value) < 600 }
        let singularUnit = source == .teams ? "conversation" : "recent email"
        let pluralUnit = source == .teams ? "chats & channels" : "recent emails"

        let prevById = Dictionary(
            uniqueKeysWithValues: allWorkRows.filter { $0.source == source }.map { ($0.id, $0) }
        )
        let nonDeleted = fetched.threads.filter { detail in
            guard let deletedAt = recentlyDeletedThreadIds[detail.id] else { return true }
            return deletedAt < startedAt
        }
        let nonDeletedPreserved = fetched.preservedThreadIds.filter { tid in
            guard let deletedAt = recentlyDeletedThreadIds[tid] else { return true }
            return deletedAt < startedAt
        }
        let threads = applyFolderRules(folderRules, to: applyRules(rules, to: nonDeleted))
        let isComplete = fetched.outcome == .updated
        if let expectedEpoch, m365SessionEpoch != expectedEpoch { return }
        try? await database.upsertThreads(
            threads,
            preserveUserBucket: true,
            pruneSource: isComplete ? source : nil,
            preservedIds: nonDeletedPreserved
        )
        if let expectedEpoch, m365SessionEpoch != expectedEpoch { return }
        syncOutcomes[source] = fetched.outcome

        // Selectively invalidate only threads that changed or disappeared (keeps hot RAM cache warm!).
        let activeIds = Set(threads.map(\.id)).union(nonDeletedPreserved)
        for (prevId, prevRow) in prevById where !activeIds.contains(prevId) {
            invalidateDetailCache(id: prevId)
            lastTeamsHydrationAt.removeValue(forKey: prevId)
            if source == .outlook, let ext = prevRow.externalId {
                hydratedOutlookMailIds.remove(ext)
                cachedMailAttachments.removeValue(forKey: ext)
            }
        }
        for detail in threads {
            if let prev = prevById[detail.id] {
                let s = detail.summary
                let changed = abs(s.updatedAt.timeIntervalSince1970 - prev.updatedAt.timeIntervalSince1970) > 0.001
                    || s.preview != prev.preview
                    || s.title != prev.title
                    || s.isUnread != prev.isUnread
                    || s.bucket != prev.bucket
                    || s.replyState != prev.replyState
                    || s.folderId != prev.folderId
                    || s.hiddenReason != prev.hiddenReason
                    || s.hasAttachments != prev.hasAttachments
                    || s.toRecipientsSummary != prev.toRecipientsSummary
                    || s.ccRecipientsSummary != prev.ccRecipientsSummary
                    || s.recipientTarget != prev.recipientTarget
                    || s.whyBadge != prev.whyBadge
                if changed || source == .teams {
                    invalidateDetailCache(id: detail.id)
                    if s.updatedAt.timeIntervalSince1970 > prev.updatedAt.timeIntervalSince1970 + 0.001 {
                        lastTeamsHydrationAt.removeValue(forKey: detail.id)
                    }
                }
            } else {
                invalidateDetailCache(id: detail.id)
            }
        }

        let activeCount = activeIds.count
        let unit = activeCount == 1 ? singularUnit : pluralUnit
        let subtitle: String
        switch fetched.outcome {
        case .incomplete(let reason), .failed(let reason): subtitle = reason
        default: subtitle = "\(profile.email) · \(activeCount) \(unit)"
        }
        await connectorRegistry.updateHealth(ConnectorHealth(
            source: source,
            enabled: true,
            state: isComplete ? .live : .stale,
            subtitle: subtitle,
            lastSyncedAt: isComplete ? now : nil,
            itemCount: activeCount
        ))
        if let expectedEpoch, m365SessionEpoch != expectedEpoch { return }
        if isComplete {
            lastSyncedAt = now
            if alertsLiveSince[source] == nil && activeCount == 0 {
                alertsLiveSince[source] = now
            }
        }
        await reloadAll()
    }

    /// Stores what was fetched. Threads are pruned only after a complete fetch, because a thread
    /// missing from an incomplete one may still exist.
    func apply(_ result: M365SyncResult, startedAt: Date = Date()) async {
        await applySource(source: .teams, fetched: result.teams, profile: result.profile, startedAt: startedAt)
        await applySource(source: .outlook, fetched: result.outlook, profile: result.profile, startedAt: startedAt)
    }

    public func syncAllNow() async {
        isSyncing = true
        async let orca: Void = syncOrcaLive(silent: true, forceRefresh: true)
        async let m365 = syncM365(silent: true, forceFull: true)
        _ = await (orca, m365)
        isSyncing = false
        let report = SyncReport(syncOutcomes)
        showToast(ToastPayload(message: report.message, isError: report.hasProblem))
    }

    public var syncHasProblem: Bool { SyncReport(syncOutcomes).hasProblem }

    /// Tooltip for the sync buttons. A problem comes before the time of the last success.
    public var syncStatusHelp: String {
        let report = SyncReport(syncOutcomes)
        if report.hasProblem { return "\(report.message) (⌘⇧R to try again)" }
        guard let lastSyncedAt else { return "Sync workspace (⌘⇧R)" }
        let age = RelativeTimeFormatter.shortAge(from: lastSyncedAt)
        return age == "now" ? "Last synced just now (⌘⇧R)" : "Last synced \(age) ago (⌘⇧R)"
    }

    private func applyRules(_ rules: [TriageRule], to threads: [ThreadDetail]) -> [ThreadDetail] {
        guard !rules.isEmpty else { return threads }
        return threads.map { detail in
            let eval = TriageEngine.evaluateBucket(
                title: detail.summary.title,
                sender: detail.summary.senderName,
                preview: detail.summary.preview,
                defaultBucket: detail.summary.bucket,
                rules: rules
            )
            guard eval.matchedRule != nil, eval.bucket != detail.summary.bucket else { return detail }
            var s = detail.summary
            s.bucket = eval.bucket
            return ThreadDetail(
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
                rawTerminalTail: detail.rawTerminalTail
            )
        }
    }

    private func applyFolderRules(_ rules: [FolderRule], to threads: [ThreadDetail]) -> [ThreadDetail] {
        guard !rules.isEmpty else { return threads }
        return threads.map { detail in
            guard detail.summary.folderId == nil,
                  let matchedId = SmartLabelEngine.matchFolderId(for: detail.summary, rules: rules) else {
                return detail
            }
            var s = detail.summary
            s.folderId = matchedId
            return ThreadDetail(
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
                rawTerminalTail: detail.rawTerminalTail
            )
        }
    }

    // MARK: - Opt-In Personal Connectors (Zero Dummy Data)

    public func togglePersonalConnector(_ source: SourceKind) async {
        guard source.scope == .personal else { return }
        let currentlyEnabled = connectors.first(where: { $0.source == source })?.enabled ?? false
        if currentlyEnabled {
            _ = try? await connectorRegistry.disconnectPersonal(source, purgeCache: true)
            if activeSourceFilter == source { activeSourceFilter = nil }
            invalidateDetailCache()
            showToast(ToastPayload(message: "Disconnected \(source.fullConnectorName) · Keychain & cache cleared"))
        } else {
            _ = try? await connectorRegistry.connectPersonal(source)
            showToast(ToastPayload(message: "Enabled \(source.fullConnectorName) (Personal scope isolated)"))
        }
        await reloadAll()
    }

    // MARK: - Command Palette (⌘K — 0ms Instant Open/Close per Emil Kowalski / Raycast Rule)

    public func togglePalette() {
        let opening = !isPaletteOpen
        if opening { dismissAllOverlays() }
        isPaletteOpen = opening
        if isPaletteOpen {
            paletteQuery = ""
            paletteSelectionIndex = 0
            Task { await updatePaletteSearch() }
        }
    }

    public func closePalette() {
        paletteSearchTask?.cancel()
        isPaletteOpen = false
    }

    public func updatePaletteSearch() async {
        paletteSearchTask?.cancel()
        let query = paletteQuery
        let includePersonal = hasPersonalConnector
        let task = Task { [weak self] in
            guard let self else { return }
            let hits = (try? await self.database.searchFTS(query: query, includePersonal: includePersonal, limit: 20)) ?? []
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.paletteResults = hits
                self.paletteSelectionIndex = 0
            }
        }
        paletteSearchTask = task
        await task.value
    }

    // MARK: - Triage Rules & Theme

    public func addTriageRule(note: String, keyword: String, bucket: InboxBucket) async {
        let cleanNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanNote.isEmpty, !cleanKeyword.isEmpty else { return }
        let rule = TriageRule(note: cleanNote, matchKeyword: cleanKeyword, targetBucket: bucket)
        try? await database.saveTriageRule(rule)
        // Retroactively apply new rule to matching existing threads immediately!
        for row in allWorkRows {
            let eval = TriageEngine.evaluateBucket(
                title: row.title,
                sender: row.senderName,
                preview: row.preview,
                defaultBucket: row.bucket,
                rules: [rule]
            )
            if eval.matchedRule != nil && eval.bucket != row.bucket {
                try? await database.updateBucket(threadId: row.id, bucket: eval.bucket, hiddenReason: eval.bucket == .hidden ? cleanNote : nil, markRead: false)
                invalidateDetailCache(id: row.id)
            }
        }
        await reloadAll()
        showToast(ToastPayload(message: "Saved & applied triage rule"))
    }

    public func deleteTriageRule(id: String) async {
        try? await database.deleteTriageRule(id: id)
        await reloadAll()
    }

    public func toggleTheme() {
        // 0ms crisp atomic swap matching NSWindow.appearance (eliminates light/dark split flash!)
        themeMode = (themeMode == .light) ? .dark : .light
        showKeyHUD("⌘⇧D", "\(themeMode.label) theme")
    }

    // MARK: - Memory & WAL Maintenance

    public func refreshTelemetry() {
        memoryFootprintMB = ProcessMemoryProbe.physicalFootprintMB()
        Task { [weak self] in
            guard let self else { return }
            if let stats = try? await self.database.stats() {
                await MainActor.run { self.dbStats = stats }
            }
        }
    }

    public func trimMemoryAndCheckpoint() async {
        invalidateDetailCache()
        hydratedOutlookMailIds.removeAll()
        cachedMailAttachments.removeAll()
        lastTeamsHydrationAt.removeAll()
        await database.checkpointWAL()
        if openThreadId == nil {
            activeThread = nil
        }
        refreshTelemetry()
        showToast(ToastPayload(message: "Checkpointed SQLite WAL & trimmed caches"))
    }

    // MARK: - Adaptive Low-Power Sync & Occlusion Awareness

    private func startAdaptiveBackgroundSync() {
        syncLoopTask?.cancel()
        syncLoopTask = Task { [weak self] in
            // Spread background M365 polling across clients with small jitter (±15%) so shared
            // company MCP servers never see synchronized thundering-herd spikes.
            let jitterSeconds = Double.random(in: -8.0...10.0)
            while !Task.isCancelled {
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                let occluded = await MainActor.run { self?.isWindowOccluded ?? false }
                let intervalSeconds: UInt64 = (occluded || lowPower) ? 45 : 12
                try? await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000)
                guard !Task.isCancelled, let self else { break }
                await MainActor.run { self.reloadFluidUIFromDiskIfChanged() }
                await self.syncOrcaLive(silent: true)

                if self.m365Auth.signedIn {
                    let serverCooldown = await self.m365MCP.recommendedPollCooldownSeconds()
                    if serverCooldown <= 0 {
                        let baseM365Cadence: TimeInterval = (occluded || lowPower) ? 180.0 : (60.0 + jitterSeconds)
                        let sinceLastM365 = Date().timeIntervalSince(self.lastBackgroundM365SyncAt ?? .distantPast)
                        if sinceLastM365 >= baseM365Cadence {
                            await self.syncM365(silent: true, forceFull: false)
                            if await self.m365MCP.recommendedPollCooldownSeconds() <= 0 {
                                await self.bringBackUnansweredChats()
                            }
                        }
                    }
                }
                if !occluded && !lowPower && self.autoCheckUpdatesEnabled {
                    let elapsed = Date().timeIntervalSince(self.lastUpdateCheckAt ?? .distantPast)
                    if elapsed >= 4 * 3600 {
                        await self.checkForUpdates(userInitiated: false)
                    }
                }
            }
        }
    }

    /// Moves chats back to Needs reply when a question of yours got no answer.
    /// Each one is checked on the server first, so "No reply" is never said about a chat that has one.
    func bringBackUnansweredChats(
        now: Date = Date(),
        latestMessages: (@MainActor (ThreadDetail) async throws -> [MessageItem])? = nil
    ) async {
        guard followUpRemindersEnabled,
              let due = try? await database.chatsDueForFollowUp(now: now),
              !due.isEmpty else { return }
        if latestMessages == nil {
            guard await m365MCP.isSignedIn() else { return }
        }
        var broughtBack: [String] = []
        var changed = false
        for chat in due.prefix(5) {
            let messages: [MessageItem]?
            if let latestMessages {
                messages = try? await latestMessages(chat)
            } else {
                guard let chatId = chat.summary.externalId, !chatId.isEmpty else { continue }
                messages = try? await m365MCP.fetchLatestTeamsMessages(chatId: chatId, threadId: chat.id)
            }
            // Couldn't check: say nothing and try again after the next sync.
            guard let messages, let last = messages.max(by: { $0.timestamp < $1.timestamp }) else { continue }
            // The user may have handled it while the check was running.
            guard allWorkRows.first(where: { $0.id == chat.id })?.bucket == .inProgress else { continue }
            if FollowUp.isDue(last, now: now) {
                try? await database.markFollowUp(threadId: chat.id)
                broughtBack.append(chat.summary.channelOrWorkspace ?? chat.summary.senderName)
            } else {
                try? await database.replaceMessages(threadId: chat.id, messages: messages)
                let cleanPreview = OrcaBridge.cleanPreviewText(last.body, maxLength: 150)
                if !last.isFromUser && !M365MCPClient.isPureClosingAcknowledgment(last.body) {
                    try? await database.updateReplyState(
                        threadId: chat.id,
                        replyState: .needsYourReply,
                        bucket: .needsYou,
                        preview: cleanPreview,
                        updatedAt: last.timestamp
                    )
                    try? await database.setUnread(threadId: chat.id, isUnread: true)
                } else if !last.isFromUser {
                    try? await database.updateReplyState(
                        threadId: chat.id,
                        replyState: .none,
                        bucket: .inProgress,
                        preview: cleanPreview,
                        updatedAt: last.timestamp
                    )
                }
            }
            invalidateDetailCache(id: chat.id)
            changed = true
        }
        guard changed else { return }
        await reloadAll()
        if let name = broughtBack.first {
            showToast(ToastPayload(message: broughtBack.count == 1
                ? "No reply from \(name) yet. Moved to Needs reply"
                : "\(broughtBack.count) chats without a reply moved to Needs reply"))
        }
    }

    private func observeWindowOcclusion() {
        if let existing = occlusionObserver {
            NotificationCenter.default.removeObserver(existing)
            occlusionObserver = nil
        }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let mainWindows = NSApp.windows.filter { $0.canBecomeMain }
                let anyVisible = mainWindows.contains { $0.occlusionState.contains(.visible) }
                let occluded = !anyVisible
                self.isWindowOccluded = occluded
                if occluded {
                    self.activeTerminalPollTask?.cancel()
                    self.invalidateDetailCache()
                    if self.openThreadId == nil {
                        self.activeThread = nil
                    }
                    await self.database.checkpointWAL()
                } else if self.destination == .agents,
                          self.orcaViewMode == .agentChats,
                          (self.showRawTerminal || self.activeAgentTab == .terminal),
                          let thread = self.activeThread,
                          thread.id == self.openThreadId,
                          (thread.summary.agentState == .working || thread.summary.replyState == .working),
                          let handle = thread.summary.orcaTerminalId, !handle.isEmpty {
                    self.startLiveTerminalPolling(threadId: thread.id, handle: handle)
                }
            }
        }
    }

    // MARK: - In-App GitHub Auto-Updater

    public func checkForUpdates(userInitiated: Bool) async {
        guard !inMemoryMode else { return }
        guard !isCheckingForUpdates, updateProgress == nil else { return }
        isCheckingForUpdates = true
        updateErrorMessage = nil
        lastUpdateCheckAt = Date()
        defer { isCheckingForUpdates = false }

        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.4.0"
        let commit = Bundle.main.infoDictionary?["CopycatBuildCommit"] as? String
        let savedRepo = UserDefaults.standard.string(forKey: Self.savedRepoPathKey)
        let skippedId = UserDefaults.standard.string(forKey: Self.skippedUpdateKey)

        let result = await appUpdater.checkForUpdates(
            currentVersion: version,
            currentCommit: commit,
            bundleURL: Bundle.main.bundleURL,
            savedRepoPath: savedRepo,
            skippedId: skippedId,
            force: userInitiated
        )

        switch result {
        case .available(let info):
            availableUpdate = info
            withAnimation(DreamMotion.modalEnter) {
                isUpdatePopupVisible = true
            }
        case .upToDate(let label):
            availableUpdate = nil
            isUpdatePopupVisible = false
            if userInitiated {
                showToast(ToastPayload(message: "Copycat is up to date (\(label))"))
            }
        case .skipped:
            break
        case .failed(let message):
            if userInitiated {
                showToast(ToastPayload(message: message, isError: true))
            }
        }
    }

    public func reopenUpdatePopup() {
        guard availableUpdate != nil else {
            Task { await checkForUpdates(userInitiated: true) }
            return
        }
        updateErrorMessage = nil
        withAnimation(DreamMotion.modalEnter) {
            isUpdatePopupVisible = true
        }
    }

    public func dismissUpdatePopupForLater() {
        guard updateProgress == nil || updateProgress == .checking else { return }
        withAnimation(DreamMotion.modalExit) {
            isUpdatePopupVisible = false
        }
    }

    public func skipAvailableUpdate() {
        guard let update = availableUpdate else { return }
        if !inMemoryMode {
            UserDefaults.standard.set(update.id, forKey: Self.skippedUpdateKey)
        }
        withAnimation(DreamMotion.modalExit) {
            isUpdatePopupVisible = false
            availableUpdate = nil
        }
        showToast(ToastPayload(message: "Skipped update · you'll be notified on the next release"))
    }

    public func installAvailableUpdate() async {
        guard let update = availableUpdate, updateProgress == nil else { return }
        updateErrorMessage = nil
        switch update.strategy {
        case .localGitRebuild:
            updateProgress = .pulling
        case .releaseZip:
            updateProgress = .downloading
        case .openBrowser(let url):
            if let safe = SafeURL.httpURL(from: url.absoluteString) {
                NSWorkspace.shared.open(safe)
            }
            dismissUpdatePopupForLater()
            return
        }

        let outcome = await appUpdater.installUpdate(update, currentBundleURL: Bundle.main.bundleURL) { progress in
            await MainActor.run { [weak self] in
                self?.updateProgress = progress
            }
        }

        switch outcome {
        case .success(let targetAppURL):
            pendingRelaunchAppURL = targetAppURL
            updateProgress = .relaunching
            NSApp.terminate(nil)
        case .failure(let error):
            updateProgress = nil
            let message = error.localizedDescription
            updateErrorMessage = message
            showToast(ToastPayload(message: message, isError: true))
        }
    }

    // MARK: - In-App Feedback Sheet (`⌘⇧B`)

    public func openGitHubFeedback() {
        openFeedbackModal()
    }

    public func openFeedbackModal() {
        dismissAllOverlays()
        feedbackErrorMessage = nil
        lastSubmittedFeedbackURL = nil
        lastSubmittedFeedbackLabel = ""
        if let raw = configuredFeedbackRelayURL()?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw),
           FeedbackClient.isTrustedRelayURL(url) {
            feedbackRoute = .relay(url)
        }
        withAnimation(DreamMotion.modalEnter) {
            isFeedbackModalOpen = true
        }
    }

    public func closeFeedbackModal() {
        guard !isSubmittingFeedback else { return }
        withAnimation(DreamMotion.modalExit) {
            isFeedbackModalOpen = false
        }
    }

    public func configuredFeedbackRelayURL() -> String? {
        if let env = ProcessInfo.processInfo.environment["COPYCAT_FEEDBACK_URL"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        if let plist = Bundle.main.infoDictionary?["CopycatFeedbackRelayURL"] as? String,
           !plist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return plist
        }
        return UserDefaults.standard.string(forKey: "sw.feedback.relayURL")
    }

    public func configuredFeedbackPrivateRepo() -> String? {
        if let env = ProcessInfo.processInfo.environment["COPYCAT_FEEDBACK_REPO"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !env.isEmpty {
            return env
        }
        return UserDefaults.standard.string(forKey: "sw.feedback.privateRepo")
    }

    public func refreshFeedbackRoute() async {
        guard !inMemoryMode else { return }
        feedbackRoute = await feedbackClient.detectBestRoute(
            configuredRelayURL: configuredFeedbackRelayURL(),
            configuredPrivateRepo: configuredFeedbackPrivateRepo()
        )
    }

    public func currentFeedbackDiagnostics() -> FeedbackDiagnostics {
        let os = ProcessInfo.processInfo.operatingSystemVersion
        let osStr = "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)"
        let ram = Int(round(memoryFootprintMB > 0 ? memoryFootprintMB : ProcessMemoryProbe.physicalFootprintMB()))
        let screen: String = {
            switch destination {
            case .inbox: return openThreadId != nil ? "All Inbox (Thread)" : "All Inbox"
            case .teams: return "Teams"
            case .outlook: return "Outlook"
            case .agents: return orcaViewMode == .agentChats ? "Agents (By Project)" : "Agents (Unified Flow)"
            case .connections: return "Connections"
            case .settings: return "Settings"
            }
        }()
        return FeedbackDiagnostics(
            macOSVersion: osStr,
            appVersion: currentAppVersionLabel,
            arch: AppUpdater.currentArch(),
            memoryMB: ram,
            activeScreen: screen
        )
    }

    private func buildCurrentFeedbackSubmission() -> FeedbackSubmission {
        FeedbackSubmission(
            category: feedbackCategory,
            title: feedbackTitle,
            body: feedbackBody,
            includeDiagnostics: feedbackIncludeDiagnostics,
            diagnostics: currentFeedbackDiagnostics()
        )
    }

    public func openFeedbackInBrowserFallback() {
        let submission = buildCurrentFeedbackSubmission()
        if let url = FeedbackClient.buildPreFilledGitHubIssueURL(submission) {
            NSWorkspace.shared.open(url)
            feedbackErrorMessage = nil
            closeFeedbackModal()
            showToast(ToastPayload(message: "Opened pre-filled GitHub Issue in browser"))
        }
    }

    public func submitFeedback() async {
        guard !isSubmittingFeedback else { return }
        let submission = buildCurrentFeedbackSubmission()
        let trimmedBody = submission.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedTitle = submission.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty || !trimmedTitle.isEmpty else {
            feedbackErrorMessage = "Write a short note before sending feedback."
            return
        }

        isSubmittingFeedback = true
        feedbackErrorMessage = nil
        let route = await feedbackClient.detectBestRoute(
            configuredRelayURL: configuredFeedbackRelayURL(),
            configuredPrivateRepo: configuredFeedbackPrivateRepo()
        )
        feedbackRoute = route
        let result = await feedbackClient.submit(submission, route: route)
        isSubmittingFeedback = false

        switch result {
        case .submittedDirectly(let issueURL, let issueNumber, let isPrivate):
            feedbackTitle = ""
            feedbackBody = ""
            let label = issueNumber.map { isPrivate ? "Sent privately (#\($0))" : "Filed Issue #\($0) ↗" }
                ?? (isPrivate ? "Feedback received privately" : "Feedback submitted ↗")
            lastSubmittedFeedbackURL = isPrivate ? nil : issueURL
            lastSubmittedFeedbackLabel = label
            showToast(ToastPayload(
                message: isPrivate
                    ? "Feedback sent privately to Copycat maintainers — thank you!"
                    : (issueNumber.map { "Filed public GitHub Issue #\($0)" } ?? "Filed public GitHub Issue")
            ))
            closeFeedbackModal()

        case .openedInBrowser(let url):
            NSWorkspace.shared.open(url)
            feedbackTitle = ""
            feedbackBody = ""
            closeFeedbackModal()
            showToast(ToastPayload(message: "Opened pre-filled GitHub Issue in browser"))

        case .failed(let message):
            feedbackErrorMessage = message
        }
    }

    // MARK: - Visual Feedback Helpers

    public func showToast(_ payload: ToastPayload) {
        // Never let a routine background info toast clobber an active 5-second Outbox Undo banner.
        if let current = activeToast,
           current.isPendingOutbox,
           !payload.isPendingOutbox,
           !payload.isError,
           payload.undoActionId == nil,
           payload.undoBucketRestore == nil {
            return
        }
        toastDismissTask?.cancel()
        withAnimation(DreamMotion.snappy) {
            activeToast = payload
        }
        let durationNs: UInt64 = payload.undoActionId != nil ? 5_100_000_000 : 3_600_000_000
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(DreamMotion.micro) {
                    if self?.activeToast?.id == payload.id {
                        self?.activeToast = nil
                    }
                }
            }
        }
    }

    public func showKeyHUD(_ key: String, _ label: String) {
        hudDismissTask?.cancel()
        let payload = KeyHUDPayload(keycap: key, label: label)
        withAnimation(DreamMotion.snappy) {
            keyHUD = payload
        }
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                withAnimation(DreamMotion.micro) {
                    if self?.keyHUD?.id == payload.id {
                        self?.keyHUD = nil
                    }
                }
            }
        }
    }
}

public extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
