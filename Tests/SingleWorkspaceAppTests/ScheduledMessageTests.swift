import Foundation
import Testing
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

/// Rows use a connector that always refuses delivery locally, so nothing can reach the network.
@Suite("Messages scheduled for later")
@MainActor
final class ScheduledMessageTests {
    private let maya = "thread-maya"
    private let sam = "thread-sam"
    private let path = FileManager.default.temporaryDirectory.appendingPathComponent("later-\(UUID().uuidString).sqlite").path

    deinit {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    private func launch(source: SourceKind = .whatsapp) async throws -> WorkspaceController {
        let database = try LocalDatabase(path: path)
        let threads = [(maya, "Maya Chen"), (sam, "Sam Patel")].map { id, sender in
            ThreadDetail(
                summary: InboxRowSummary(
                    id: id, source: source, scope: .work, bucket: .needsYou, priority: .high, isUnread: true,
                    senderName: sender, title: "Question", preview: "Can you look?", updatedAt: Date(),
                    externalId: id, recipientType: "people", recipientTarget: sender
                ),
                whereLabel: sender,
                messages: [MessageItem(id: "msg-\(id)", threadId: id, authorName: sender, isFromUser: false, body: "Can you look?", timestamp: Date())]
            )
        }
        try await database.upsertThreads(threads, preserveUserBucket: false, pruneSource: nil)
        let controller = WorkspaceController(inMemory: true, database: database, undoWindowSeconds: 60)
        await controller.restoreDraftsFromDisk()
        await controller.reloadAll()
        return controller
    }

    private func schedule(_ text: String, to id: String, in seconds: TimeInterval, with controller: WorkspaceController) async {
        await controller.openThread(id: id)
        controller.draftText = text
        controller.openSendLater()
        await controller.scheduleMessage(at: Date().addingTimeInterval(seconds))
    }

    @Test("Scheduling empties the composer and sends nothing early")
    func waits() async throws {
        let controller = try await launch()
        await schedule("See you Monday", to: maya, in: 600, with: controller)
        #expect(controller.draftText.isEmpty)
        #expect(controller.sendLaterTarget == nil)
        #expect(controller.scheduledMessages(for: maya).map(\.text) == ["See you Monday"])

        await controller.sendDueMessages()
        #expect(await controller.outboxEngine.pendingCount() == 0)
        #expect(controller.scheduledMessages.count == 1)
    }

    @Test("It goes to its own conversation through the undo window, whatever is open")
    func sendsWhenDue() async throws {
        let controller = try await launch()
        await schedule("See you Monday", to: maya, in: 600, with: controller)
        await controller.openThread(id: sam)
        controller.draftText = "Still writing to Sam"

        await controller.sendDueMessages(now: Date().addingTimeInterval(700))
        #expect(await controller.outboxEngine.pendingCount() == 1)
        #expect(controller.isSending(threadId: maya))
        #expect(controller.scheduledMessages.isEmpty)
        #expect(controller.openThreadId == sam)
        #expect(controller.draftText == "Still writing to Sam")

        await controller.sendDueMessages(now: Date().addingTimeInterval(800))
        #expect(await controller.outboxEngine.pendingCount() == 1)
        await controller.undoLastAction()
        await controller.openThread(id: maya)
        #expect(controller.draftText == "See you Monday")
    }

    @Test("It survives a relaunch, and comes back as a draft when far too late")
    func relaunch() async throws {
        let first = try await launch()
        await schedule("See you Monday", to: maya, in: 600, with: first)

        let second = try await launch()
        #expect(second.scheduledMessages.map(\.text) == ["See you Monday"])
        await second.sendDueMessages(now: Date().addingTimeInterval(600 + 3700))
        #expect(await second.outboxEngine.pendingCount() == 0)
        #expect(second.scheduledMessages.isEmpty)
        #expect(second.activeToast?.isError == true)

        let third = try await launch()
        #expect(third.scheduledMessages.isEmpty)
        await third.openThread(id: maya)
        #expect(third.draftText == "See you Monday")
    }

    @Test("Edit puts the text back and cancels the time")
    func edit() async throws {
        let controller = try await launch()
        await schedule("See you Monday", to: maya, in: 600, with: controller)
        let id = try #require(controller.scheduledMessages.first?.id)
        await controller.editScheduledMessage(id: id)
        #expect(controller.draftText == "See you Monday")
        #expect(controller.scheduledMessages.isEmpty)
    }

    @Test("When signed out at that time, the text is kept")
    func signedOut() async throws {
        let controller = try await launch(source: .teams)
        await schedule("See you Monday", to: maya, in: 600, with: controller)
        var mail = ComposeDraft()
        mail.to = "maya@example.com"
        mail.body = "The plan"
        controller.scheduledMessages.append(
            ScheduledMessage(id: "mail", recipient: mail.to, content: .compose(mail), sendAt: Date().addingTimeInterval(600))
        )
        await controller.sendDueMessages(now: Date().addingTimeInterval(700))
        #expect(await controller.outboxEngine.pendingCount() == 0)
        #expect(controller.scheduledMessages.isEmpty)
        #expect(controller.draftText == "See you Monday")
        #expect(controller.composeDraft == mail)
    }

    @Test("A reply to a conversation that is gone becomes a new message")
    func missingThread() async throws {
        let controller = try await launch()
        controller.scheduledMessages = [ScheduledMessage(
            id: "gone", recipient: "Maya Chen",
            content: .reply(threadId: "thread-gone", text: "See you Monday", replyAll: false), sendAt: Date()
        )]
        await controller.sendDueMessages()
        #expect(controller.composeDraft.body == "See you Monday")
        #expect(controller.scheduledMessages.isEmpty)
    }

    @Test("Quitting asks first, and a past time is refused")
    func quitAndPast() async throws {
        let controller = try await launch()
        await schedule("Too late", to: sam, in: -5, with: controller)
        #expect(controller.scheduledMessages.isEmpty)
        #expect(controller.draftText == "Too late")

        await schedule("See you Monday", to: maya, in: 600, with: controller)
        #expect(await controller.prepareToQuit(confirmScheduled: { _ in false }, ask: { _ in .stay }) == false)
        #expect(await controller.prepareToQuit(confirmScheduled: { _ in true }, ask: { _ in .stay }))
        #expect(controller.scheduledMessages.count == 1)
    }

    @Test("Drafts saved by an older version still load")
    func olderDrafts() throws {
        let old = #"{"replies":{"thread-maya":"Hi"},"unifiedComposer":"","compose":[],"inFlight":[]}"#
        let drafts = try JSONDecoder().decode(UnsentDrafts.self, from: Data(old.utf8))
        #expect(drafts.replies == ["thread-maya": "Hi"])
        #expect(drafts.scheduled == nil)
    }

    @Test("Forward can be scheduled even with an empty note and restored via Edit")
    func scheduleForwardWithoutComment() async throws {
        let controller = try await launch()
        let outlook = ThreadDetail(
            summary: InboxRowSummary(
                id: "outlook-sched-fwd",
                source: .outlook,
                scope: .work,
                bucket: .needsYou,
                priority: .high,
                isUnread: false,
                senderName: "Alex Rivera",
                title: "Contract Renewal",
                preview: "Attached PDF",
                updatedAt: Date(),
                externalId: "graph-msg-999"
            ),
            whereLabel: "Outlook",
            messages: []
        )
        try await controller.database.upsertThreads([outlook], preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()

        controller.openForwardCompose(for: outlook)
        controller.composeDraft.to = "legal@example.com"
        #expect(controller.canSendComposeDraft)
        controller.openSendLater()
        #expect(controller.sendLaterTarget == .compose)
        await controller.scheduleMessage(at: Date().addingTimeInterval(600))

        #expect(controller.scheduledMessages.count == 1)
        let scheduled = try #require(controller.scheduledMessages.first)
        #expect(scheduled.threadId == "outlook-sched-fwd")
        #expect(scheduled.text == "Fwd: Contract Renewal")

        await controller.editScheduledMessage(id: scheduled.id)
        #expect(controller.scheduledMessages.isEmpty)
        #expect(controller.isComposeOpen)
        #expect(controller.composeDraft.isForward)
        #expect(controller.composeDraft.to == "legal@example.com")
    }

    @Test("Editing a scheduled compose email opens it even when another unsent draft exists, and FluidUI tolerates partial JSON & word boundaries")
    func editScheduledPromotesDraftAndFluidUIHardening() async throws {
        let controller = try await launch()
        var existing = ComposeDraft()
        existing.to = "existing@example.com"
        existing.body = "Unrelated draft"
        controller.composeDraft = existing

        var scheduledMail = ComposeDraft()
        scheduledMail.to = "scheduled@example.com"
        scheduledMail.subject = "Quarterly Sync"
        scheduledMail.body = "Scheduled body"
        controller.scheduledMessages = [
            ScheduledMessage(id: "sched-1", recipient: "scheduled@example.com", content: .compose(scheduledMail), sendAt: Date().addingTimeInterval(600))
        ]

        await controller.editScheduledMessage(id: "sched-1")
        #expect(controller.isComposeOpen)
        #expect(controller.composeDraft == scheduledMail)

        // Discarding edited scheduled draft restores parked existing draft
        controller.discardComposeDraft()
        #expect(controller.composeDraft == existing)

        // Fluid UI partial JSON & word-boundary NLP safety
        let partial = try JSONDecoder().decode(FluidUIConfig.self, from: Data(#"{"accent":"cobalt","density":"compact"}"#.utf8))
        #expect(partial.accent == .cobalt)
        #expect(partial.density == .compact)
        #expect(partial.fontFamily == .geist)
        #expect(partial.translucentSidebar == true)

        let noFalsePositive = FluidUIConfig.default.applyingNaturalLanguage("Highlight unread rows in Microsoft Teams preset")
        #expect(noFalsePositive.changes.isEmpty)
        #expect(noFalsePositive.config == .default)

        let palette = DreamPalette.forMode(.light, fluid: FluidUIConfig(fontFamily: .mono, textScale: .large))
        #expect(palette.fluid.fontFamily == .mono)
        #expect(palette.fluid.textScale == .large)
    }

    @Test("Cancel scheduled message, deleted-thread fallback on Edit, inline filter thread guard & manual Catch-Up label")
    func scheduledCancelFallbackAndUXGuards() async throws {
        let controller = try await launch()

        // 1. Cancel scheduled message removes it cleanly
        var draft = ComposeDraft()
        draft.to = "sam@example.com"
        draft.body = "Cancel me"
        controller.scheduledMessages = [
            ScheduledMessage(id: "sched-cancel", recipient: "sam@example.com", content: .compose(draft), sendAt: Date().addingTimeInterval(600))
        ]
        await controller.cancelScheduledMessage(id: "sched-cancel")
        #expect(controller.scheduledMessages.isEmpty)

        // 2. Editing a scheduled reply whose original thread was deleted opens it in Compose instead of stranding text
        controller.scheduledMessages = [
            ScheduledMessage(
                id: "sched-deleted-reply",
                recipient: "Alex Rivera",
                content: .reply(threadId: "outlook-deleted-999", text: "Rescued reply text", replyAll: false),
                sendAt: Date().addingTimeInterval(600)
            )
        ]
        await controller.editScheduledMessage(id: "sched-deleted-reply")
        #expect(controller.isComposeOpen)
        #expect(controller.composeDraft.body == "Rescued reply text")
        controller.closeCompose()

        // 3. Inline filter `/` must not toggle invisibly when a thread is open inside All Inbox
        controller.selectInboxRoot()
        await controller.openThread(id: maya)
        controller.toggleInlineFilter()
        #expect(!controller.inlineFilterActive)

        // 4. Manual 24-hour Catch-Up marks `isManualLastDay` so header says "Last 24 hours"
        controller.openLastDayCatchUp()
        #expect(controller.catchUp.isOpen)
        #expect(controller.catchUp.isManualLastDay)
        controller.catchUp.close()
        #expect(!controller.catchUp.isManualLastDay)
    }
}
