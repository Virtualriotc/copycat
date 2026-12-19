import AppKit
import Foundation
import SingleWorkspaceCore
import UserNotifications

/// Zero-bloat native macOS high-signal notification + Dock badge bridge.
/// Strictly activates ONLY inside a bundled `.app` (never crashes CLI/test/snapshot runners)
/// and fires ONLY for genuine high-signal events (DMs, @mentions, human emails, blocked/waiting Orca agents).
@MainActor
final class NotificationBridge: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationBridge()

    private let isBundledApp: Bool = Bundle.main.bundleURL.pathExtension == "app"
    private var configured = false
    /// Set once the inbox is loaded. Anything chosen earlier, like the click that launched Copycat, waits for it.
    var onAction: ((NotificationAction, String) -> Void)? {
        didSet {
            guard let onAction else { return }
            let waiting = waitingActions
            waitingActions = []
            for (action, threadId) in waiting { onAction(action, threadId) }
        }
    }
    private var waitingActions: [(NotificationAction, String)] = []

    private override init() {
        super.init()
    }

    /// Must run before launch finishes, or macOS drops the click or reply that launched Copycat.
    func startReceivingActions() {
        guard isBundledApp else { return }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(NotificationAction.categories)
    }

    func receive(_ action: NotificationAction, threadId: String) {
        if let onAction {
            onAction(action, threadId)
        } else {
            waitingActions.append((action, threadId))
        }
    }

    private var isFrontmost: Bool {
        NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.isKeyWindow }
    }

    /// Shows the undo window of a reply sent from a notification, when the app itself isn't in view.
    func postSending(to recipient: String, threadId: String, actionId: String) {
        guard isBundledApp, !isFrontmost else { return }
        let content = UNMutableNotificationContent()
        content.title = "Sending to \(recipient)"
        content.body = "Undo within 5 seconds to keep it as a draft."
        content.categoryIdentifier = NotificationAction.sendingCategory
        content.userInfo = ["threadId": threadId, "sendActionId": actionId]
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: Self.sendingId(actionId), content: content, trigger: nil)
        )
    }

    func removeSending(actionId: String) {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [Self.sendingId(actionId)])
    }

    private static func sendingId(_ actionId: String) -> String { "copycat-sending-\(actionId)" }

    /// A failed message must not go unnoticed because the user is in another app.
    /// Keeps the user's private reply text out of lock-screen / Notification Center banners.
    func postNotSent(to recipient: String, reason: String, threadId: String?) {
        guard isBundledApp, !isFrontmost else { return }
        let content = UNMutableNotificationContent()
        content.title = "Not sent to \(recipient)"
        content.subtitle = reason
        content.body = "Kept as a draft — click to open in Copycat."
        content.sound = .default
        if let threadId { content.userInfo = ["threadId": threadId] }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "copycat-not-sent-\(UUID().uuidString)", content: content, trigger: nil)
        )
    }

    func configureIfBundled() {
        guard isBundledApp, !configured else { return }
        configured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(NotificationAction.categories)
        center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    func updateDockBadge(count: Int, enabled: Bool) {
        guard isBundledApp else { return }
        NSApp.dockTile.badgeLabel = (enabled && count > 0) ? "\(count)" : nil
    }

    /// Posts one alert per row, or a single summary when many arrive together (after sleep or time offline).
    func postHighSignalAlerts(for rows: [InboxRowSummary], enabled: Bool) {
        guard isBundledApp, enabled else { return }
        // Only notify when Copycat is not actively frontmost, or when an agent is blocked
        let isFrontmost = NSApp.isActive && NSApp.windows.contains { $0.isVisible && $0.isKeyWindow }
        let relevant = rows.filter { !isFrontmost || $0.agentState == .blocked }
        guard relevant.count > 3 else {
            relevant.forEach(post)
            return
        }
        var names: [String] = []
        for row in relevant.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            let name = row.source == .orca ? (row.projectName ?? "Orca") : row.senderName
            if !names.contains(name) { names.append(name) }
        }
        let content = UNMutableNotificationContent()
        content.title = "\(relevant.count) items need you"
        content.body = names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " and others" : "")
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "copycat-summary", content: content, trigger: nil)
        )
    }

    private func post(_ row: InboxRowSummary) {
        let content = UNMutableNotificationContent()
        if row.source != .orca { content.categoryIdentifier = NotificationAction.messageCategory }
        if row.source == .orca {
            content.title = "\(row.projectName ?? "Orca") · \(row.title)"
            content.subtitle = row.agentState == .blocked ? "Agent needs approval" : "Agent awaiting your reply"
        } else if let ch = row.channelOrWorkspace, !ch.isEmpty {
            content.title = ch
            content.subtitle = row.whyBadge == "Mentioned" ? "\(row.senderName) mentioned you" : row.senderName
        } else {
            content.title = row.senderName
            content.subtitle = row.source == .outlook ? row.title : "Direct message on Teams"
        }
        content.body = row.preview.isEmpty ? row.title : row.preview
        content.sound = .default
        content.userInfo = ["threadId": row.id]

        let req = UNNotificationRequest(identifier: "copycat-\(row.id)-\(Int(row.updatedAt.timeIntervalSince1970))", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let threadId = userInfo["threadId"] as? String
        let action = NotificationAction(
            identifier: response.actionIdentifier,
            typedText: (response as? UNTextInputNotificationResponse)?.userText,
            sendActionId: userInfo["sendActionId"] as? String
        )
        completionHandler()
        guard let action else { return }
        Task { @MainActor in
            if action.bringsAppForward {
                NSApp.activate(ignoringOtherApps: true)
                if let existing = NSApp.windows.first(where: { $0.canBecomeMain && $0.isVisible }) {
                    existing.makeKeyAndOrderFront(nil)
                } else if let openMain = CopycatAppDelegate.openMainWindowHandler {
                    openMain()
                } else {
                    NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
                }
            }
            if let threadId {
                self.receive(action, threadId: threadId)
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
