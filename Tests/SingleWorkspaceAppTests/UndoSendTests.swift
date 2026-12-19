import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

/// In-memory database and a locally stubbed connector: nothing here can reach the network.
@Suite("Undo takes back a queued send and returns its text")
@MainActor
struct UndoSendTests {
    private let maya = "thread-maya"
    private let sam = "thread-sam"

    private func makeThread(id: String, sender: String) -> ThreadDetail {
        ThreadDetail(
            summary: InboxRowSummary(
                id: id,
                source: .whatsapp,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: sender,
                title: "Question from \(sender)",
                preview: "Can you take a look?",
                updatedAt: Date(),
                externalId: id,
                recipientType: "people",
                recipientTarget: sender
            ),
            whereLabel: sender,
            messages: [
                MessageItem(id: "msg-\(id)", threadId: id, authorName: sender, isFromUser: false, body: "Can you take a look?", timestamp: Date())
            ]
        )
    }

    private func makeController() async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true)
        try await controller.database.upsertThreads(
            [makeThread(id: maya, sender: "Maya Chen"), makeThread(id: sam, sender: "Sam Patel")],
            preserveUserBucket: false,
            pruneSource: nil
        )
        await controller.reloadAll()
        return controller
    }

    private func send(_ text: String, to id: String, with controller: WorkspaceController) async {
        await controller.openThread(id: id)
        controller.draftText = text
        await controller.sendHumanReply()
    }

    @Test("Undo returns the text to the composer")
    func undoReturnsText() async throws {
        let controller = try await makeController()
        await send("On my way", to: maya, with: controller)
        #expect(controller.draftText.isEmpty)

        await controller.undoLastAction()

        #expect(controller.draftText == "On my way")
        #expect(controller.sendingThreadIds.isEmpty)
        #expect(await controller.outboxEngine.pendingCount() == 0)
    }

    @Test("Undo still cancels the send after another toast has replaced the countdown")
    func undoWorksAfterAnotherToast() async throws {
        let controller = try await makeController()
        await send("On my way", to: maya, with: controller)
        controller.showToast(ToastPayload(message: "Workspace synced"))

        await controller.undoLastAction()

        #expect(await controller.outboxEngine.pendingCount() == 0)
        #expect(controller.draftText == "On my way")
    }

    @Test("Undo cancels the latest send only, then the one before it")
    func undoWalksBackThroughSends() async throws {
        let controller = try await makeController()
        await send("For Maya", to: maya, with: controller)
        await send("For Sam", to: sam, with: controller)

        await controller.undoLastAction()
        #expect(controller.sendingThreadIds == [maya])
        #expect(controller.draftText == "For Sam")

        await controller.undoLastAction()
        #expect(controller.sendingThreadIds.isEmpty)
        await controller.openThread(id: maya)
        #expect(controller.draftText == "For Maya")
    }

    @Test("Undo keeps anything typed since the send")
    func undoKeepsNewerText() async throws {
        let controller = try await makeController()
        await send("First", to: maya, with: controller)
        controller.draftText = "Second"

        await controller.undoLastAction()

        #expect(controller.draftText == "First\n\nSecond")
    }

    @Test("The Undo button on a triage toast reverses the triage, not a queued send")
    func toastButtonMatchesItsToast() async throws {
        let controller = try await makeController()
        await send("For Maya", to: maya, with: controller)
        await controller.markDone(threadId: sam)
        let toast = try #require(controller.activeToast)

        await controller.undoFromToast(toast)

        let restored = try #require(try await controller.database.fetchThreadDetail(id: sam))
        #expect(restored.summary.bucket == .needsYou)
        #expect(controller.sendingThreadIds == [maya])
        await controller.undoLastAction()
    }

    @Test("Closing New Message keeps the draft, and Discard clears it")
    func composeDraftSurvivesClosing() async throws {
        let controller = try await makeController()
        controller.openCompose()
        controller.composeDraft.to = "jordan@example.com"
        controller.composeDraft.body = "Draft"
        controller.closeCompose()
        controller.openCompose()
        #expect(controller.composeDraft.body == "Draft")

        controller.discardComposeDraft()
        #expect(controller.composeDraft.isEmpty)
        #expect(!controller.isComposeOpen)
    }

    @Test("An email that could not be queued comes back as a draft")
    func unsentEmailReturns() async throws {
        let controller = try await makeController()
        controller.openCompose()
        controller.composeDraft.to = "jordan@example.com"
        controller.composeDraft.subject = "Plan"
        controller.composeDraft.body = "See you at 10"
        let written = controller.composeDraft

        await controller.sendComposeDraft()

        #expect(controller.composeDraft == written)
        #expect(controller.activeToast?.isError == true)
    }

    @Test("Forward preserves an existing compose draft, survives Esc when edited, and returns on failed queue")
    func forwardDraftSafetyAndParity() async throws {
        let controller = try await makeController()
        let outlook = ThreadDetail(
            summary: InboxRowSummary(
                id: "outlook-fwd-1",
                source: .outlook,
                scope: .work,
                bucket: .needsYou,
                replyState: .needsYourReply,
                priority: .high,
                isUnread: true,
                senderName: "Alex Rivera",
                title: "Q4 API Latency",
                preview: "Attached the p99 breakdown",
                updatedAt: Date(),
                externalId: "graph-msg-123"
            ),
            whereLabel: "Outlook",
            messages: [
                MessageItem(id: "m1", threadId: "outlook-fwd-1", authorName: "Alex Rivera", isFromUser: false, body: "Attached the p99 breakdown", timestamp: Date())
            ]
        )
        try await controller.database.upsertThreads([outlook], preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()

        // Existing unsent compose draft should not be lost when opening Forward and cancelling empty
        controller.openCompose()
        controller.composeDraft.to = "existing@example.com"
        controller.composeDraft.body = "Keep me"
        controller.closeCompose()

        controller.openForwardCompose(for: outlook)
        #expect(controller.composeDraft.isForward)
        #expect(controller.composeDraft.subject == "Fwd: Q4 API Latency")
        controller.closeCompose()
        #expect(!controller.composeDraft.isForward)
        #expect(controller.composeDraft.body == "Keep me")

        // Typed forward survives Esc and returns when delivery cannot be queued (signed out)
        controller.openForwardCompose(for: outlook)
        controller.composeDraft.to = "sam@example.com"
        controller.composeDraft.body = "FYI on p99"
        let forwardWritten = controller.composeDraft
        controller.closeCompose()
        #expect(controller.composeDraft == forwardWritten)

        await controller.sendComposeDraft()
        #expect(controller.composeDraft == forwardWritten)
        #expect(controller.activeToast?.isError == true)
    }
}
