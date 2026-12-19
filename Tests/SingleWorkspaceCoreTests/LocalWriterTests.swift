import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Reply drafts: what the model is given")
struct LocalWriterTests {
    private func message(_ body: String, from author: String? = nil) -> MessageItem {
        MessageItem(id: UUID().uuidString, threadId: "t", authorName: author ?? "You", isFromUser: author == nil, body: body, timestamp: Date())
    }

    @Test("Only what came after your last message is answered")
    func unanswered() {
        let open = LocalWriter.unansweredText(in: [
            message("Old question?", from: "Maya Chen"),
            message("Old answer"),
            message("New question?", from: "Maya Chen"),
            message("And one more", from: "Sam Patel")
        ])
        #expect(open?.sender == "Sam Patel")
        #expect(open?.text == "New question?\n\nAnd one more")
    }

    @Test("Nothing to draft after your own message or an empty one")
    func nothingToAnswer() {
        #expect(LocalWriter.unansweredText(in: []) == nil)
        #expect(LocalWriter.unansweredText(in: [message("Hi?", from: "Maya Chen"), message("Hi")]) == nil)
        #expect(LocalWriter.unansweredText(in: [message("  \n", from: "Maya Chen")]) == nil)
    }

    @Test("The draft is asked for in the language of the message")
    func language() {
        #expect(LocalWriter.languageName(of: "Can we roll out the fix before Friday's release?") == "English")
        #expect(LocalWriter.languageName(of: "Kannst du mir bitte bis Donnerstag das Angebot schicken?") == "German")
    }

    @Test("A gap is offered only when a yes can't answer the question")
    func gap() {
        func offersGap(_ message: String, _ answer: ReplyAnswer = .yes) -> Bool {
            LocalWriter.instructions(for: ReplyDraftRequest(
                message: message, sender: "Maya Chen", user: "Jordan Lee", answer: answer
            )).contains(LocalWriter.gap)
        }
        #expect(offersGap("Do you agree? And who signs off on the change?"))
        #expect(offersGap("Wann passt es dir?"))
        #expect(!offersGap("And who signs off on the change?", .no))
        #expect(!offersGap("Was the fix merged before the release?"))
        #expect(!offersGap("Tell me when you are done. Can we ship it?"))
    }

    @Test("A very long message keeps its end, and each answer gives its own instruction")
    func prompt() {
        func prompt(_ answer: ReplyAnswer) -> String {
            LocalWriter.prompt(for: ReplyDraftRequest(
                message: String(repeating: "x", count: 9000) + " Can you join?", sender: "Maya Chen", user: "Jordan Lee", answer: answer
            ))
        }
        #expect(prompt(.yes).contains("Can you join?"))
        #expect(prompt(.yes).count < 5000)
        #expect(Set(ReplyAnswer.allCases.map(prompt)).count == 4)
    }
}
