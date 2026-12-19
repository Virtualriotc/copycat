import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Catch-up after a break")
struct CatchUpTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, minutesAgo: Double, priority: ThreadPriority = .medium, bucket: InboxBucket = .needsYou) -> InboxRowSummary {
        InboxRowSummary(
            id: id, source: .teams, scope: .work, bucket: bucket,
            replyState: bucket == .needsYou ? .needsYourReply : .none, priority: priority, isUnread: true,
            senderName: id, title: id, preview: id, updatedAt: now.addingTimeInterval(-minutesAgo * 60)
        )
    }

    @Test("Important first, then whoever has waited longest. Older and muted messages stay out")
    func order() {
        let catchUp = CatchUp(rows: [
            row("recent", minutesAgo: 5),
            row("waiting longest", minutesAgo: 170),
            row("important", minutesAgo: 10, priority: .high),
            row("muted", minutesAgo: 20, bucket: .hidden),
            row("before you left", minutesAgo: 200, priority: .urgent)
        ], since: now.addingTimeInterval(-180 * 60))
        #expect(catchUp.needsYou.map(\.id) == ["important", "waiting longest", "recent"])
        #expect(catchUp.otherCount == 1)
    }

    private let long = "Hi all, here is a quick update from the rollout. We moved 40% of traffic on Tuesday and saw two spikes. "
        + "Can Jordan approve the next step by Wednesday noon? The dashboard is linked in the channel, as always."

    @Test("Short messages are shown whole without asking the model")
    func short() async {
        let text = await CatchUp.keySentence(of: " Lunch tomorrow? ") { _ in Issue.record("not needed"); return 0 }
        #expect(text == "Lunch tomorrow?")
    }

    @Test("A link shows its name")
    func links() async {
        let text = await CatchUp.keySentence(of: "Ready in [Release 42](https://example.com/42). [Draft] ok?") { _ in nil }
        #expect(text == "Ready in Release 42. [Draft] ok?")
    }

    @Test("Long ones show one sentence, word for word, whatever the model answers")
    func longMessages() async {
        #expect(await CatchUp.keySentence(of: long) { _ in 1 } == "We moved 40% of traffic on Tuesday and saw two spikes.")
        for answer in [nil, 99, -1] as [Int?] {
            #expect(await CatchUp.keySentence(of: long) { _ in answer } == "Can Jordan approve the next step by Wednesday noon?")
        }
    }
}
