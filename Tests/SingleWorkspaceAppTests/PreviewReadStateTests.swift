import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("Only opening a message marks it read")
@MainActor
struct PreviewReadStateTests {
    private let first = "outlook-live-1"
    private let second = "outlook-live-2"

    private func makeController() async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true)
        let mails = [(first, "Maya Chen", 0.0), (second, "Sam Patel", -60.0)].map { id, sender, offset in
            ThreadDetail(
                summary: InboxRowSummary(
                    id: id, source: .outlook, scope: .work, bucket: .needsYou, priority: .high, isUnread: true,
                    senderName: sender, title: "Question from \(sender)", preview: "Can you take a look?",
                    updatedAt: Date().addingTimeInterval(offset), externalId: id, recipientType: "mail"
                ),
                whereLabel: sender,
                messages: [MessageItem(id: "msg-\(id)", threadId: id, authorName: sender, isFromUser: false, body: "Hi", timestamp: Date())]
            )
        }
        try await controller.database.upsertThreads(mails, preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()
        return controller
    }

    private func isUnread(_ id: String, in controller: WorkspaceController) async throws -> Bool {
        let stored = try #require(await controller.database.fetchThreadDetail(id: id)).summary.isUnread
        #expect(controller.allWorkRows.first { $0.id == id }?.isUnread == stored)
        return stored
    }

    /// Showing the first message runs in its own task.
    private func openOutlook(_ controller: WorkspaceController) async throws {
        controller.selectOutlookView()
        for _ in 0..<200 where controller.activeThread == nil {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        #expect(controller.activeThread?.id == first)
    }

    @Test("Entering Outlook shows the first email but leaves it unread")
    func enteringOutlookKeepsUnread() async throws {
        let controller = try await makeController()
        try await openOutlook(controller)
        #expect(try await isUnread(first, in: controller))
    }

    @Test("Choosing the shown email marks it read")
    func choosingMarksRead() async throws {
        let controller = try await makeController()
        try await openOutlook(controller)
        await controller.openThread(id: first)
        #expect(try await !isUnread(first, in: controller))
        #expect(controller.activeThread?.summary.isUnread == false)
    }

    @Test("Stepping to the next email marks only that one read")
    func steppingMarksOnlyTheNext() async throws {
        let controller = try await makeController()
        try await openOutlook(controller)
        await controller.stepThread(delta: 1)
        #expect(try await isUnread(first, in: controller))
        #expect(try await !isUnread(second, in: controller))
    }

    @Test("Starting a reply to the shown email marks it read")
    func replyingMarksRead() async throws {
        let controller = try await makeController()
        try await openOutlook(controller)
        controller.focusReplyComposer()
        for _ in 0..<200 where controller.allWorkRows.first(where: { $0.id == first })?.isUnread == true {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(try await !isUnread(first, in: controller))
    }
}
