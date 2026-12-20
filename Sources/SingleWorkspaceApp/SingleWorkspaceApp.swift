import AppKit
import SingleWorkspaceCore
import SwiftUI

@MainActor
final class CopycatAppDelegate: NSObject, NSApplicationDelegate {
    static var openMainWindowHandler: (@MainActor () -> Void)?
    static var onAppTerminateHandler: (@MainActor () -> Void)?
    static weak var controller: WorkspaceController?
    private var isPreparingToQuit = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NotificationBridge.shared.startReceivingActions()
    }

    /// Saves drafts, and never lets a message that is still in its undo window disappear with the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller = Self.controller else { return .terminateNow }
        guard !isPreparingToQuit else { return .terminateLater }
        isPreparingToQuit = true
        Task {
            let canQuit = await controller.prepareToQuit(
                confirmScheduled: Self.confirmQuittingWithScheduled,
                ask: Self.askAboutUnsentMessages
            )
            isPreparingToQuit = false
            if !canQuit {
                controller.pendingRelaunchAppURL = nil
                if controller.updateProgress == .relaunching {
                    controller.updateProgress = nil
                }
            }
            sender.reply(toApplicationShouldTerminate: canQuit)
            if !canQuit { showMainWindow() }
        }
        return .terminateLater
    }

    private static func confirmQuittingWithScheduled(_ messages: [ScheduledMessage]) -> Bool {
        guard let next = messages.first else { return true }
        let alert = NSAlert()
        alert.messageText = messages.count == 1
            ? "Your message to \(next.recipient) is scheduled for \(SendLater.label(for: next.sendAt))"
            : "\(messages.count) messages are scheduled, the next one for \(SendLater.label(for: next.sendAt))"
        alert.informativeText = messages.count == 1
            ? "Copycat has to be running to send it. If you open it more than an hour late, the message comes back as a draft."
            : "Copycat has to be running to send them. Any that are more than an hour late when you open it come back as drafts."
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    private static func askAboutUnsentMessages(_ recipients: [String]) -> QuitChoice {
        let alert = NSAlert()
        alert.messageText = recipients.count == 1
            ? "Your message to \(recipients[0]) hasn't been sent yet"
            : "\(recipients.count) messages haven't been sent yet"
        alert.informativeText = recipients.count == 1
            ? "Send now, or keep it as a draft for the next time you open Copycat?"
            : "Send them now, or keep them as drafts for the next time you open Copycat?"
        alert.addButton(withTitle: "Send and Quit")
        alert.addButton(withTitle: recipients.count == 1 ? "Keep as Draft" : "Keep as Drafts")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .sendNow
        case .alertSecondButtonReturn: return .keepAsDrafts
        default: return .stay
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Fallback safety net if SwiftUI scene deferred main window behind MenuBarExtra
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            if !NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible }) {
                Self.openMainWindowHandler?()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showMainWindow() }
        NSApp.activate(ignoringOtherApps: true)
        return true
    }

    private func showMainWindow() {
        if let existing = NSApp.windows.first(where: { $0.canBecomeMain }) {
            existing.makeKeyAndOrderFront(nil)
        } else {
            Self.openMainWindowHandler?()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let relaunchURL = Self.controller?.pendingRelaunchAppURL {
            try? AppUpdater.scheduleDetachedRelaunch(of: relaunchURL)
        }
        Self.onAppTerminateHandler?()
    }
}

