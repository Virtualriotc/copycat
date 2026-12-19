import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("The outbox can be paused while the user decides")
struct OutboxPauseTests {
    private actor Deliveries {
        private(set) var bodies: [String] = []
        func add(_ body: String) { bodies.append(body) }
    }

    private func enqueue(_ body: String, in outbox: OutboxEngine, deliveries: Deliveries) async throws -> OutboxAction {
        try await outbox.enqueue(
            threadId: "t", source: .teams, targetLabel: "Maya Chen", body: body, originalDraft: nil,
            performDelivery: { action in
                await deliveries.add(action.body)
                return ExternalDeliveryResult(delivered: true, message: "Sent")
            },
            onResult: { _, _ in }
        )
    }

    @Test("Nothing is delivered while paused, and sendNow delivers exactly once")
    func pauseThenSendNow() async throws {
        let database = try LocalDatabase(path: ":memory:")
        let outbox = OutboxEngine(database: database, graceIntervalSeconds: 0.1)
        let deliveries = Deliveries()
        let action = try await enqueue("Hi", in: outbox, deliveries: deliveries)

        #expect(await outbox.pauseAll().map(\.id) == [action.id])
        try await Task.sleep(nanoseconds: 300_000_000)
        #expect(await deliveries.bodies.isEmpty)

        await outbox.sendNow(actionId: action.id)
        await outbox.sendNow(actionId: action.id)
        #expect(await deliveries.bodies == ["Hi"])
        #expect(await database.outboxStatus(id: action.id) == .dispatched)
        #expect(await outbox.cancel(actionId: action.id) == false)
    }

    @Test("Resuming starts the countdown again")
    func resumeDelivers() async throws {
        let outbox = OutboxEngine(database: try LocalDatabase(path: ":memory:"), graceIntervalSeconds: 0.05)
        let deliveries = Deliveries()
        _ = try await enqueue("Hi", in: outbox, deliveries: deliveries)
        _ = await outbox.pauseAll()
        await outbox.resumeAll()
        for _ in 0..<100 where await deliveries.bodies.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(await deliveries.bodies == ["Hi"])
    }

    @Test("An older save never replaces newer drafts")
    func staleSaveIsIgnored() async throws {
        let database = try LocalDatabase(path: ":memory:")
        try await database.saveUnsentDrafts(json: "new", revision: 2)
        try await database.saveUnsentDrafts(json: "old", revision: 1)
        #expect(await database.loadUnsentDrafts() == "new")
    }
}
