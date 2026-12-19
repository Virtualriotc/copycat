import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("When the catch-up appears")
@MainActor
struct CatchUpStateTests {
    private let hour: TimeInterval = 3600

    private func makeController(messages: Int) async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true)
        controller.catchUp.pick = { _, _ in nil }
        let threads = (0..<messages).map { index in
            ThreadDetail(
                summary: InboxRowSummary(
                    id: "thread-\(index)", source: .teams, scope: .work, bucket: .needsYou, replyState: .needsYourReply,
                    priority: .high, isUnread: true, senderName: "Maya Chen", title: "Question", preview: "Can you…", updatedAt: Date()
                ),
                whereLabel: "Maya Chen",
                messages: [MessageItem(id: "msg-\(index)", threadId: "thread-\(index)", authorName: "Maya Chen", isFromUser: false, body: "Can you look at this?", timestamp: Date())]
            )
        }
        try await controller.database.upsertThreads(threads, preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()
        return controller
    }

    @Test("Only after two hours away, and only with enough new messages")
    func appears() async throws {
        let busy = try await makeController(messages: 3)
        busy.catchUp.userLeft(now: Date().addingTimeInterval(-1 * hour))
        busy.catchUp.userReturned()
        #expect(busy.currentCatchUp == nil)

        busy.catchUp.userLeft(now: Date().addingTimeInterval(-3 * hour))
        busy.catchUp.userReturned()
        #expect(busy.currentCatchUp?.needsYou.count == 3)

        let quiet = try await makeController(messages: 2)
        quiet.catchUp.userLeft(now: Date().addingTimeInterval(-3 * hour))
        quiet.catchUp.userReturned()
        #expect(quiet.currentCatchUp == nil)
    }

    @Test("Going away again keeps an unread catch-up, and closing ends it")
    func keepsStart() async throws {
        let controller = try await makeController(messages: 3)
        let left = Date().addingTimeInterval(-8 * hour)
        controller.catchUp.userLeft(now: left)
        controller.catchUp.userReturned(now: Date().addingTimeInterval(-4 * hour))
        controller.catchUp.userLeft(now: Date().addingTimeInterval(-3 * hour))
        controller.catchUp.userReturned()
        #expect(controller.catchUp.awaySince == left)

        controller.catchUp.close()
        #expect(controller.currentCatchUp == nil)
    }

    @Test("Opened, it shows the messages themselves, not the cut-off previews")
    func sentences() async throws {
        let controller = try await makeController(messages: 1)
        controller.openLastDayCatchUp()
        let row = try #require(controller.currentCatchUp?.needsYou.first)
        #expect(controller.catchUp.sentence(for: row) == nil)
        await controller.loadCatchUpSentences()
        #expect(controller.catchUp.sentence(for: row) == "Can you look at this?")
    }
}
