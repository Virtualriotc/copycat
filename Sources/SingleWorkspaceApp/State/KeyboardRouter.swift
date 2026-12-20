import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Native AppKit NSEvent monitor powering crisp keyboard-first triage across Copycat.
/// Strictly respects editable text inputs (without blocking triage when read-only message prose is selected),
/// isolates `⌘↵` per active surface so hidden drafts can never accidentally dispatch,
/// and blocks background triage keys while any modal overlay is open.
@MainActor
final class KeyboardRouter {
    private var monitor: Any?
    private weak var controller: WorkspaceController?

    func install(controller: WorkspaceController) {
        self.controller = controller
        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let controller = self.controller else { return event }
            return self.handle(event: event, controller: controller) ? nil : event
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    /// Distinguishes editable text fields/editors from read-only selectable message text (`Text.textSelection(.enabled)`).
    private func isEditingText() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if let textField = responder as? NSTextField {
            return textField.isEditable
        }
        if responder is NSDatePicker {
            return true
        }
        return false
    }

    private func handle(event: NSEvent, controller: WorkspaceController) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // 1. Escape always resolves topmost modal, editable text focus, inline filter, or open inbox thread
        if event.keyCode == 53 {
            if controller.isOAuthModalVisible {
                controller.cancelSignInM365()
                return true
            }
            if controller.sendLaterTarget != nil {
                controller.closeSendLater()
                return true
            }
            if controller.isScheduledListOpen {
                controller.isScheduledListOpen = false
                return true
            }
            if controller.isComposeOpen {
                controller.closeCompose()
                return true
            }
            if controller.isNewAgentModalOpen {
                controller.closeNewAgentModal()
                return true
            }
            if controller.isFluidUIModalOpen {
                controller.closeFluidUICustomizer()
                return true
            }
            if controller.isFeedbackModalOpen {
                controller.closeFeedbackModal()
                return true
            }
            if controller.handoffSourceThread != nil {
                controller.closeAgentHandoff()
                return true
            }
            if controller.snoozeTargetRow != nil {
                controller.closeSnoozePicker()
                return true
            }
            if controller.quickLabelTargetRow != nil {
                controller.closeQuickLabelPicker()
                return true
            }
            if controller.showShortcutsOverlay {
                controller.showShortcutsOverlay = false
                return true
            }
            if controller.isPaletteOpen {
                controller.closePalette()
                return true
            }
            if controller.isCreatingFolderInline {
                controller.cancelNewLabel()
                return true
            }
            if controller.renamingFolderId != nil {
                controller.cancelRenaming()
                return true
            }
            if controller.showOnboarding {
                controller.completeOnboarding()
                return true
            }
            if controller.inlineFilterActive {
                NSApp.keyWindow?.makeFirstResponder(nil)
                controller.toggleInlineFilter()
                return true
            }
            if isEditingText() || controller.composerExpanded {
                controller.composerExpanded = false
                controller.escapeInlineEditToken &+= 1
                NSApp.keyWindow?.makeFirstResponder(nil)
                return true
            }
            if controller.destination == .inbox && controller.openThreadId != nil {
                controller.closeThread()
                return true
            }
            if controller.isUpdatePopupVisible && controller.updateProgress == nil {
                controller.dismissUpdatePopupForLater()
                return true
            }
            return false
        }

        // 2. While OAuth modal is blocking, consume global Command shortcuts (except copy/paste/select-all)
        //    so macOS Menu `.keyboardShortcut` commands (`⌘K`, `⌘N`, `⌘1`–`⌘5`) never stack behind/over OAuth.
        if controller.isOAuthModalVisible {
            if flags.contains(.command) && !["c", "v", "x", "a", "q"].contains(chars) {
                return true
            }
            return false
        }

        // 2b. While Send Later picker is open, isolate it completely (presets 1-3 + date editing + Esc only)
        if controller.sendLaterTarget != nil {
            let isEditingDate = NSApp.keyWindow?.firstResponder is NSDatePicker
            let presets = SendLaterPreset.offered()
            if flags.isEmpty, !isEditingDate, let digit = Int(chars), presets.indices.contains(digit - 1) {
                Task { await controller.scheduleMessage(at: presets[digit - 1].date()) }
                return true
            }
            if isEditingDate {
                if flags.contains(.command) && !["c", "v", "x", "a", "q"].contains(chars) {
                    return true
                }
                return false
            }
            if flags.contains(.command) && ["c", "v", "x", "a", "q"].contains(chars) {
                return false
            }
            return true
        }

