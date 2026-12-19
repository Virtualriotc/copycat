import Foundation

/// Decides when a Teams chat is still waiting for an answer to something you asked.
/// Only a question counts: most chats end with your message, and "thanks!" needs no reminder.
public enum FollowUp {
    static let workingDaysToWait = 3
    /// Older questions stay quiet, so the first launch doesn't bring back everything at once.
    static let maxAge: TimeInterval = 14 * 86_400

    public static func isDue(_ lastMessage: MessageItem, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        lastMessage.isFromUser
            && asksQuestion(lastMessage.body)
            && now >= remindAt(sentAt: lastMessage.timestamp, calendar: calendar)
            && now.timeIntervalSince(lastMessage.timestamp) < maxAge
    }

    /// Shown instead of "Replied" on a chat that came back.
    public static func label(for row: InboxRowSummary, now: Date = Date(), calendar: Calendar = .current) -> String? {
        guard row.source == .teams,
              row.bucket == .needsYou,
              row.replyState == .youReplied,
              row.recipientType != "channel",
              row.whyBadge != "Snooze ended" else { return nil }
        let days = calendar.dateComponents([.day], from: row.updatedAt, to: now).day ?? 0
        guard days >= 1 else { return nil }
        return days == 1 ? "No reply in 1 day" : "No reply in \(days) days"
    }

    static func asksQuestion(_ text: String) -> Bool {
        text.replacingOccurrences(of: "https?://\\S+", with: "", options: .regularExpression).contains("?")
    }

    static func remindAt(sentAt: Date, calendar: Calendar) -> Date {
        var date = sentAt
        var remaining = workingDaysToWait
        while remaining > 0, let next = calendar.date(byAdding: .day, value: 1, to: date) {
            date = next
            if !calendar.isDateInWeekend(date) { remaining -= 1 }
        }
        return date
    }
}
