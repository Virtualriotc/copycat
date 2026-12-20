import AppKit
import Foundation
import SingleWorkspaceCore

/// A message the user told Copycat to send at a chosen time. Stored with the drafts.
struct ScheduledMessage: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let recipient: String
    let content: UnsentDrafts.InFlight.Content
    let sendAt: Date

    var text: String {
        switch content {
        case .reply(_, let text, _):
            return text
        case .compose(let draft):
            let trimmed = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty && draft.isForward {
                return draft.subject.isEmpty ? "Forward email" : draft.subject
            }
            return draft.body
        case .newTeamsDM(_, _, let text):
            return text
        case .forward(_, _, let comment):
            let trimmed = comment.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "Forward email" : comment
        case .outlookMutation:
            return ""
        }
    }

    var threadId: String? {
        switch content {
        case .reply(let threadId, _, _):
            return threadId
        case .compose(let draft):
            if draft.isForward { return draft.forwardSourceThreadId }
            return (draft.channel == .teams && draft.teamsMode == .existing) ? draft.teamsThreadId : nil
        case .forward(let threadId, _, _):
            return threadId
        case .outlookMutation(let threadId):
            return threadId
        case .newTeamsDM:
            return nil
        }
    }
}

/// Which composer the Send later picker was opened from.
enum SendLaterTarget: Equatable {
    case reply(threadId: String)
    case compose
}

extension WorkspaceController {
    func scheduledMessages(for threadId: String) -> [ScheduledMessage] {
        scheduledMessages.filter { $0.threadId == threadId }
    }

    // MARK: Scheduling

    /// Takes the text out of the composer and keeps it until `date`.
    func scheduleMessage(at date: Date) async {
        guard let target = sendLaterTarget else { return }
        guard date > Date() else {
            showToast(ToastPayload(message: "Pick a time in the future", isError: true))
            return
        }
        closeSendLater()

        let content: UnsentDrafts.InFlight.Content
        let recipient: String
        switch target {
        case .reply(let threadId):
            let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let thread = activeThread, thread.id == threadId, openThreadId == threadId, !text.isEmpty else { return }
            content = .reply(threadId: threadId, text: text, replyAll: outlookReplyAll)
            recipient = thread.summary.channelOrWorkspace ?? thread.summary.senderName
            draftText = ""
            outlookReplyAll = false
            replyDrafter.forget(threadId)
        case .compose:
            let draft = composeDraft
            guard draft.isForward || !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            content = .compose(draft)
            if draft.isForward {
                recipient = draft.to.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "Recipient"
            } else if draft.channel == .teams {
                if draft.teamsMode == .newDM {
                    let email = draft.teamsDMRecipient.trimmingCharacters(in: .whitespacesAndNewlines)
                    recipient = knownContacts.first(where: { $0.email.caseInsensitiveCompare(email) == .orderedSame })?.name ?? email
                } else {
                    let row = allWorkRows.first { $0.id == draft.teamsThreadId }
                    recipient = row?.channelOrWorkspace ?? row?.senderName ?? "Teams"
                }
            } else {
                recipient = draft.to.split(separator: ",").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "Recipient"
            }
            discardComposeDraft()
        }

        scheduledMessages.append(ScheduledMessage(id: UUID().uuidString, recipient: recipient, content: content, sendAt: date))
        scheduledMessages.sort { $0.sendAt < $1.sendAt }
        await saveDraftsNow()
        startSendingScheduledMessages()
        showToast(ToastPayload(message: "Sends to \(recipient) \(SendLater.label(for: date)) if Copycat is running"))
    }

