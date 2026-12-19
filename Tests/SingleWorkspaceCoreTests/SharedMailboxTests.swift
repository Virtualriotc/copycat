import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Mail from shared company addresses")
struct SharedMailboxTests {
    private func mail(_ address: String, subject: String, preview: String = "Hi Jordan, can we talk on Friday?") -> ThreadDetail {
        M365MCPClient.buildOutlookThread(rawMail: [
            "id": "m1", "subject": subject, "bodyPreview": preview, "isRead": false,
            "receivedDateTime": "2026-12-18T11:40:00Z",
            "from": ["emailAddress": ["name": "Sam Patel", "address": address]]
        ], myEmail: "jordan@example.com")!
    }

    @Test("People who write from a shared address reach Needs reply", arguments: [
        "info@bakery.example.com", "billing@studio.example.com", "service@garage.example.com",
        "kundenservice@shop.example.com", "customer-service@shop.example.com"
    ])
    func peopleReachNeedsReply(address: String) {
        let thread = mail(address, subject: "Your order for Friday")
        #expect(thread.summary.bucket == .needsYou)
        #expect(thread.summary.isUnread)
        #expect(thread.summary.hiddenReason == nil)
    }

    @Test("Newsletters from a shared address stay muted", arguments: [
        ("Our December newsletter", "Hello"),
        ("Holiday offers", "View this email in your browser"),
        ("Neue Angebote", "Hier abmelden"),
        ("Big news", "Click here to unsubscribe")
    ])
    func newslettersStayMuted(subject: String, preview: String) {
        #expect(mail("info@shop.example.com", subject: subject, preview: preview).summary.bucket == .hidden)
    }

    @Test("An answer to your own mail is never a newsletter")
    func repliesAreFromPeople() {
        #expect(mail("info@shop.example.com", subject: "Re: Please unsubscribe me").summary.bucket == .needsYou)
        #expect(mail("info@shop.example.com", subject: "AW: Newsletter design").summary.bucket == .needsYou)
    }

    @Test("Addresses that only send automated mail stay muted", arguments: [
        "newsletter@shop.example.com", "alerts@listings.example.com", "invoice@tools.example.com"
    ])
    func automatedAddressesStayMuted(address: String) {
        #expect(mail(address, subject: "Update").summary.hiddenReason == "Newsletter / Alert")
    }

    @Test("Mail muted by the old rule returns on the next sync, but mail you muted doesn't")
    func wronglyMutedMailReturns() async throws {
        let db = try LocalDatabase(path: ":memory:")
        let fresh = mail("info@bakery.example.com", subject: "Your order for Friday")

        try await db.upsertThread(fresh)
        try await db.updateBucket(threadId: fresh.id, bucket: .hidden, hiddenReason: "Newsletter / Alert")
        try await db.upsertThreads([fresh], preserveUserBucket: true)
        #expect(try await db.fetchThreadDetail(id: fresh.id)?.summary.bucket == .needsYou)

        try await db.updateBucket(threadId: fresh.id, bucket: .hidden, hiddenReason: "Muted by you")
        for _ in 0..<2 { try await db.upsertThreads([fresh], preserveUserBucket: true) }
        #expect(try await db.fetchThreadDetail(id: fresh.id)?.summary.bucket == .hidden)
    }
}
