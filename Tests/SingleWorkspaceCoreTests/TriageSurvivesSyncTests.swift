import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("A sync with nothing new keeps what you did")
struct TriageSurvivesSyncTests {
    private func mail(from address: String = "maya@example.com") -> ThreadDetail {
        M365MCPClient.buildOutlookThread(rawMail: [
            "id": "m1", "subject": "Budget question", "bodyPreview": "Can you approve this?", "isRead": true,
            "receivedDateTime": "2026-12-18T11:40:00Z",
            "from": ["emailAddress": ["name": "Maya Chen", "address": address]]
        ], myEmail: "jordan@example.com")!
    }

    private func chat(lastFromYou: Bool, at date: Date) -> ThreadDetail {
        ThreadDetail(
            summary: InboxRowSummary(
                id: "teams-live-1", source: .teams, scope: .work,
                bucket: lastFromYou ? .inProgress : .needsYou,
                replyState: lastFromYou ? .youReplied : .needsYourReply,
                priority: .low, isUnread: !lastFromYou, senderName: "Maya Chen", title: "Maya Chen",
                preview: "Any news?", updatedAt: date, externalId: "1", recipientType: "chat"
            ),
            whereLabel: "Teams",
            messages: [MessageItem(id: "t1", threadId: "teams-live-1", authorName: lastFromYou ? "You" : "Maya Chen",
                                   isFromUser: lastFromYou, body: "Any news?", timestamp: date)]
        )
    }

    @Test("An email you answered stays answered")
    func answeredEmailStaysAnswered() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let thread = mail()
        try await db.upsertThreads([thread])
        try await db.appendMessage(
            MessageItem(id: "sent-1", threadId: thread.id, authorName: "You", isFromUser: true, body: "Approved", timestamp: Date()),
            clearDraft: true
        )
        try await db.updateReplyState(threadId: thread.id, replyState: .youReplied, bucket: .inProgress, preview: "You: Approved")
        let sentAt = try #require(await db.fetchThreadDetail(id: thread.id)).summary.updatedAt

        for _ in 0..<2 { try await db.upsertThreads([thread]) }
        let after = try #require(await db.fetchThreadDetail(id: thread.id))
        #expect(after.summary.bucket == .inProgress)
        #expect(after.summary.replyState == .youReplied)
        #expect(after.summary.preview == "You: Approved")
        #expect(abs(after.summary.updatedAt.timeIntervalSince(sentAt)) < 0.01)
        #expect(after.messages.last?.body == "Approved")
    }

    @Test("A muted email you moved to Needs reply stays there")
    func promotedEmailStays() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let thread = mail(from: "newsletter@example.com")
        try await db.upsertThreads([thread])
        #expect(thread.summary.bucket == .hidden)
        try await db.updateBucket(threadId: thread.id, bucket: .needsYou, hiddenReason: nil, markRead: false)
        for _ in 0..<2 { try await db.upsertThreads([thread]) }
        #expect(try await db.fetchThreadDetail(id: thread.id)?.summary.bucket == .needsYou)
    }

    @Test("A chat that came back from snooze stays in Needs reply until something happens")
    func wokenChatStays() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let start = Date().addingTimeInterval(-3600)
        let thread = chat(lastFromYou: true, at: start)
        try await db.upsertThreads([thread])
        try await db.snoozeThread(threadId: thread.id, until: Date().addingTimeInterval(-1))
        #expect(try await db.wakeDueSnoozedThreads() == [thread.id])
        for _ in 0..<2 { try await db.upsertThreads([thread]) }
        #expect(try await db.fetchThreadDetail(id: thread.id)?.summary.bucket == .needsYou)

        // Answering from Teams itself is something new, so it moves on.
        try await db.upsertThreads([chat(lastFromYou: true, at: Date())])
        #expect(try await db.fetchThreadDetail(id: thread.id)?.summary.bucket == .inProgress)
    }

    @Test("A snooze that ends during a sync still wakes email, Teams, and Orca threads")
    func snoozeEndingDuringSync() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let email = mail()
        let teams = chat(lastFromYou: true, at: Date().addingTimeInterval(-600))
        let orca = ThreadDetail(
            summary: InboxRowSummary(
                id: "orca-wt-1", source: .orca, scope: .work,
                bucket: .inProgress, replyState: .working,
                priority: .medium, isUnread: false, senderName: "Claude", title: "Refactor auth",
                preview: "Running tests",
                agentHarness: .claude, agentState: .working,
                updatedAt: Date().addingTimeInterval(-600)
            ),
            whereLabel: "Orca",
            messages: []
        )
        try await db.upsertThreads([email, teams, orca])
        let expired = Date().addingTimeInterval(-1)
        try await db.snoozeThread(threadId: email.id, until: expired)
        try await db.snoozeThread(threadId: teams.id, until: expired)
        try await db.snoozeThread(threadId: orca.id, until: expired)

        try await db.upsertThreads([email, teams, orca])
        let woken = Set(try await db.wakeDueSnoozedThreads())
        #expect(woken == Set([email.id, teams.id, orca.id]))
        #expect(try await db.fetchThreadDetail(id: email.id)?.summary.bucket == .needsYou)
        #expect(try await db.fetchThreadDetail(id: teams.id)?.summary.bucket == .needsYou)
        #expect(try await db.fetchThreadDetail(id: orca.id)?.summary.bucket == .needsYou)
    }

    @Test("A new message still brings a chat back")
    func newMessageWins() async throws {
        let db = try LocalDatabase(path: ":memory:")
        try await db.upsertThreads([chat(lastFromYou: true, at: Date().addingTimeInterval(-600))])
        try await db.upsertThreads([chat(lastFromYou: false, at: Date())])
        let after = try await db.fetchThreadDetail(id: "teams-live-1")
        #expect(after?.summary.bucket == .needsYou)
        #expect(after?.summary.isUnread == true)
    }

    @Test("Woken snoozed idle Orca session keeps needsYourReply across subsequent unchanged sync")
    func wokenOrcaSessionSurvivesSync() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let idleOrca = ThreadDetail(
            summary: InboxRowSummary(
                id: "orca-wt-idle", source: .orca, scope: .work,
                bucket: .closed, replyState: .none,
                priority: .low, isUnread: false, senderName: "Claude", title: "Done branch",
                preview: "Completed",
                agentHarness: .claude, agentState: .done,
                updatedAt: Date().addingTimeInterval(-600)
            ),
            whereLabel: "Orca",
            messages: []
        )
        try await db.upsertThreads([idleOrca])
        try await db.snoozeThread(threadId: idleOrca.id, until: Date().addingTimeInterval(-5))
        let woken = try await db.wakeDueSnoozedThreads()
        #expect(woken == [idleOrca.id])

        // Next 12s unchanged Orca sync must preserve both bucket=.needsYou and replyState=.needsYourReply
        try await db.upsertThreads([idleOrca], preserveUserBucket: true, pruneSource: .orca)
        let after = try await db.fetchThreadDetail(id: idleOrca.id)
        #expect(after?.summary.bucket == .needsYou)
        #expect(after?.summary.replyState == .needsYourReply)
        #expect(after?.summary.whyBadge == "Snooze ended")
    }
}
