import Foundation

/// Decides which rows deserve a notification after a sync.
public enum AlertPolicy {
    /// - Parameters:
    ///   - seen: latest timestamp handled for each row id.
    ///   - liveSince: when each source started being watched. A source seen for the first time is
    ///     recorded silently, so signing in never alerts for everything already in the inbox.
    public static func rowsToAlert(
        _ rows: [InboxRowSummary],
        seen: inout [String: Double],
        liveSince: inout [SourceKind: Date],
        now: Date = Date()
    ) -> [InboxRowSummary] {
        var alerts: [InboxRowSummary] = []
        for row in rows {
            let stamp = row.updatedAt.timeIntervalSince1970
            let previous = seen[row.id]
            seen[row.id] = max(previous ?? 0, stamp)

            let isNew: Bool
            if let previous {
                isNew = stamp > previous + 1.0
            } else if let since = liveSince[row.source] {
                // Every email is its own row, so a row never seen before is usually a new message.
                // The date rules out old ones that only now entered the sync window.
                isNew = row.updatedAt > since
            } else {
                isNew = false
            }
            if isNew && isHighSignal(row) { alerts.append(row) }
        }
        for row in rows where liveSince[row.source] == nil {
            liveSince[row.source] = now
        }
        return alerts
    }

    private static func isHighSignal(_ row: InboxRowSummary) -> Bool {
        (row.bucket == .needsYou && row.replyState == .needsYourReply && row.isUnread)
            || (row.source == .orca && row.agentState == .blocked)
    }
}