    /// Takes a message off the schedule and puts it back where it was written.
    func editScheduledMessage(id: String) async {
        guard !sendingScheduledIds.contains(id),
              let index = scheduledMessages.firstIndex(where: { $0.id == id }) else { return }
        let message = scheduledMessages.remove(at: index)
        isScheduledListOpen = false
        switch message.content {
        case .reply(let threadId, let text, let replyAll):
            if (try? await database.fetchThreadDetail(id: threadId)) != nil {
                returnReplyText(text, threadId: threadId, replyAll: replyAll)
                await saveDraftsNow()
                if openThreadId != threadId {
                    jumpToThread(id: threadId)
                    await openThread(id: threadId)
                }
                focusReplyComposer()
            } else {
                var fallback = ComposeDraft()
                fallback.channel = threadId.hasPrefix("teams-") ? .teams : .outlook
                fallback.body = text
                promoteToComposeDraft(fallback)
                await saveDraftsNow()
                openCompose()
                showToast(ToastPayload(message: "Original conversation is gone — opened your scheduled reply in Compose"))
            }
        case .compose(let draft):
            promoteToComposeDraft(draft)
            await saveDraftsNow()
            openCompose()
        case .newTeamsDM(let email, _, let text):
            var draft = ComposeDraft()
            draft.channel = .teams
            draft.teamsMode = .newDM
            draft.teamsDMRecipient = email
            draft.body = text
            promoteToComposeDraft(draft)
            await saveDraftsNow()
            openCompose()
        case .forward(let threadId, let to, let comment):
            var draft = ComposeDraft()
            draft.channel = .outlook
            draft.to = to.joined(separator: ", ")
            draft.body = comment
            draft.forwardSourceThreadId = threadId
            if let row = allWorkRows.first(where: { $0.id == threadId }) {
                draft.forwardMessageId = row.externalId
                draft.subject = row.title.lowercased().hasPrefix("fwd:") ? row.title : "Fwd: \(row.title)"
            }
            promoteToComposeDraft(draft)
            await saveDraftsNow()
            openCompose()
        case .outlookMutation:
            await saveDraftsNow()
        }
        if scheduledMessages.isEmpty {
            stopScheduledMessageTimers()
        } else {
            startSendingScheduledMessages()
        }
    }

    func cancelScheduledMessage(id: String) async {
        guard !sendingScheduledIds.contains(id),
              let index = scheduledMessages.firstIndex(where: { $0.id == id }) else { return }
        let removed = scheduledMessages.remove(at: index)
        await saveDraftsNow()
        if scheduledMessages.isEmpty {
            stopScheduledMessageTimers()
            isScheduledListOpen = false
        } else {
            startSendingScheduledMessages()
        }
        showToast(ToastPayload(message: "Cancelled scheduled message to \(removed.recipient)"))
    }

    func sendScheduledMessageNow(id: String) async {
        guard let message = scheduledMessages.first(where: { $0.id == id }) else { return }
        isScheduledListOpen = false
        await send(message)
        if scheduledMessages.isEmpty {
            stopScheduledMessageTimers()
        } else {
            startSendingScheduledMessages()
        }
    }

    // MARK: Wake-Aware Exact Scheduling (0.0% idle CPU, zero 15s polling)

