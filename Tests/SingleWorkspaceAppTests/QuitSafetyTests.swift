import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

/// Each test writes a real database file and opens it again, as a relaunch does.
/// Rows use a connector that always refuses delivery locally, so nothing can reach the network.
@Suite("Nothing the user wrote is lost when Copycat quits")
@MainActor
final class QuitSafetyTests {
    private let maya = "thread-maya"
    private let sam = "thread-sam"
    private let path = FileManager.default.temporaryDirectory.appendingPathComponent("quit-\(UUID().uuidString).sqlite").path

    deinit {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func launch(undoWindowSeconds: Double = 60) async throws -> WorkspaceController {
        let database = try LocalDatabase(path: path)
        try await database.upsertThreads([thread(maya, "Maya Chen"), thread(sam, "Sam Patel")], preserveUserBucket: false, pruneSource: nil)
        let controller = WorkspaceController(inMemory: true, database: database, undoWindowSeconds: undoWindowSeconds)
        await controller.restoreDraftsFromDisk()
        await controller.reloadAll()
        return controller
    }

    private func thread(_ id: String, _ sender: String) -> ThreadDetail {
        ThreadDetail(
            summary: InboxRowSummary(
                id: id, source: .whatsapp, scope: .work, bucket: .needsYou, replyState: .needsYourReply,
                priority: .high, isUnread: true, senderName: sender, title: "Question", preview: "Can you look?",
                updatedAt: Date(), externalId: id, recipientType: "people", recipientTarget: sender
            ),
            whereLabel: sender,
            messages: [MessageItem(id: "msg-\(id)", threadId: id, authorName: sender, isFromUser: false, body: "Can you look?", timestamp: Date())]
        )
    }

    private func send(_ text: String, to id: String, with controller: WorkspaceController) async {
        await controller.openThread(id: id)
        controller.draftText = text
        await controller.sendHumanReply()
    }

    @Test("Reply, New Message and agent drafts are still there after a relaunch")
    func draftsSurviveRelaunch() async throws {
        let first = try await launch()
        await first.openThread(id: maya)
        first.draftText = "Half a thought"
        await first.openThread(id: sam)
        first.draftText = "Another one"
        first.composeDraft.to = "jordan@example.com"
        first.composeDraft.body = "Plan for Friday"
        first.unifiedComposerText = "Run the tests again"
        #expect(await first.prepareToQuit { _ in .stay })

        let second = try await launch()
        await second.openThread(id: maya)
        #expect(second.draftText == "Half a thought")
        await second.openThread(id: sam)
        #expect(second.draftText == "Another one")
        #expect(second.composeDraft.to == "jordan@example.com")
        #expect(second.composeDraft.body == "Plan for Friday")
        #expect(second.unifiedComposerText == "Run the tests again")
    }

    @Test("Typing is saved without quitting, so a crash loses nothing")
    func typingIsSavedOnItsOwn() async throws {
        let first = try await launch()
        await first.openThread(id: maya)
        first.draftText = "Typed just before a crash"
        for _ in 0..<100 where await first.database.loadUnsentDrafts()?.contains("just before a crash") != true {
            try await Task.sleep(nanoseconds: 50_000_000)
        }

        let second = try await launch()
        await second.openThread(id: maya)
        #expect(second.draftText == "Typed just before a crash")
    }

    @Test("A deleted draft doesn't come back")
    func deletedDraftStaysDeleted() async throws {
        let first = try await launch()
        await first.openThread(id: maya)
        first.draftText = "Never mind"
        await first.saveDraftsNow()
        first.draftText = ""
        #expect(await first.prepareToQuit { _ in .stay })

        let second = try await launch()
        await second.openThread(id: maya)
        #expect(second.draftText.isEmpty)
    }

    @Test("Quitting asks about a message in its undo window, and keeping it returns it as a draft")
    func keepAsDraft() async throws {
        let first = try await launch()
        await send("On my way", to: maya, with: first)
        var asked: [String] = []
        #expect(await first.prepareToQuit { asked = $0; return .keepAsDrafts })
        #expect(asked == ["Maya Chen"])

        let second = try await launch()
        await second.openThread(id: maya)
        #expect(second.draftText == "On my way")
        #expect(!second.hasMessagesInFlight)
    }

    @Test("Cancelling the quit keeps the message queued and undoable")
    func stayKeepsMessageQueued() async throws {
        let controller = try await launch()
        await send("On my way", to: maya, with: controller)
        #expect(await controller.prepareToQuit { _ in .stay } == false)
        #expect(await controller.outboxEngine.pendingCount() == 1)
        await controller.undoLastAction()
        #expect(controller.draftText == "On my way")
    }

    @Test("If sending on quit fails, Copycat stays open with the text back")
    func failedSendStopsQuit() async throws {
        let controller = try await launch()
        await send("On my way", to: maya, with: controller)
        #expect(await controller.prepareToQuit { _ in .sendNow } == false)
        #expect(controller.draftText == "On my way")
        #expect(controller.activeToast?.isError == true)
    }

    @Test("After a crash inside the undo window, the message returns and the user is told")
    func crashInsideUndoWindow() async throws {
        let first = try await launch()
        await send("On my way", to: maya, with: first)

        let second = try await launch()
        #expect(second.activeToast?.message.contains("wasn't sent") == true)
        await second.openThread(id: maya)
        #expect(second.draftText == "On my way")

        let third = try await launch()
        await third.openThread(id: maya)
        #expect(third.draftText == "On my way")
        #expect(third.activeToast == nil)
    }

    @Test("After a crash mid-delivery, it says the message may have arrived")
    func crashDuringDelivery() async throws {
        let first = try await launch()
        await send("On my way", to: maya, with: first)
        let id = try #require(first.activeToast?.undoActionId)
        try await first.database.updateOutboxStatus(id: id, status: .sending)

        let second = try await launch()
        #expect(second.activeToast?.message.contains("Check if it arrived") == true)
    }

    @Test("A message that did go out isn't offered again")
    func deliveredMessageIsNotRestored() async throws {
        let first = try await launch()
        await send("On my way", to: maya, with: first)
        let id = try #require(first.activeToast?.undoActionId)
        try await first.database.updateOutboxStatus(id: id, status: .dispatched)

        let second = try await launch()
        await second.openThread(id: maya)
        #expect(second.draftText.isEmpty)
        #expect(second.activeToast == nil)
    }
}
