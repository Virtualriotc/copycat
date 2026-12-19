import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Follow-up reminders")
struct FollowUpTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }()

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    private func message(_ body: String, fromYou: Bool = true, at date: Date) -> MessageItem {
        MessageItem(id: "m1", threadId: "t1", authorName: fromYou ? "You" : "Maya Chen", isFromUser: fromYou, body: body, timestamp: date)
    }

    @Test("A question is due after three working days, so a weekend doesn't count")
    func workingDays() {
        let monday = message("Any news?", at: date("2026-12-07T10:00:00Z"))
        #expect(!FollowUp.isDue(monday, now: date("2026-12-10T09:00:00Z"), calendar: calendar))
        #expect(FollowUp.isDue(monday, now: date("2026-12-10T10:00:00Z"), calendar: calendar))

        let thursday = message("Any news?", at: date("2026-12-10T10:00:00Z"))
        #expect(!FollowUp.isDue(thursday, now: date("2026-12-14T12:00:00Z"), calendar: calendar))
        #expect(FollowUp.isDue(thursday, now: date("2026-12-15T10:00:00Z"), calendar: calendar))
    }

    @Test("Only your own recent question counts")
    func onlyQuestions() {
        let sent = date("2026-12-07T10:00:00Z")
        let later = date("2026-12-11T10:00:00Z")
        #expect(!FollowUp.isDue(message("Thanks!", at: sent), now: later, calendar: calendar))
        #expect(!FollowUp.isDue(message("See https://example.com/a?b=1", at: sent), now: later, calendar: calendar))
        #expect(!FollowUp.isDue(message("Any news?", fromYou: false, at: sent), now: later, calendar: calendar))
        #expect(!FollowUp.isDue(message("Any news?", at: sent), now: date("2026-12-22T10:00:00Z"), calendar: calendar))
    }

    private func waitingChat(_ id: String, body: String, sentAt: Date) -> ThreadDetail {
        ThreadDetail(
            summary: InboxRowSummary(
                id: id, source: .teams, scope: .work, bucket: .inProgress, replyState: .youReplied, priority: .low,
                isUnread: false, senderName: "Maya Chen", title: "Maya Chen", preview: body, updatedAt: sentAt,
                externalId: id, recipientType: "chat"
            ),
            whereLabel: "Teams",
            messages: [MessageItem(id: "m-\(id)", threadId: id, authorName: "You", isFromUser: true, body: body, timestamp: sentAt)]
        )
    }

    @Test("A waiting question outlives the newest chats a sync returns, other quiet chats don't")
    func keptUntilDue() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let sent = Date().addingTimeInterval(-6 * 86_400)
        let question = waitingChat("teams-live-q", body: "Any news?", sentAt: sent)
        let thanks = waitingChat("teams-live-t", body: "Thanks!", sentAt: sent)
        let ancient = waitingChat("teams-live-a", body: "Any news?", sentAt: Date().addingTimeInterval(-20 * 86_400))
        try await db.upsertThreads([question, thanks, ancient])
        try await db.upsertThreads([], pruneSource: .teams)
        #expect(try await db.fetchSummaries().map(\.id) == ["teams-live-q"])
        #expect(try await db.chatsDueForFollowUp().map(\.id) == ["teams-live-q"])
    }

    @Test("The label counts days and only appears on chats that came back")
    func label() {
        let now = Date()
        var row = waitingChat("teams-live-q", body: "Any news?", sentAt: now.addingTimeInterval(-4 * 86_400 - 60)).summary
        #expect(FollowUp.label(for: row, now: now) == nil)
        row.bucket = .needsYou
        #expect(FollowUp.label(for: row, now: now) == "No reply in 4 days")
        row.whyBadge = "Snooze ended"
        #expect(FollowUp.label(for: row, now: now) == nil)
        row.whyBadge = nil
        row.replyState = .needsYourReply
        #expect(FollowUp.label(for: row, now: now) == nil)
    }
}
