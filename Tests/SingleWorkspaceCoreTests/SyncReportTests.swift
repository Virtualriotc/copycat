import Testing
@testable import SingleWorkspaceCore

@Suite("Sync status says what really happened")
struct SyncReportTests {
    @Test("Everything synced")
    func allSynced() {
        let report = SyncReport([.teams: .updated, .outlook: .updated, .orca: .updated])
        #expect(report.message == "Synced Teams, Outlook and Orca")
        #expect(!report.hasProblem)
    }

    @Test("A failed source is named, with the reason, before the ones that worked")
    func oneFailure() {
        let report = SyncReport([.teams: .updated, .outlook: .failed("The server timed out.")])
        #expect(report.message == "Outlook didn't sync: The server timed out. Synced Teams")
        #expect(report.hasProblem)
    }

    @Test("Sources that fail for the same reason share one sentence")
    func sharedReason() {
        let report = SyncReport([.teams: .failed("No connection"), .outlook: .failed("No connection")])
        #expect(report.message == "Teams and Outlook didn't sync: No connection")
    }

    @Test("A partial sync is never reported as complete")
    func partialSync() {
        let report = SyncReport([.teams: .incomplete("1 conversation couldn't be loaded"), .outlook: .updated])
        #expect(report.message == "Teams only partly synced: 1 conversation couldn't be loaded. Synced Outlook")
        #expect(report.hasProblem)
    }

    @Test("Orca being closed is mentioned, but is not an error")
    func orcaClosed() {
        let report = SyncReport([.teams: .updated, .outlook: .updated, .orca: .notRunning])
        #expect(report.message == "Synced Teams and Outlook. Orca isn't running")
        #expect(!report.hasProblem)
    }

    @Test("With nothing connected, it doesn't claim a sync")
    func nothingConnected() {
        let report = SyncReport([.teams: .notConnected, .outlook: .notConnected, .orca: .notConnected])
        #expect(report.message.hasPrefix("Nothing to sync yet"))
        #expect(!report.hasProblem)
    }
}