private struct MenuBarLabelView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.openWindow) private var openWindow
    @State private var didEnsureLaunchWindow = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "cat.fill")
            if controller.needsYouCount > 0 {
                Text("\(controller.needsYouCount)")
                    .monospacedDigit()
            }
        }
        .task {
            CopycatAppDelegate.controller = controller
            CopycatAppDelegate.openMainWindowHandler = {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
            CopycatAppDelegate.onAppTerminateHandler = {
                controller.stopBackgroundTasks()
            }
            guard !didEnsureLaunchWindow else { return }
            didEnsureLaunchWindow = true
            if !NSApp.windows.contains(where: { $0.canBecomeMain && $0.isVisible }) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

@main
struct SingleWorkspaceApp: App {
    @NSApplicationDelegateAdaptor(CopycatAppDelegate.self) private var appDelegate
    @State private var controller = WorkspaceController()

    init() {
        FontLoader.registerBundledFonts()
        SnapshotVerifier.runIfRequested()
    }

    var body: some Scene {
        Window("Copycat", id: "main") {
            RootShellView(controller: controller)
                .frame(minWidth: 900, minHeight: 580)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 740)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Message…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openCompose()
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Command Palette…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.togglePalette()
                }
                .keyboardShortcut("k", modifiers: .command)
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectSettingsView()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandMenu("Copycat") {
                Button("All Inbox") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectInboxRoot()
                }
                .keyboardShortcut("1", modifiers: .command)

                Button("Teams") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectTeamsView()
                }
                .keyboardShortcut("2", modifiers: .command)

                Button("Outlook") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectOutlookView()
                }
                .keyboardShortcut("3", modifiers: .command)

                Button("Agents") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectAgentsView()
                }
                .keyboardShortcut("4", modifiers: .command)

                Button("Connections") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectConnectionsView()
                }
                .keyboardShortcut("5", modifiers: .command)

                Divider()

                Button("New Label…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.dismissAllOverlays()
                    controller.showOnboarding = false
                    controller.startNewLabel()
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])

                let targetRow = controller.resolveTargetThreadId(explicit: nil)
                    .flatMap { id in controller.allWorkRows.first(where: { $0.id == id }) }
                let hasVisibleHumanThread = (controller.destination == .inbox || controller.isSplitChannelDestination)
                    && controller.activeThread != nil
                    && controller.activeThread?.summary.source != .orca
                let hasOutlookTarget = (controller.destination == .inbox || controller.destination == .outlook)
                    && (controller.activeThread?.summary.source == .outlook || targetRow?.source == .outlook)

                Button("Hand Off to Orca Agent…") {
                    guard !controller.isOAuthModalVisible, !controller.hasAnyModalOpen else { return }
                    if hasVisibleHumanThread, let thread = controller.activeThread {
                        controller.openAgentHandoff(for: thread)
                    }
                }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(!hasVisibleHumanThread)

                Button("New Orca Worktree Agent…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openNewAgentModal()
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])

                Button("Customize Fluid UI & Maintainer Agent…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openFluidUICustomizer()
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])

                Button("Forward Outlook Email…") {
                    guard !controller.isOAuthModalVisible, !controller.hasAnyModalOpen else { return }
                    controller.openForwardCompose()
                }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!hasOutlookTarget)

                Button("Archive in Outlook") {
                    guard !controller.isOAuthModalVisible, !controller.hasAnyModalOpen else { return }
                    Task { await controller.archiveOutlookEmail() }
                }
                .disabled(!hasOutlookTarget)

                Button("Delete in Outlook") {
                    guard !controller.isOAuthModalVisible, !controller.hasAnyModalOpen else { return }
                    Task { await controller.deleteOutlookEmail() }
                }
                .disabled(!hasOutlookTarget)

                Divider()

                Button("Catch Up on the Last 24 Hours") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.dismissAllOverlays()
                    controller.openLastDayCatchUp()
                }

                Button("Send Later…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openSendLater()
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!controller.m365Auth.signedIn)

                Button("Scheduled Messages…") {
                    guard !controller.isOAuthModalVisible, !controller.scheduledMessages.isEmpty else { return }
                    controller.dismissAllOverlays()
                    controller.isScheduledListOpen = true
                }
                .disabled(controller.scheduledMessages.isEmpty)

                Divider()

                Button("Switch Agent View (By Project / Unified Flow)") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.selectAgentsView()
                    controller.toggleOrcaViewMode()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])

                Button("Toggle Light / Dark Theme") {
                    controller.toggleTheme()
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("Sync Workspace") {
                    guard !controller.isOAuthModalVisible else { return }
                    Task { await controller.syncAllNow() }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Divider()

                Button("Keyboard Shortcuts") {
                    guard !controller.isOAuthModalVisible else { return }
                    let opening = !controller.showShortcutsOverlay
                    if opening { controller.dismissAllOverlays() }
                    controller.showShortcutsOverlay = opening
                }

                Button("Open Setup Guide…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.reopenOnboarding()
                }

                Button("Check for Updates…") {
                    guard !controller.isOAuthModalVisible else { return }
                    Task { await controller.checkForUpdates(userInitiated: true) }
                }

                Button("Send Feedback / Report Issue…") {
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openFeedbackModal()
                }
                .keyboardShortcut("b", modifiers: [.command, .shift])
            }
        }

        MenuBarExtra {
            MenuBarPopoverView(controller: controller)
        } label: {
            MenuBarLabelView(controller: controller)
        }
        .menuBarExtraStyle(.window)
    }
}