        // 3. Global Command shortcuts
        if flags == .command && chars == "k" {
            controller.togglePalette()
            return true
        }
        if flags == .command && chars == "n" {
            controller.openCompose()
            return true
        }
        if flags == .command && chars == "z" && !isEditingText() && !controller.hasAnyModalOpen {
            Task { await controller.undoLastAction() }
            return true
        }
        if flags == [.command, .shift] && chars == "o" {
            controller.selectAgentsView()
            controller.toggleOrcaViewMode()
            return true
        }
        if flags == [.command, .shift] && chars == "d" {
            controller.toggleTheme()
            return true
        }
        if flags == [.command, .shift] && chars == "a" && !controller.hasAnyModalOpen {
            let visibleHumanThread = (controller.destination == .inbox || controller.isSplitChannelDestination)
                && controller.activeThread != nil
                && controller.activeThread?.summary.source != .orca
            if visibleHumanThread, let thread = controller.activeThread {
                controller.openAgentHandoff(for: thread)
                return true
            }
        }
        if flags == [.command, .shift] && chars == "t" {
            controller.openNewAgentModal()
            return true
        }
        if flags == [.command, .shift] && chars == "u" {
            controller.openFluidUICustomizer()
            return true
        }
        if flags == [.command, .shift] && chars == "b" {
            controller.openFeedbackModal()
            return true
        }
        if flags == [.command, .shift] && chars == "f" && !controller.hasAnyModalOpen {
            if controller.destination == .inbox || controller.destination == .outlook {
                controller.openForwardCompose()
                return true
            }
        }
        if flags == .command && event.keyCode == 51 && !isEditingText() && !controller.hasAnyModalOpen {
            if controller.destination == .inbox || controller.destination == .outlook {
                Task { await controller.deleteOutlookEmail() }
                return true
            }
        }

        if flags == [.command, .shift] && event.keyCode == 36 {
            controller.openSendLater()
            return true
        }

