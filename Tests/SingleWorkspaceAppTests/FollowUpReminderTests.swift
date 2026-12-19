import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("Unanswered chats come back")
@MainActor
struct FollowUpReminderTests {
    private let id = "teams-live-maya"
    private let sentAt = Date().addingTimeInterval(-6 * 86_400)

    private func message(_ body: String, fromYou: Bool, at date: Date) -> MessageItem {
        MessageItem(id: "m-\(body.hashValue)", threadId: id, authorName: fromYou ? "You" : "Maya Chen", isFromUser: fromYou, body: body, timestamp: date)
    }

    private var question: MessageItem { message("Any news?", fromYou: true, at: sentAt) }

    private var chat: ThreadDetail {
        ThreadDetail(
            summary: InboxRowSummary(
                id: id, source: .teams, scope: .work, bucket: .inProgress, replyState: .youReplied, priority: .low,
                isUnread: false, senderName: "Maya Chen", title: "Maya Chen", preview: "You: Any news?", updatedAt: sentAt,
                externalId: "19:maya", recipientType: "chat"
            ),
            whereLabel: "Teams", messages: [question]
        )
    }

    private func makeController() async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true)
        try await controller.database.upsertThreads([chat])
        await controller.reloadAll()
        return controller
    }

    private func row(_ controller: WorkspaceController) throws -> InboxRowSummary {
        try #require(controller.allWorkRows.first { $0.id == id })
    }

    @Test("It returns to Needs reply, stays through syncs, and Done ends it")
    func comesBackOnce() async throws {
        let controller = try await makeController()
        await controller.bringBackUnansweredChats { _ in [question] }
        #expect(try row(controller).bucket == .needsYou)
        #expect(FollowUp.label(for: try row(controller)) == "No reply in 6 days")
        #expect(controller.activeToast?.message.contains("Maya Chen") == true)

        try await controller.database.upsertThreads([chat])
        await controller.reloadAll()
        #expect(try row(controller).bucket == .needsYou)

        await controller.markDone(threadId: id)
        try await controller.database.upsertThreads([chat])
        await controller.bringBackUnansweredChats { _ in [question] }
        #expect(try row(controller).bucket == .closed)
    }

    @Test("An answer Copycat hadn't seen is shown as an answer, not as silence")
    func missedAnswer() async throws {
        let controller = try await makeController()
        let answer = message("Yes, Friday works. Can you book it?", fromYou: false, at: sentAt.addingTimeInterval(3600))
        await controller.bringBackUnansweredChats { _ in [question, answer] }
        #expect(try row(controller).bucket == .needsYou)
        #expect(try row(controller).replyState == .needsYourReply)
        #expect(try row(controller).isUnread == true)
        #expect(try row(controller).preview.contains("Friday works"))
        #expect(FollowUp.label(for: try row(controller)) == nil)
        #expect(controller.activeToast == nil)
    }

    @Test("If the chat can't be checked, nothing is claimed")
    func failedCheck() async throws {
        let controller = try await makeController()
        await controller.bringBackUnansweredChats { _ in throw URLError(.notConnectedToInternet) }
        #expect(try row(controller).bucket == .inProgress)
    }
}