    func startSendingScheduledMessages() {
        guard !inMemoryMode else { return }
        scheduledSendTask?.cancel()
        scheduledSendTask = nil
        guard !scheduledMessages.isEmpty else {
            removeScheduledWakeObservers()
            return
        }
        installScheduledWakeObservers()
        scheduledSendTask = Task { [weak self] in
            while !Task.isCancelled {
                let nextDeadline: Date? = self?.scheduledMessages.first?.sendAt
                guard let next = nextDeadline else { break }
                let remaining = next.timeIntervalSinceNow
                if remaining > 0.25 {
                    // Sleep directly to the exact deadline (capped at 1 hour); wake/clock observers restart immediately on wake.
                    // Do not hold a strong self reference across the sleep.
                    let sleepSeconds = min(3600.0, remaining)
                    try? await Task.sleep(nanoseconds: UInt64(sleepSeconds * 1_000_000_000))
                    guard !Task.isCancelled else { break }
                }
                guard let controller = self else { break }
                await controller.sendDueMessages()
                // Avoid tight loop if a message failed or still waits.
                if let nextAfter = controller.scheduledMessages.first?.sendAt, nextAfter == next, nextAfter.timeIntervalSinceNow <= 0.25 {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
            }
            if let self, !Task.isCancelled {
                self.scheduledSendTask = nil
                if self.scheduledMessages.isEmpty {
                    self.removeScheduledWakeObservers()
                }
            }
        }
    }

    func stopScheduledMessageTimers() {
        scheduledSendTask?.cancel()
        scheduledSendTask = nil
        removeScheduledWakeObservers()
    }

    private func installScheduledWakeObservers() {
        guard scheduledWakeObservers.isEmpty else { return }
        let wsCenter = NSWorkspace.shared.notificationCenter
        let defCenter = NotificationCenter.default
        let onWake: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.scheduledMessages.isEmpty else { return }
                await self.sendDueMessages()
                self.startSendingScheduledMessages()
            }
        }
        scheduledWakeObservers.append((wsCenter, wsCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: onWake)))
        scheduledWakeObservers.append((defCenter, defCenter.addObserver(forName: NSNotification.Name.NSSystemClockDidChange, object: nil, queue: .main, using: onWake)))
    }

    private func removeScheduledWakeObservers() {
        for (center, token) in scheduledWakeObservers {
            center.removeObserver(token)
        }
        scheduledWakeObservers.removeAll()
    }

    func sendDueMessages(now: Date = Date()) async {
        for message in scheduledMessages {
            switch SendLater.decision(sendAt: message.sendAt, now: now) {
            case .wait:
                continue
            case .send:
                await send(message)
            case .tooLate:
                await returnMissedMessage(message)
            }
        }
    }

    /// Stays on the schedule until it is queued or back as a draft, so a crash in between can't lose it.
    private func send(_ message: ScheduledMessage) async {
        guard scheduledMessages.contains(where: { $0.id == message.id }),
              sendingScheduledIds.insert(message.id).inserted else { return }
        defer { sendingScheduledIds.remove(message.id) }
        switch message.content {
        case .reply(let threadId, let text, let replyAll):
            await sendReplyInBackground(text, threadId: threadId, replyAll: replyAll)
        case .compose(let draft):
            await sendComposeInBackground(draft, recipient: message.recipient)
        case .newTeamsDM(let email, let name, let text):
            var draft = ComposeDraft()
            draft.channel = .teams
            draft.teamsMode = .newDM
            draft.teamsDMRecipient = email
            draft.body = text
            await sendComposeInBackground(draft, recipient: name)
        case .forward(let threadId, let to, let comment):
            var draft = ComposeDraft()
            draft.channel = .outlook
            draft.to = to.joined(separator: ", ")
            draft.body = comment
            draft.forwardSourceThreadId = threadId
            if let row = allWorkRows.first(where: { $0.id == threadId }) {
                draft.forwardMessageId = row.externalId
                draft.subject = row.title.lowercased().hasPrefix("fwd:") ? row.title : "Fwd: \(row.title)"
            }
            await sendComposeInBackground(draft, recipient: message.recipient)
        case .outlookMutation:
            break
        }
        scheduledMessages.removeAll { $0.id == message.id }
        await saveDraftsNow()
    }

    private func returnMissedMessage(_ message: ScheduledMessage) async {
        guard !sendingScheduledIds.contains(message.id),
              let index = scheduledMessages.firstIndex(where: { $0.id == message.id }) else { return }
        scheduledMessages.remove(at: index)
        if case .reply(let threadId, let text, _) = message.content,
           (try? await database.fetchThreadDetail(id: threadId)) == nil {
            var fallback = ComposeDraft()
            fallback.channel = threadId.hasPrefix("teams-") ? .teams : .outlook
            fallback.body = text
            returnToDrafts(.compose(fallback))
        } else {
            returnToDrafts(message.content)
        }
        await saveDraftsNow()
        let reason = "Copycat wasn't running \(SendLater.label(for: message.sendAt))"
        showToast(ToastPayload(message: "Not sent to \(message.recipient): \(reason). It's back as a draft", isError: true))
        NotificationBridge.shared.postNotSent(
            to: message.recipient, reason: reason, threadId: message.threadId
        )
    }
}
