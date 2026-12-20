import Foundation
import Observation
import SingleWorkspaceCore

/// Drafts replies on this Mac. A draft lands in the reply box and is never sent by itself.
@MainActor
@Observable
final class ReplyDrafter {
    private static let enabledKey = "sw.replyDraftsEnabled"

    var isEnabled = UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey) }
    }
    var isAvailable = false
    private(set) var writingThreadId: String?
    /// Conversations whose reply box holds a drafted text.
    private(set) var draftedThreadIds: Set<String> = []
    /// Of those, the ones whose message asks something a drafted answer can't know.
    private(set) var openQuestionThreadIds: Set<String> = []

    @ObservationIgnored var write: @Sendable (ReplyDraftRequest) async throws -> String = LocalWriter.draftReply
    @ObservationIgnored private var task: Task<Void, Never>?

    func start(threadId: String, request: ReplyDraftRequest, finish: @escaping @MainActor (Result<String, Error>) -> Bool) {
        cancel()
        writingThreadId = threadId
        task = Task { [write] in
            let result: Result<String, Error>
            do { result = .success(try await write(request)) } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            writingThreadId = nil
            guard finish(result) else { return }
            draftedThreadIds.insert(threadId)
            if request.answer == .yes, LocalWriter.asksForDetails(request.message) { openQuestionThreadIds.insert(threadId) }
        }
    }

    func cancel() {
        task?.cancel()
        writingThreadId = nil
    }

    func forget(_ threadId: String) {
        draftedThreadIds.remove(threadId)
        openQuestionThreadIds.remove(threadId)
    }

    func reset() {
        cancel()
        draftedThreadIds.removeAll()
        openQuestionThreadIds.removeAll()
    }

    func waitUntilDone() async {
        await task?.value
    }
}

extension WorkspaceController {
    func canDraftReply(in thread: ThreadDetail) -> Bool {
        replyDrafter.isEnabled
            && replyDrafter.isAvailable
            && m365Auth.signedIn
            && (thread.summary.source == .teams || thread.summary.source == .outlook)
            && !isSending(threadId: thread.id)
            && LocalWriter.unansweredText(in: thread.messages) != nil
    }

    func draftReply(_ answer: ReplyAnswer) {
        guard let thread = activeThread, thread.id == openThreadId, canDraftReply(in: thread), draftText.isEmpty,
              let open = LocalWriter.unansweredText(in: thread.messages) else { return }
        let request = ReplyDraftRequest(
            message: open.text, sender: open.sender, user: m365Auth.userName ?? "the user", answer: answer
        )
        replyDrafter.start(threadId: thread.id, request: request) { [weak self] result in
            // Whatever the user opened or typed in the meantime comes first.
            guard let self, self.openThreadId == thread.id, self.activeThread?.id == thread.id, self.draftText.isEmpty else { return false }
            switch result {
            case .success(let text):
                // Focusing the box would select the whole draft, and the next key would replace it.
                self.draftText = text
                return true
            case .failure:
                self.showToast(ToastPayload(message: "Couldn't draft a reply to this message", isError: true))
                return false
            }
        }
    }

    func discardReplyDraft(in threadId: String) {
        guard openThreadId == threadId else { return }
        draftText = ""
        replyDrafter.forget(threadId)
    }
}
