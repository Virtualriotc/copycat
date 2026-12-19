import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Alerts fire for new messages only")
struct AlertPolicyTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(
        _ id: String,
        source: SourceKind = .outlook,
        minutes: Double,
        bucket: InboxBucket = .needsYou,
        unread: Bool = true
    ) -> InboxRowSummary {
        InboxRowSummary(
            id: id,
            source: source,
            scope: .work,
            bucket: bucket,
            replyState: .needsYourReply,
            priority: .high,
            isUnread: unread,
            senderName: "Maya Chen",
            title: "Release plan",
            preview: "Can you take a look?",
            updatedAt: start.addingTimeInterval(minutes * 60)
        )
    }

    @Test("A new email alerts once")
    func newEmailAlertsOnce() {
        var seen: [String: Double] = [:]
        var live: [SourceKind: Date] = [.outlook: start]
        let rows = [row("mail-1", minutes: 1)]
        #expect(AlertPolicy.rowsToAlert(rows, seen: &seen, liveSince: &live).map(\.id) == ["mail-1"])
        #expect(AlertPolicy.rowsToAlert(rows, seen: &seen, liveSince: &live).isEmpty)
    }

    @Test("An old email that only now enters the sync window stays quiet")
    func oldEmailStaysQuiet() {
        var seen: [String: Double] = [:]
        var live: [SourceKind: Date] = [.outlook: start]
        #expect(AlertPolicy.rowsToAlert([row("mail-old", minutes: -90)], seen: &seen, liveSince: &live).isEmpty)
    }

    @Test("The first sync after signing in stays quiet, and the next message alerts")
    func firstSyncStaysQuiet() {
        var seen: [String: Double] = [:]
        var live: [SourceKind: Date] = [.orca: start]
        let inbox = (0..<20).map { row("mail-\($0)", minutes: Double($0)) }
        let signIn = start.addingTimeInterval(30 * 60)
        #expect(AlertPolicy.rowsToAlert(inbox, seen: &seen, liveSince: &live, now: signIn).isEmpty)
        #expect(AlertPolicy.rowsToAlert(inbox + [row("mail-new", minutes: 31)], seen: &seen, liveSince: &live).map(\.id) == ["mail-new"])
    }

    @Test("A known chat alerts again when a new message arrives")
    func knownChatAlertsAgain() {
        var seen: [String: Double] = [:]
        var live: [SourceKind: Date] = [.teams: start]
        _ = AlertPolicy.rowsToAlert([row("chat", source: .teams, minutes: 1)], seen: &seen, liveSince: &live)
        #expect(AlertPolicy.rowsToAlert([row("chat", source: .teams, minutes: 2)], seen: &seen, liveSince: &live).count == 1)
    }

    @Test("Muted and already read messages stay quiet")
    func lowSignalStaysQuiet() {
        var seen: [String: Double] = [:]
        var live: [SourceKind: Date] = [.outlook: start]
        let rows = [row("muted", minutes: 1, bucket: .hidden), row("read", minutes: 1, unread: false)]
        #expect(AlertPolicy.rowsToAlert(rows, seen: &seen, liveSince: &live).isEmpty)
    }
}