        // 4. Strictly surface-scoped `⌘↵` Send (NEVER falls through to a hidden thread or filtered-out agent!)
        if flags == .command && event.keyCode == 36 {
            // Let modal sheets handle their own `.keyboardShortcut(.return, modifiers: .command)`
            if controller.isComposeOpen || controller.handoffSourceThread != nil
                || controller.isNewAgentModalOpen || controller.isFluidUIModalOpen
                || controller.isFeedbackModalOpen {
                return false
            }
            if controller.hasAnyModalOpen {
                return false
            }
            if controller.destination == .agents {
                if controller.orcaViewMode == .unifiedFlow {
                    if let targetId = controller.effectiveUnifiedReplyTargetId,
                       !controller.isSending(threadId: targetId),
                       !controller.unifiedComposerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Task { await controller.sendAgentReply(threadId: targetId, text: controller.unifiedComposerText, origin: .unifiedFlow) }
                    }
                    return true
                }
                if let thread = controller.activeThread, thread.summary.source == .orca,
                   !controller.isSending(threadId: thread.id),
                   !controller.agentReplyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Task { await controller.sendAgentReply(threadId: thread.id, text: controller.agentReplyText, origin: .agentChat) }
                    return true
                }
                return false
            }
            if controller.destination == .inbox || controller.destination == .teams || controller.destination == .outlook {
                if let thread = controller.activeThread,
                   thread.summary.source != .orca,
                   !controller.isSending(threadId: thread.id),
                   !controller.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Task { await controller.sendHumanReply() }
                    return true
                }
            }
            return false
        }

        // 5. Modal-specific keyboard handling
        if controller.isPaletteOpen {
            if event.keyCode == 125 {
                controller.paletteSelectionIndex += 1
                return true
            }
            if event.keyCode == 126 {
                controller.paletteSelectionIndex = max(0, controller.paletteSelectionIndex - 1)
                return true
            }
            return false
        }

        if controller.quickLabelTargetRow != nil {
            if event.keyCode == 125 {
                controller.quickLabelSelectedIndex += 1
                return true
            }
            if event.keyCode == 126 {
                controller.quickLabelSelectedIndex = max(0, controller.quickLabelSelectedIndex - 1)
                return true
            }
            return false
        }

        if let snoozeRow = controller.snoozeTargetRow, flags.isEmpty {
            switch chars {
            case "1":
                Task { await controller.snoozeThread(snoozeRow.id, preset: .laterToday) }
                return true
            case "2":
                Task { await controller.snoozeThread(snoozeRow.id, preset: .tomorrowMorning) }
                return true
            case "3":
                Task { await controller.snoozeThread(snoozeRow.id, preset: .nextWeek) }
                return true
            case "l":
                controller.closeSnoozePicker()
                Task { await controller.snoozeLater(threadId: snoozeRow.id) }
                return true
            default:
                return false
            }
        }

        // `?` toggles Keyboard Shortcuts overlay (must run before `hasAnyModalOpen` so `?` can also close it!)
        if !isEditingText() && event.characters == "?" {
            if controller.showShortcutsOverlay || !controller.hasAnyModalOpen {
                withAnimation(DreamMotion.modalEnter) {
                    controller.showShortcutsOverlay.toggle()
                }
                return true
            }
        }

        // Block ALL plain-key triage shortcuts whenever any modal is open
        if controller.hasAnyModalOpen {
            return false
        }

        // Shift+E archives Outlook email directly in Microsoft Graph (with 5s Undo grace window)
        if !isEditingText() && flags == .shift && chars == "e" {
            if controller.destination == .inbox || controller.destination == .outlook {
                Task { await controller.archiveOutlookEmail() }
                return true
            }
        }

        // Do not intercept plain typing inside editable TextField / TextEditor
        if isEditingText() || !flags.isEmpty {
            return false
        }

        // Global non-editing shortcuts (work even on Connections/Settings)
        if chars == "c" {
            controller.openCompose()
            return true
        }
        if chars == "z" {
            Task { await controller.undoLastAction() }
            return true
        }

        // Do not run list/thread triage on Connections or Settings
        if controller.destination == .connections || controller.destination == .settings {
            return false
        }

        // Plain-key triage shortcuts
        switch chars {
        case "j":
            Task { await controller.stepThread(delta: 1) }
            return true
        case "k":
            Task { await controller.stepThread(delta: -1) }
            return true
        case "e":
            Task { await controller.markDone() }
            return true
        case "l":
            Task { await controller.snoozeLater() }
            return true
        case "h":
            controller.openSnoozePicker()
            return true
        case "u":
            Task { await controller.toggleUnread() }
            return true
        case "f":
            controller.openQuickLabelPicker()
            return true
        case "s":
            Task { await controller.toggleStar() }
            return true
        case "a":
            if (controller.destination == .inbox || controller.isSplitChannelDestination),
               let thread = controller.activeThread, thread.summary.source != .orca {
                controller.openAgentHandoff(for: thread)
                return true
            }
            return false
        case "d":
            if controller.destination == .agents && controller.orcaViewMode == .agentChats,
               let thread = controller.activeThread, thread.summary.source == .orca {
                controller.selectAgentTab(controller.activeAgentTab == .diff ? .chat : .diff)
                controller.showKeyHUD("D", controller.activeAgentTab == .diff ? "Git Diff" : "Chat")
                return true
            }
            return false
        case "t":
            if controller.destination == .agents && controller.orcaViewMode == .agentChats,
               let thread = controller.activeThread, thread.summary.source == .orca {
                controller.selectAgentTab(controller.activeAgentTab == .terminal ? .chat : .terminal)
                controller.showKeyHUD("T", controller.activeAgentTab == .terminal ? "Terminal" : "Chat")
                return true
            }
            return false
        case "/":
            if (controller.destination == .inbox && controller.openThreadId == nil) || controller.isSplitChannelDestination {
                controller.toggleInlineFilter()
                return true
            }
            return false
        case "r":
            if controller.destination == .agents && controller.orcaViewMode == .unifiedFlow {
                controller.focusReplyComposer()
                controller.showKeyHUD("R", "Reply")
                return true
            }
            if controller.activeThread != nil {
                controller.focusReplyComposer()
                controller.showKeyHUD("R", "Reply")
                return true
            }
            return false
        default:
            break
        }

        // Arrow / Return navigation
        switch event.keyCode {
        case 125:
            Task { await controller.stepThread(delta: 1) }
            return true
        case 126:
            Task { await controller.stepThread(delta: -1) }
            return true
        case 36:
            if controller.destination == .inbox && controller.openThreadId == nil,
               let row = controller.visibleOrderedRows[safe: controller.selectedRowIndex] {
                if row.source == .orca {
                    controller.jumpToThread(id: row.id)
                } else {
                    Task { await controller.openThread(id: row.id) }
                }
                return true
            }
            if controller.isSplitChannelDestination && controller.activeThread != nil {
                controller.focusReplyComposer()
                return true
            }
            return false
        default:
            return false
        }
    }
}
