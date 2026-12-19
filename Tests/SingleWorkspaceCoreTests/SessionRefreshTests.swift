import Foundation
import Testing
@testable import SingleWorkspaceCore

@Suite("Only a rejected refresh ends the Microsoft 365 session")
struct SessionRefreshTests {
    private func rejected(_ status: Int?, _ body: String = "") -> Bool {
        M365MCPClient.isRefreshRejected(statusCode: status, body: Data(body.utf8))
    }

    @Test("Outages, rate limits and captive portals keep the session", arguments: [200, 302, 403, 404, 408, 429, 500, 502, 503, 504])
    func temporaryFailuresKeepSession(status: Int) {
        #expect(!rejected(status, "<html>Service unavailable</html>"))
    }

    @Test("A missing response keeps the session")
    func missingResponseKeepsSession() {
        #expect(!rejected(nil))
    }

    @Test("A refresh token the server rejects ends the session")
    func rejectedTokenEndsSession() {
        #expect(rejected(400, #"{"error":"invalid_grant"}"#))
        #expect(rejected(401, #"{"error":"invalid_client"}"#))
        #expect(rejected(401))
    }

    @Test("An error the server marks as temporary keeps the session")
    func temporaryErrorCodeKeepsSession() {
        #expect(!rejected(400, #"{"error":"temporarily_unavailable"}"#))
    }
}
