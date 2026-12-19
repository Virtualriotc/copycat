import Foundation
import Testing
import UserNotifications
@testable import SingleWorkspaceApp
@testable import SingleWorkspaceCore

@Suite("Acting from a notification")
@MainActor
struct NotificationActionTests {
    private let maya = "thread-maya"
    private let sam = "thread-sam"

    private func makeController(source: SourceKind = .whatsapp) async throws -> WorkspaceController {
        let controller = WorkspaceController(inMemory: true, database: nil, undoWindowSeconds: 60)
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
        try await controller.database.upsertThreads(threads, preserveUserBucket: false, pruneSource: nil)
        await controller.reloadAll()
        return controller
    }

    @Test("Buttons map to what they say, and an empty reply does nothing")
    func parsing() {
        func parse(_ id: String, _ text: String? = nil, send: String? = nil) -> NotificationAction? {
            NotificationAction(identifier: id, typedText: text, sendActionId: send)
        }
        #expect(parse(UNNotificationDefaultActionIdentifier) == .open)
        #expect(parse("reply", " On my way \n") == .reply("On my way"))
        #expect(parse("reply", "  ") == nil)
        #expect(parse("done") == .markDone)
        #expect(parse("snooze") == .snoozeUntilTomorrow)
        #expect(parse("undo", send: "a1") == .undoSend(actionId: "a1"))
        #expect(parse(UNNotificationDismissActionIdentifier) == nil)
    }

    @Test("Every button needs an unlocked Mac")
    func lockScreen() {
        let actions = NotificationAction.categories.flatMap(\.actions)
        #expect(actions.count == 4)
        #expect(actions.allSatisfy { $0.options.contains(.authenticationRequired) })
    }

    @Test("A reply is queued for that person and leaves the open draft alone")
    func replyKeepsOpenDraft() async throws {
        let controller = try await makeController()
        await controller.openThread(id: sam)
        controller.draftText = "Half a thought for Sam"
        await controller.handleNotification(.reply("On my way"), threadId: maya)

        #expect(await controller.outboxEngine.pendingCount() == 1)
        #expect(controller.isSending(threadId: maya))
        #expect(!controller.isSending(threadId: sam))
        #expect(controller.openThreadId == sam)
        #expect(controller.draftText == "Half a thought for Sam")

        await controller.undoLastAction()
        await controller.openThread(id: maya)
        #expect(controller.draftText == "On my way")
    }

    @Test("Undo on a notification cancels that message, not the newest one")
    func undoCancelsTheRightMessage() async throws {
        let controller = try await makeController()
        await controller.handleNotification(.reply("For Maya"), threadId: maya)
        let mayaSend = try #require(await controller.outboxEngine.pauseAll().first)
        await controller.outboxEngine.resumeAll()
        await controller.handleNotification(.reply("For Sam"), threadId: sam)

        await controller.undoSend(actionId: mayaSend.id)
        #expect(!controller.isSending(threadId: maya))
        #expect(controller.isSending(threadId: sam))
        await controller.openThread(id: maya)
        #expect(controller.draftText == "For Maya")
    }

    @Test("A reply that can't be sent is kept as a draft")
    func signedOutKeepsText() async throws {
        let controller = try await makeController(source: .teams)
        await controller.handleNotification(.reply("On my way"), threadId: maya)
        #expect(await controller.outboxEngine.pendingCount() == 0)
        #expect(controller.activeToast?.isError == true)
        await controller.openThread(id: maya)
        #expect(controller.draftText == "On my way")
    }

    @Test("Done and Snooze file that thread only")
    func doneAndSnooze() async throws {
        let controller = try await makeController()
        await controller.handleNotification(.markDone, threadId: maya)
        await controller.handleNotification(.snoozeUntilTomorrow, threadId: sam)
        let rows = Dictionary(uniqueKeysWithValues: controller.allWorkRows.map { ($0.id, $0) })
        #expect(rows[maya]?.bucket == .closed)
        let wakeAt = try #require(rows[sam]?.snoozeUntil)
        #expect(wakeAt > Date())
    }

    @Test("What was chosen before the inbox loaded is handled once it has")
    func earlyActionsWait() {
        let bridge = NotificationBridge.shared
        defer { bridge.onAction = nil }
        bridge.receive(.reply("On my way"), threadId: maya)
        var handled: [NotificationAction] = []
        bridge.onAction = { action, _ in handled.append(action) }
        #expect(handled == [.reply("On my way")])
        bridge.receive(.markDone, threadId: maya)
        #expect(handled == [.reply("On my way"), .markDone])
    }
}
