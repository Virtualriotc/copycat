import Foundation

/// Everything the user has written but not sent, as stored on disk.
struct UnsentDrafts: Codable, Equatable, Sendable {
    /// A message or direct write that was counting down or on its way when this was saved.
    struct InFlight: Codable, Equatable, Sendable {
        enum Content: Codable, Equatable, Sendable {
            case reply(threadId: String, text: String, replyAll: Bool)
            case compose(ComposeDraft)
            case outlookMutation(threadId: String)
            case forward(threadId: String, to: [String], comment: String)
            case newTeamsDM(recipientEmail: String, recipientName: String, text: String)
        }

        let actionId: String
        let targetLabel: String
        let content: Content
    }

    var replies: [String: String] = [:]
    var unifiedComposer: String = ""
    var compose: [ComposeDraft] = []
    var inFlight: [InFlight] = []
    /// Optional, because drafts saved by an older version don't have it.
    var scheduled: [ScheduledMessage]?
}

/// The user's answer when quitting with messages still in their undo window.
enum QuitChoice: Sendable {
    case sendNow
    case keepAsDrafts
    case stay
}
