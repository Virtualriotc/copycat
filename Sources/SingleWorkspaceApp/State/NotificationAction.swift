import Foundation
import SingleWorkspaceCore
import UserNotifications

/// What the user chose on a notification.
enum NotificationAction: Equatable, Sendable {
    case open
    case reply(String)
    case markDone
    case snoozeUntilTomorrow
    case undoSend(actionId: String)

    static let messageCategory = "copycat.message"
    static let sendingCategory = "copycat.sending"

    private enum ID {
        static let reply = "reply"
        static let done = "done"
        static let snooze = "snooze"
        static let undo = "undo"
    }

    init?(identifier: String, typedText: String?, sendActionId: String?) {
        switch identifier {
        case UNNotificationDefaultActionIdentifier:
            self = .open
        case ID.reply:
            guard let text = typedText?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
            self = .reply(text)
        case ID.done:
            self = .markDone
        case ID.snooze:
            self = .snoozeUntilTomorrow
        case ID.undo:
            guard let sendActionId else { return nil }
            self = .undoSend(actionId: sendActionId)
        default:
            return nil
        }
    }

    /// Opening and undoing both end in the conversation. The rest stays in the background.
    var bringsAppForward: Bool {
        switch self {
        case .open, .undoSend: true
        case .reply, .markDone, .snoozeUntilTomorrow: false
        }
    }

    /// Every action needs an unlocked Mac, so nobody can answer for the user from the lock screen.
    static var categories: Set<UNNotificationCategory> {
        let reply = UNTextInputNotificationAction(
            identifier: ID.reply, title: "Reply", options: [.authenticationRequired],
            textInputButtonTitle: "Send", textInputPlaceholder: "Reply…"
        )
        let done = UNNotificationAction(identifier: ID.done, title: "Done", options: [.authenticationRequired])
        let snooze = UNNotificationAction(identifier: ID.snooze, title: "Snooze until tomorrow", options: [.authenticationRequired])
        let undo = UNNotificationAction(identifier: ID.undo, title: "Undo", options: [.authenticationRequired, .foreground])
        return [
            UNNotificationCategory(identifier: messageCategory, actions: [reply, done, snooze], intentIdentifiers: []),
            UNNotificationCategory(identifier: sendingCategory, actions: [undo], intentIdentifiers: [])
        ]
    }
}

extension WorkspaceController {
    func handleNotification(_ action: NotificationAction, threadId: String) async {
        switch action {
        case .open:
            guard !isOAuthModalVisible else { return }
            jumpToThread(id: threadId)
        case .markDone:
            // Keep notification Done local-only so it never silently triggers a remote Outlook archive without an in-app Undo pill.
            await markDone(threadId: threadId, allowRemoteArchive: false)
        case .snoozeUntilTomorrow:
            await snoozeThread(threadId, preset: .tomorrowMorning)
        case .reply(let text):
            await replyFromNotification(text, threadId: threadId)
        case .undoSend(let actionId):
            await undoSend(actionId: actionId)
            if !isOAuthModalVisible {
                jumpToThread(id: threadId)
            }
        }
    }
}
