import AppKit
import Observation
import SingleWorkspaceCore

/// Knows since when the user has been away, and what to show for each message that came in.
@MainActor
@Observable
final class CatchUpState {
    private static let lastSeenKey = "sw.lastSeenAt"
    /// More than this is an inbox, not a catch-up.
    static let mostShown = 6

    /// Set when the user comes back after a long break, until they close the catch-up.
    private(set) var awaySince: Date?
    private(set) var isManualLastDay = false
    var isOpen = false
    /// What to show per conversation, kept until its message changes.
    private(set) var sentences: [String: (updatedAt: Date, text: String)] = [:]

    @ObservationIgnored var pick: @Sendable ([String], String) async -> Int? = LocalWriter.pickKeySentence
    @ObservationIgnored private var lastSeen: Date?
    @ObservationIgnored private var isAway = false
    @ObservationIgnored private var persistsToDefaults = false
    @ObservationIgnored private var observers: [(NotificationCenter, NSObjectProtocol)] = []

    func start() {
        guard observers.isEmpty else { return }
        persistsToDefaults = true
        lastSeen = UserDefaults.standard.object(forKey: Self.lastSeenKey) as? Date
        isAway = true

        // A Mac that sleeps or locks with Copycat in front counts as being away too.
        let app = NotificationCenter.default, workspace = NSWorkspace.shared.notificationCenter
        observe(app, NSApplication.didResignActiveNotification) { $0.userLeft() }
        observe(app, NSApplication.willTerminateNotification) { $0.userLeft() }
        observe(workspace, NSWorkspace.screensDidSleepNotification) { $0.userLeft() }
        observe(app, NSApplication.didBecomeActiveNotification) { $0.userReturned() }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { if NSApp.isActive { $0.userReturned() } }

        // Persist launch timestamp after registering observers so the very first launch records `lastSeen`.
        userReturned()
    }

    func stop() {
        for (center, token) in observers {
            center.removeObserver(token)
        }
        observers.removeAll()
        persistsToDefaults = false
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, _ handle: @escaping @MainActor (CatchUpState) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                handle(self)
            }
        }
        observers.append((center, token))
    }

    func userLeft(now: Date = Date()) {
        guard !isAway else { return }
        isAway = true
        remember(now)
    }

    func userReturned(now: Date = Date()) {
        guard isAway else { return }
        isAway = false
        // A catch-up that was never closed keeps its earlier start.
        if awaySince == nil, let lastSeen, CatchUp.wasAwayLongEnough(since: lastSeen, now: now) {
            awaySince = lastSeen
            isManualLastDay = false
        }
        remember(now)
    }

    private func remember(_ date: Date) {
        lastSeen = date
        if persistsToDefaults {
            UserDefaults.standard.set(date, forKey: Self.lastSeenKey)
        }
    }

    func open(since date: Date, isManualLastDay: Bool = false) {
        awaySince = date
        self.isManualLastDay = isManualLastDay
        isOpen = true
    }

    func close() {
        isOpen = false
        awaySince = nil
        isManualLastDay = false
        sentences = [:]
    }

    func setSentence(_ text: String, for row: InboxRowSummary) {
        sentences[row.id] = (row.updatedAt, text)
    }

    func sentence(for row: InboxRowSummary) -> String? {
        sentences[row.id].flatMap { $0.updatedAt == row.updatedAt ? $0.text : nil }
    }
}

extension WorkspaceController {
    /// Nil when there is nothing worth catching up on.
    var currentCatchUp: CatchUp? {
        guard let since = catchUp.awaySince else { return nil }
        let visible = allWorkRows.filter { !pendingRemovedThreadIds.contains($0.id) }
        let result = CatchUp(rows: visible, since: since)
        return catchUp.isOpen || result.needsYou.count >= CatchUp.fewestMessages ? result : nil
    }

    func openLastDayCatchUp() {
        selectInboxRoot()
        catchUp.open(since: Date().addingTimeInterval(-86_400), isManualLastDay: true)
    }

    /// Finds what to show for each message, one after the other.
    func loadCatchUpSentences() async {
        for row in (currentCatchUp?.needsYou ?? []).prefix(CatchUpState.mostShown) where catchUp.sentence(for: row) == nil {
            guard !Task.isCancelled else { return }
            let detail = try? await database.fetchThreadDetail(id: row.id)
            let open = detail.flatMap { LocalWriter.unansweredText(in: $0.messages) }
            let pick = catchUp.pick, sender = open?.sender ?? row.senderName
            let text = await CatchUp.keySentence(of: open?.text ?? row.preview) { await pick($0, sender) }
            guard !Task.isCancelled, catchUp.isOpen else { return }
            catchUp.setSentence(text, for: row)
        }
    }
}
