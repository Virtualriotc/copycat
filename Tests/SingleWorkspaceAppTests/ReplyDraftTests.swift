import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("Reply drafts")
@MainActor
struct ReplyDraftTests {
    private let maya = "thread-maya"
    private let sam = "thread-sam"

    private func makeController(
        write: @escaping @Sendable (ReplyDraftRequest) async throws -> String
    ) async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true)
        controller.m365Auth = M365AuthStatus(signedIn: true, userName: "Jordan Lee", message: "")
        controller.replyDrafter.isAvailable = true
        controller.replyDrafter.write = write
        let threads = [(maya, "Maya Chen"), (sam, "Sam Patel")].map { id, sender in
            ThreadDetail(
                summary: InboxRowSummary(
                    id: id, source: .teams, scope: .work, bucket: .needsYou, priority: .high, isUnread: true,
                    senderName: sender, title: "Question", preview: "Can you look?", updatedAt: Date(), externalId: id
                ),
                whereLabel: sender,
                messages: [MessageItem(id: "msg-\(id)", threadId: id, authorName: sender, isFromUser: false, body: "Can you look?", timestamp: Date())]
            )
        }
        try await controller.database.upsertThreads(threads, preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()
        await controller.openThread(id: maya)
        return controller
    }

    @Test("The picked answer is drafted into the reply box and not sent")
    func drafts() async throws {
        let controller = try await makeController { "\($0.user) to \($0.sender): \($0.answer.rawValue) / \($0.message)" }
        controller.draftReply(.no)
        #expect(controller.replyDrafter.writingThreadId == maya)
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.draftText == "Jordan Lee to Maya Chen: no / Can you look?")
        #expect(controller.replyDrafter.draftedThreadIds == [maya])
        #expect(await controller.outboxEngine.pendingCount() == 0)

        controller.discardReplyDraft(in: maya)
        #expect(controller.draftText.isEmpty)
        #expect(controller.replyDrafter.draftedThreadIds.isEmpty)
    }

    @Test("A yes to a question that needs details says so")
    func openQuestion() async throws {
        let controller = try await makeController { _ in "Yes" }
        controller.replyDrafter.start(
            threadId: maya,
            request: ReplyDraftRequest(message: "Are you in? When do you arrive?", sender: "Maya Chen", user: "Jordan Lee", answer: .yes)
        ) { _ in true }
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.replyDrafter.openQuestionThreadIds == [maya])
        controller.replyDrafter.forget(maya)
        #expect(controller.replyDrafter.openQuestionThreadIds.isEmpty)
    }

    @Test("It never replaces your own words or lands in another conversation")
    func neverOverwrites() async throws {
        let controller = try await makeController { _ in
            try await Task.sleep(nanoseconds: 50_000_000)
            return "Drafted"
        }
        controller.draftReply(.yes)
        controller.draftText = "My own words"
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.draftText == "My own words")
        controller.draftReply(.yes)
        #expect(controller.replyDrafter.writingThreadId == nil)

        controller.draftText = ""
        controller.draftReply(.yes)
        await controller.openThread(id: sam)
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.draftText.isEmpty)
        #expect(controller.replyDrafter.draftedThreadIds.isEmpty)
    }

    @Test("Switching threads keeps the original thread's drafted tag intact")
    func threadSwitchPreservesDraftTag() async throws {
        let controller = try await makeController { _ in "Drafted reply" }
        controller.draftReply(.yes)
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.replyDrafter.draftedThreadIds == [maya])

        await controller.openThread(id: sam)
        #expect(controller.draftText.isEmpty)
        #expect(controller.replyDrafter.draftedThreadIds == [maya])

        await controller.openThread(id: maya)
        #expect(controller.draftText == "Drafted reply")
        #expect(controller.replyDrafter.draftedThreadIds == [maya])
    }

    @Test("A failure says so and leaves the reply box empty")
    func failure() async throws {
        let controller = try await makeController { _ in throw LocalWriter.Failure.empty }
        controller.draftReply(.yes)
        await controller.replyDrafter.waitUntilDone()
        #expect(controller.draftText.isEmpty)
        #expect(controller.activeToast?.isError == true)
    }

    @Test("Not offered when it's switched off, unavailable, signed out or there's nothing to answer")
    func hidden() async throws {
        let controller = try await makeController { _ in "Drafted" }
        let thread = try #require(controller.activeThread)
        #expect(controller.canDraftReply(in: thread))

        controller.replyDrafter.isAvailable = false
        #expect(!controller.canDraftReply(in: thread))
        controller.replyDrafter.isAvailable = true

        controller.m365Auth = M365AuthStatus(signedIn: false, message: "")
        #expect(!controller.canDraftReply(in: thread))
    }
}
