import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

/// Runs against an in-memory database. Rows use a connector whose delivery is a local stub,
/// so nothing in this suite can reach the network.
@Suite("Drafts stay with the conversation they were written in")
@MainActor
struct DraftSafetyTests {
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

    @Test("Switching quickly never puts one person's draft in another person's composer")
    func fastSwitchingKeepsDraftsApart() async throws {
        for _ in 0..<40 {
            let controller = try await makeController()
            await controller.openThread(id: maya)
            controller.draftText = "Private note for Maya"
            await controller.openThread(id: sam)

            let back = Task { @MainActor in await controller.openThread(id: maya) }
            let forward = Task { @MainActor in await controller.openThread(id: sam) }
            _ = await (back.value, forward.value)

            #expect(controller.openThreadId == sam)
            #expect(controller.activeThread?.id == sam)
            #expect(controller.draftText.isEmpty)

            await controller.openThread(id: maya)
            #expect(controller.draftText == "Private note for Maya")
        }
    }

    @Test("Skipping past a thread keeps its saved draft and leaves it unread")
    func skippingPastKeepsDraftAndUnread() async throws {
        let controller = try await makeController()
        await controller.openThread(id: maya)
        controller.draftText = "Half-written"
        await controller.openThread(id: sam)
        await controller.toggleUnread(threadId: maya)

        let back = Task { @MainActor in await controller.openThread(id: maya) }
        let forward = Task { @MainActor in await controller.openThread(id: sam) }
        _ = await (back.value, forward.value)

        let skipped = try #require(try await controller.database.fetchThreadDetail(id: maya))
        #expect(skipped.summary.isUnread)
        await controller.openThread(id: maya)
        #expect(controller.draftText == "Half-written")
    }

    @Test("Opening the conversation that is already open keeps the text being typed")
    func reopeningKeepsTypedText() async throws {
        let controller = try await makeController()
        await controller.openThread(id: maya)
        controller.draftText = "Still typing"
        await controller.openThread(id: maya)
        #expect(controller.draftText == "Still typing")
    }

    @Test("Opening a conversation marks it read")
    func openingMarksRead() async throws {
        let controller = try await makeController()
        await controller.openThread(id: maya)
        #expect(controller.activeThread?.summary.isUnread == false)
        let stored = try #require(try await controller.database.fetchThreadDetail(id: maya))
        #expect(!stored.summary.isUnread)
    }

    @Test("A message from New Message leaves the reply already drafted in that chat alone")
    func composedMessageKeepsExistingDraft() async throws {
        let controller = try await makeController()
        await controller.openThread(id: sam)
        controller.draftText = "Longer reply, not ready"
        await controller.openThread(id: maya)

        await controller.sendComposedTeamsMessage(threadId: sam, text: "Quick heads-up")

        #expect(controller.sendingThreadIds == [sam])
        #expect(controller.openThreadId == sam)
        #expect(controller.draftText == "Longer reply, not ready")
        await controller.undoLastAction()
    }
}
