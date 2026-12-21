import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Calm, distraction-free thread detail & honest reply composer for Teams (DMs, Groups & Channels),
/// Outlook (To/CC, Attachments, clickable links, Reply/Reply All), and Orca Agent sessions.
/// Features Human ↔ Orca Agent handoff (`A`), `LazyVStack` message rendering, and per-thread send locks.
struct ThreadDetailView: View {
    @Bindable var controller: WorkspaceController
    let thread: ThreadDetail
    var embeddedInSplit: Bool = false
    @Environment(\.dream) private var p
    @FocusState private var worktreeCommentFocused: Bool
    @State private var isEditingWorktreeComment: Bool = false
    @State private var worktreeCommentDraft: String = ""
    @State private var copiedTerminal: Bool = false

    private var isAgentThread: Bool {
        thread.summary.source == .orca
    }

    private var isSendingThisThread: Bool {
        controller.isSending(threadId: thread.id)
    }

    private var linkedRow: InboxRowSummary? {
        guard let lid = thread.summary.linkedThreadId else { return nil }
        return controller.allWorkRows.first(where: { $0.id == lid })
    }

    var body: some View {
        VStack(spacing: 0) {
            topActionBar
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    headerBlock
                    if isAgentThread {
                        orcaControlStrip
                    }
                    if let linked = linkedRow {
                        linkedThreadBanner(linked)
                    }
                    if isAgentThread {
                        agentContent
                    } else {
                        humanMessagesContent
                    }
                }
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, embeddedInSplit ? 26 : 44)
                .padding(.top, 18)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    LinearGradient(
                        colors: [p.appBg.opacity(0), p.appBg],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 14)
                    .allowsHitTesting(false)

                    VStack(spacing: 0) {
                        if !isAgentThread {
                            ReplyDraftRow(controller: controller, thread: thread)
                        }
                        ThreadReplyComposerSection(controller: controller, thread: thread)
                    }
                    .frame(maxWidth: 720)
                    .padding(.horizontal, embeddedInSplit ? 26 : 44)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity)
                    .background(p.appBg)
                }
            }
            .modifier(LatestMessageAnchor(enabled: opensAtLatestMessage))
            .id(thread.id)
        }
        .background(p.appBg)
        .onChange(of: thread.id) { _, _ in
            isEditingWorktreeComment = false
            worktreeCommentDraft = ""
        }
        .onChange(of: controller.escapeInlineEditToken) { _, _ in
            if isEditingWorktreeComment {
                isEditingWorktreeComment = false
                worktreeCommentDraft = ""
            }
        }
    }

    /// Chats open at the newest message. Emails and agent threads read from the top.
    private var opensAtLatestMessage: Bool {
        thread.summary.source == .teams || thread.summary.source == .whatsapp
    }

    // MARK: - Compact Non-Duplicated Top Bar

    private var topActionBar: some View {
        HStack(spacing: 6) {
            if !embeddedInSplit {
                Button {
                    controller.closeThread()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(p.dim)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(DreamPressButtonStyle())
                .help("Back (Esc)")
            }

            // Contextual non-repeating breadcrumb — single combined Text so narrow windows never leave a dangling middot
            if isAgentThread {
                let harnessText = Text(thread.summary.agentHarness?.displayName ?? "Agent")
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundColor(p.dim)
                if let branch = thread.summary.branchName, !branch.isEmpty {
                    (harnessText + Text("  ·  \(branch)").font(DreamFont.mono(11)).foregroundColor(p.faint))
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 52, alignment: .leading)
                } else {
                    harnessText
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(minWidth: 52, alignment: .leading)
                }
            } else {
                HStack(spacing: 5) {
                    Text(thread.summary.channelOrWorkspace ?? thread.summary.senderName)
                        .font(DreamFont.sans(12.5, weight: .medium))
                        .foregroundStyle(p.dim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Text("· \(RelativeTimeFormatter.shortAge(from: thread.summary.updatedAt))")
                        .font(DreamFont.sans(11.5))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(minWidth: 52, alignment: .leading)
            }

            Spacer(minLength: 4)

            if isAgentThread {
                if thread.summary.agentState == .working, thread.summary.orcaTerminalId != nil {
                    Button {
                        Task { await controller.interruptAgent(threadId: thread.id) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "stop.fill")
                                .font(.system(size: 8))
                            Text("Stop")
                                .font(DreamFont.sans(12, weight: .medium))
                        }
                        .foregroundStyle(p.danger)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(p.dangerSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Send interrupt (⌃C) to Orca terminal")
                }

                Button {
                    Task { await controller.openInOrca(terminalHandle: thread.summary.orcaTerminalId) }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11))
                        Text("Orca")
                            .font(DreamFont.sans(12, weight: .medium))
                    }
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(DreamPressButtonStyle())
                .fixedSize(horizontal: true, vertical: false)
                .help("Open terminal tab in Orca")
            } else {
                // Copycat's 100× Moat: Hand off any Teams/Outlook message to an existing OR fresh Orca coding agent!
                if !controller.orcaSessions.isEmpty || !controller.orcaProjects.isEmpty {
                    Button {
                        controller.openAgentHandoff(for: thread)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.system(size: 10.5, weight: .medium))
                            Text("Agent")
                                .font(DreamFont.sans(12, weight: .medium))
                        }
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 9)
                        .frame(height: 26)
                        .background(p.accentSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Hand off to an Orca coding agent (A / ⌘⇧A)")
                }

                if thread.summary.source != .outlook, let url = SafeURL.httpURL(from: thread.summary.webUrl) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(p.dim)
                            .frame(width: 27, height: 27)
                            .clipShape(Circle())
                            .overlay(Circle().strokeBorder(p.line, lineWidth: 1))
                    }
                    .buttonStyle(DreamPressButtonStyle(scale: 0.94))
                    .help("Open in \(thread.summary.source.displayName)")
                }
            }

            // Quick Label (`F`)
            Button {
                controller.openQuickLabelPicker(for: thread.summary)
            } label: {
                if let folder = controller.folder(for: thread.summary.folderId) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(folder.swatchColor(in: p))
                            .frame(width: 6, height: 6)
                        Text(folder.name)
                            .font(DreamFont.sans(11.5, weight: .medium))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(p.wash)
                    .clipShape(Capsule())
                } else {
                    Image(systemName: "tag")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(p.dim)
                        .frame(width: 27, height: 27)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(p.line, lineWidth: 1))
                }
            }
            .buttonStyle(DreamPressButtonStyle(scale: 0.94))
            .fixedSize(horizontal: true, vertical: false)
            .help("Quick label (F)")

            if thread.summary.source == .outlook {
                // Keep primary Outlook controls inside 340pt at 900px min-width; fold secondary actions cleanly into `•••`
                CircleActionButton(icon: "checkmark", tooltip: "Mark done (E)") {
                    Task { await controller.markDone(threadId: thread.id) }
                }

                CircleActionButton(icon: "archivebox", tooltip: "Archive in Outlook (⇧E)") {
                    Task { await controller.archiveOutlookEmail(threadId: thread.id) }
                }

                CircleActionButton(icon: "arrowshape.turn.up.right", tooltip: "Forward email (⌘⇧F)") {
                    controller.openForwardCompose(for: thread)
                }

                CircleActionButton(
                    icon: "trash",
                    tooltip: "Delete in Outlook (⌘⌫)",
                    hoverColor: p.danger
                ) {
                    Task { await controller.deleteOutlookEmail(threadId: thread.id) }
                }

                Menu {
                    Button(thread.summary.isStarred ? "Unstar (S)" : "Star (S)") {
                        Task { await controller.toggleStar(threadId: thread.id) }
                    }
                    Button(thread.summary.isUnread ? "Mark read (U)" : "Mark unread (U)") {
                        Task { await controller.toggleUnread(threadId: thread.id) }
                    }
                    Button("Snooze until… (H)") {
                        controller.openSnoozePicker(for: thread.summary)
                    }
                    Menu("Move to Outlook folder") {
                        Button("Archive") {
                            Task { await controller.archiveOutlookEmail(threadId: thread.id) }
                        }
                        let extraFolders = controller.outlookMailFolders.filter {
                            $0.displayName.caseInsensitiveCompare("Archive") != .orderedSame
                        }
                        if !extraFolders.isEmpty {
                            Divider()
                            ForEach(extraFolders) { folder in
                                Button(folder.displayName) {
                                    Task {
                                        await controller.moveOutlookEmail(
                                            threadId: thread.id,
                                            destinationId: folder.id,
                                            destinationLabel: folder.displayName
                                        )
                                    }
                                }
                            }
                        } else {
                            Divider()
                            Button("Load Outlook folders…") {
                                Task {
                                    await controller.loadOutlookMailFolders(forceRefresh: true)
                                    if controller.outlookMailFolders.isEmpty {
                                        controller.showToast(ToastPayload(message: "Could not load Outlook folders — check Connections", isError: true))
                                    }
                                }
                            }
                        }
                    }
                    if let url = SafeURL.httpURL(from: thread.summary.webUrl) {
                        Button("Open in Outlook") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Divider()
                    Button("Mute (L)") {
                        Task { await controller.snoozeLater(threadId: thread.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(p.dim)
                        .frame(width: 27, height: 27)
                        .clipShape(Circle())
                        .overlay(Circle().strokeBorder(p.line, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More email actions")
                .onAppear {
                    if controller.outlookMailFolders.isEmpty && controller.m365Auth.signedIn {
                        Task { await controller.loadOutlookMailFolders() }
                    }
                }
            } else {
                CircleActionButton(
                    icon: "clock",
                    tooltip: "Snooze until… (H)",
                    isActive: thread.summary.snoozeUntil != nil
                ) {
                    controller.openSnoozePicker(for: thread.summary)
                }

                CircleActionButton(
                    icon: thread.summary.isUnread ? "envelope.open" : "envelope.badge",
                    tooltip: thread.summary.isUnread ? "Mark read (U)" : "Mark unread (U)"
                ) {
                    Task { await controller.toggleUnread(threadId: thread.id) }
                }

                CircleActionButton(
                    icon: thread.summary.isStarred ? "star.fill" : "star",
                    tooltip: thread.summary.isStarred ? "Unstar (S)" : "Star (S)",
                    isActive: thread.summary.isStarred,
                    activeColor: Color(hex: 0xD99018)
                ) {
                    Task { await controller.toggleStar(threadId: thread.id) }
                }

                CircleActionButton(icon: "checkmark", tooltip: "Mark done (E)") {
                    Task { await controller.markDone(threadId: thread.id) }
                }

                CircleActionButton(icon: "bell.slash", tooltip: "Mute (L)") {
                    Task { await controller.snoozeLater(threadId: thread.id) }
                }
            }
        }
        .frame(height: embeddedInSplit ? 46 : 52)
        .padding(.horizontal, 16)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.line).frame(height: 1)
        }
    }

    // MARK: - Title + Honest Reply Status

    private var headerBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(thread.summary.title)
                .font(DreamFont.sans(18.5, weight: .semibold))
                .tracking(-0.3)
                .foregroundStyle(p.text)

            HStack(spacing: 8) {
                SourceTile(source: thread.summary.source, harness: thread.summary.agentHarness, size: 15)
                Text(embeddedInSplit && isAgentThread
                     ? (thread.summary.projectName ?? "Orca")
                     : thread.whereLabel)
                    .font(DreamFont.sans(12))
                    .foregroundStyle(p.faint)
                    .lineLimit(1)

                if controller.followUpRemindersEnabled, let followUp = FollowUp.label(for: thread.summary) {
                    Text("·").foregroundStyle(p.faint)
                    Text(followUp)
                        .font(DreamFont.sans(11.5, weight: .medium))
                        .foregroundStyle(p.accentText)
                } else if thread.summary.replyState != .none {
                    Text("·").foregroundStyle(p.faint)
                    replyStatusLabel(thread.summary.replyState)
                }

                if let snooze = thread.summary.snoozeUntil, snooze > Date() {
                    Text("·").foregroundStyle(p.faint)
                    HStack(spacing: 4) {
                        Image(systemName: "clock").font(.system(size: 10))
                        Text("Snoozed until \(SnoozePreset.shortWakeLabel(for: snooze))")
                            .font(DreamFont.sans(11.5, weight: .medium))
                    }
                    .foregroundStyle(p.accentText)
                }
            }
        }
    }

    private func linkedThreadBanner(_ linked: InboxRowSummary) -> some View {
        HStack(spacing: 10) {
            if linked.source == .orca {
                StatusGlyph(state: linked.agentState ?? .done, size: 9)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Handed off to \(linked.projectName ?? "Orca") · \(linked.title)")
                        .font(DreamFont.sans(12, weight: .semibold))
                        .foregroundStyle(p.text)
                        .lineLimit(1)
                    Text("\(linked.senderName) · \(linked.agentState?.label ?? "Active")")
                        .font(DreamFont.sans(11))
                        .foregroundStyle(p.faint)
                }
                Spacer()
                Button("Open Agent →") {
                    controller.jumpToThread(id: linked.id)
                }
                .font(DreamFont.sans(11.5, weight: .medium))
                .foregroundStyle(p.accentText)
                .padding(.horizontal, 9)
                .frame(height: 24)
                .background(p.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(DreamPressButtonStyle())
            } else {
                SourceTile(source: linked.source, size: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Linked \(linked.source.displayName): \(linked.channelOrWorkspace ?? linked.senderName)")
                        .font(DreamFont.sans(12, weight: .semibold))
                        .foregroundStyle(p.text)
                        .lineLimit(1)
                    Text(linked.title)
                        .font(DreamFont.sans(11))
                        .foregroundStyle(p.faint)
                        .lineLimit(1)
                }
                Spacer()
                Button("Draft reply →") {
                    controller.draftUpdateFromAgent(thread)
                }
                .font(DreamFont.sans(11.5, weight: .medium))
                .foregroundStyle(p.primaryButtonFg)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(p.primaryButtonBg)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(DreamPressButtonStyle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(p.appSurface)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }

    @ViewBuilder
    private func replyStatusLabel(_ state: ReplyState) -> some View {
        switch state {
        case .needsYourReply:
            HStack(spacing: 5) {
                Circle().fill(p.accent).frame(width: 5.5, height: 5.5)
                Text("Awaiting your reply")
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.accentText)
            }
        case .youReplied:
            HStack(spacing: 4) {
                Image(systemName: "arrowshape.turn.up.left")
                    .font(.system(size: 10))
                Text("You replied")
                    .font(DreamFont.sans(12))
            }
            .foregroundStyle(p.faint)
        case .working:
            HStack(spacing: 5) {
                StatusGlyph(state: .working, size: 8.5)
                Text("Working")
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.accentText)
            }
        case .automated:
            Text("Automated notification")
                .font(DreamFont.sans(12))
                .foregroundStyle(p.faint)
        case .none:
            EmptyView()
        }
    }

    // MARK: - Human Messages (Outlook Email Reader + Teams Conversation Thread)

    @ViewBuilder
    private var humanMessagesContent: some View {
        if thread.summary.source == .outlook {
            outlookReaderContent
        } else {
            teamsConversationContent
        }
    }

    private var outlookReaderContent: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            if thread.messages.isEmpty {
                HStack(spacing: 8) {
                    if controller.isHydratingThread {
                        CopycatSpinner(size: 12)
                        Text("Loading full email…")
                            .font(DreamFont.sans(13))
                            .foregroundStyle(p.faint)
                    } else {
                        Text("This email has no text body.")
                            .font(DreamFont.sans(13))
                            .foregroundStyle(p.faint)
                    }
                }
            } else {
                ForEach(thread.messages) { msg in
                    VStack(alignment: .leading, spacing: 13) {
                        HStack(alignment: .top, spacing: 10) {
                            AvatarCircle(
                                name: msg.isFromUser ? controller.currentUserDisplayName : msg.authorName,
                                isUser: msg.isFromUser,
                                size: 30
                            )
                            VStack(alignment: .leading, spacing: 2.5) {
                                HStack(spacing: 6) {
                                    Text(msg.isFromUser ? "You" : msg.authorName)
                                        .font(DreamFont.sans(13.5, weight: .semibold))
                                        .foregroundStyle(p.text)
                                    if !msg.isFromUser, let email = thread.summary.recipientTarget, email.contains("@") {
                                        Text(email)
                                            .font(DreamFont.mono(11))
                                            .foregroundStyle(p.faint)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Text(msg.timestamp.formatted(date: .abbreviated, time: .shortened))
                                        .font(DreamFont.sans(11.5))
                                        .monospacedDigit()
                                        .foregroundStyle(p.faint)
                                }

                                if !msg.isFromUser, let toSum = thread.summary.toRecipientsSummary, !toSum.isEmpty {
                                    Text("To: \(toSum)")
                                        .font(DreamFont.sans(11.5))
                                        .foregroundStyle(p.faint)
                                        .lineLimit(1)
                                }
                                if !msg.isFromUser, let ccSum = thread.summary.ccRecipientsSummary, !ccSum.isEmpty {
                                    Text("CC: \(ccSum)")
                                        .font(DreamFont.sans(11.5))
                                        .foregroundStyle(p.faint)
                                        .lineLimit(1)
                                }
                            }
                        }

                        if !msg.isFromUser && (!controller.activeThreadAttachments.isEmpty || thread.summary.hasAttachments) {
                            HStack(spacing: 6) {
                                if controller.activeThreadAttachments.isEmpty {
                                    HStack(spacing: 5) {
                                        Image(systemName: "paperclip").font(.system(size: 10.5))
                                        Text("Has attachments — open in Outlook to download")
                                            .font(DreamFont.sans(11.5))
                                    }
                                    .foregroundStyle(p.dim)
                                    .padding(.horizontal, 9)
                                    .frame(height: 24)
                                    .background(p.wash)
                                    .clipShape(Capsule())
                                } else {
                                    let openableURL = SafeURL.httpURL(from: thread.summary.webUrl)
                                    ForEach(controller.activeThreadAttachments.prefix(4)) { att in
                                        Button {
                                            if let url = openableURL {
                                                NSWorkspace.shared.open(url)
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                Image(systemName: "paperclip").font(.system(size: 10))
                                                Text(att.name)
                                                    .font(DreamFont.sans(11.5, weight: .medium))
                                                    .lineLimit(1)
                                                Text(att.formattedSize)
                                                    .font(DreamFont.mono(10))
                                                    .foregroundStyle(p.faint)
                                            }
                                            .foregroundStyle(p.text)
                                            .padding(.horizontal, 9)
                                            .frame(height: 24)
                                            .background(p.wash)
                                            .clipShape(Capsule())
                                        }
                                        .buttonStyle(DreamPressButtonStyle())
                                        .disabled(openableURL == nil)
                                        .help(openableURL == nil ? att.name : "Open email in Outlook to view attachment")
                                    }
                                }
                                Spacer()
                            }
                        }

                        Divider().overlay(p.lineSubtle)

                        RichMessageBodyView(
                            rawText: msg.body,
                            fontSize: 13.8,
                            lineSpacing: 5.5,
                            collapseQuotes: !msg.isFromUser
                        )
                    }
                    .padding(18)
                    .background(msg.isFromUser ? p.appSurface : p.appRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                }
            }
        }
    }

    private struct SpeakerTurnGroup: Identifiable {
        let id: String
        let authorName: String
        let isFromUser: Bool
        let timestamp: Date
        let messages: [MessageItem]
    }

    private struct SubtleSpeakerTone {
        let name: Color
        let avatarTint: Color
        let stripe: Color
        let wash: Color
    }

    /// Six ultra-restrained architectural mineral tones (zero neon/rainbow) for distinguishing
    /// speakers in Teams group chats & channels while keeping message body text pure neutral.
    private func subtleSpeakerTone(for authorName: String) -> SubtleSpeakerTone {
        let lightNames: [UInt32] = [0x3B5373, 0x3D6357, 0x7A543E, 0x5D4B73, 0x365E6B, 0x6E5D3B]
        let darkNames:  [UInt32] = [0x9BB5D6, 0x94C2B2, 0xD4AE96, 0xBCA9D4, 0x92BCC9, 0xCAB994]
        let hash = abs(authorName.lowercased().unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) })
        let idx = hash % lightNames.count
        let hex = p.isDark ? darkNames[idx] : lightNames[idx]
        let base = Color(hex: hex)
        return SubtleSpeakerTone(
            name: base,
            avatarTint: base,
            stripe: base.opacity(p.isDark ? 0.50 : 0.42),
            wash: base.opacity(p.isDark ? 0.055 : 0.032)
        )
    }

    private var groupedTeamsTurns: [SpeakerTurnGroup] {
        var groups: [SpeakerTurnGroup] = []
        for msg in thread.messages {
            if let last = groups.last,
               last.isFromUser == msg.isFromUser,
               last.authorName.caseInsensitiveCompare(msg.authorName) == .orderedSame,
               abs(msg.timestamp.timeIntervalSince(last.messages.last?.timestamp ?? last.timestamp)) <= 300 {
                let updated = SpeakerTurnGroup(
                    id: last.id,
                    authorName: last.authorName,
                    isFromUser: last.isFromUser,
                    timestamp: last.timestamp,
                    messages: last.messages + [msg]
                )
                groups[groups.count - 1] = updated
            } else {
                groups.append(SpeakerTurnGroup(
                    id: msg.id,
                    authorName: msg.authorName,
                    isFromUser: msg.isFromUser,
                    timestamp: msg.timestamp,
                    messages: [msg]
                ))
            }
        }
        return groups
    }

    private var isMultiSpeakerChat: Bool {
        if thread.summary.recipientType == "chat" || thread.summary.recipientType == "channel" {
            return true
        }
        let others = Set(thread.messages.filter { !$0.isFromUser }.map { $0.authorName.lowercased() })
        return others.count > 1
    }

    private var teamsConversationContent: some View {
        let turns = groupedTeamsTurns
        let multiSpeaker = isMultiSpeakerChat
        let radius = p.cardRadius

        return LazyVStack(alignment: .leading, spacing: 10) {
            if controller.isHydratingThread && thread.summary.source == .teams {
                HStack(spacing: 6) {
                    CopycatSpinner(size: 11)
                    Text("Loading earlier messages…")
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)
                }
                .padding(.bottom, 2)
            }
            if turns.isEmpty {
                Text("No messages loaded yet.")
                    .font(DreamFont.sans(13))
                    .foregroundStyle(p.faint)
            } else {
                ForEach(turns) { turn in
                    let tone: SubtleSpeakerTone? = (!turn.isFromUser && multiSpeaker)
                        ? subtleSpeakerTone(for: turn.authorName)
                        : nil

                    HStack(spacing: 0) {
                        if let tone {
                            Rectangle()
                                .fill(tone.stripe)
                                .frame(width: 2.5)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                AvatarCircle(
                                    name: turn.isFromUser ? controller.currentUserDisplayName : turn.authorName,
                                    isUser: turn.isFromUser,
                                    size: 22,
                                    tint: tone?.avatarTint
                                )
                                Text(turn.isFromUser ? "You" : turn.authorName)
                                    .font(DreamFont.sans(13, weight: .semibold))
                                    .foregroundStyle(tone?.name ?? p.text)
                                Text(RelativeTimeFormatter.shortAge(from: turn.messages.last?.timestamp ?? turn.timestamp))
                                    .font(DreamFont.sans(11))
                                    .monospacedDigit()
                                    .foregroundStyle(p.faint)
                                Spacer()
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(turn.messages) { msg in
                                    RichMessageBodyView(rawText: msg.body, fontSize: 13.5, lineSpacing: 4.8)
                                }
                            }
                            .padding(.leading, 30)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .background {
                        if turn.isFromUser {
                            p.appSurface
                        } else if let tone {
                            p.appRaised.overlay(tone.wash)
                        } else {
                            p.appRaised
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .strokeBorder(turn.isFromUser ? p.lineStrong.opacity(0.75) : p.lineSubtle, lineWidth: 1)
                    )
                    .padding(.leading, turn.isFromUser ? 24 : 0)
                    .padding(.trailing, turn.isFromUser ? 0 : (multiSpeaker ? 12 : 0))
                }
            }
        }
    }

    // MARK: - Real Orca Agent Content (`Chat | Diff | Terminal` + Decision Gates + Worktree Controls)

    private var orcaControlStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            // Row 1: Segmented `Chat | Diff | Terminal` + Orca board status pill (fits cleanly at 900px min-width!)
            HStack(spacing: 8) {
                HStack(spacing: 2) {
                    ForEach(WorkspaceController.AgentDetailTab.allCases) { tab in
                        let active = controller.activeAgentTab == tab
                        let fileCount = (tab == .diff) ? (controller.activeWorktreeDiff?.files.count ?? 0) : 0
                        Button {
                            withAnimation(DreamMotion.snappy) {
                                controller.selectAgentTab(tab)
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: tab == .chat ? "bubble.left" : (tab == .diff ? "doc.text.magnifyingglass" : "terminal"))
                                    .font(.system(size: 10))
                                Text(tab.label)
                                    .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                                if tab == .diff && fileCount > 0 {
                                    Text("\(fileCount)")
                                        .font(DreamFont.mono(10, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(active ? p.accentText : p.faint)
                                }
                            }
                            .foregroundStyle(active ? p.text : p.dim)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(active ? p.appRaised : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle(scale: 0.98))
                        .help(tab == .chat ? "Conversation" : (tab == .diff ? "Git Diff (D)" : "Terminal (T)"))
                    }
                }
                .padding(2)
                .background(p.wash)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Spacer(minLength: 6)

                if let worktreeId = thread.summary.orcaWorkspaceId, !worktreeId.isEmpty {
                    let currentStatus = OrcaWorkspaceStatus.from(raw: thread.summary.workspaceStatus) ?? .inProgress
                    Menu {
                        ForEach(OrcaWorkspaceStatus.allCases) { st in
                            Button {
                                Task {
                                    await controller.updateWorktreeStatus(
                                        threadId: thread.id,
                                        worktreeId: worktreeId,
                                        status: st
                                    )
                                }
                            } label: {
                                HStack {
                                    Text(st.label)
                                    if st == currentStatus {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(workspaceStatusColor(currentStatus))
                                .frame(width: 6, height: 6)
                            Text(currentStatus.label)
                                .font(DreamFont.sans(11.5, weight: .medium))
                                .foregroundStyle(p.text)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .semibold))
                                .foregroundStyle(p.faint)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .frame(height: 24)
                    .background(p.appSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                    .help("Update Orca worktree status")
                }
            }

            // Row 2: Elapsed duration + linked PR/Issue + editable Orca checkpoint comment
            HStack(spacing: 7) {
                if let duration = controller.elapsedDurationLabel(
                    since: thread.summary.stateStartedAt,
                    state: thread.summary.agentState
                ) {
                    HStack(spacing: 4) {
                        Image(systemName: "clock")
                            .font(.system(size: 9.5))
                        Text(duration)
                            .font(DreamFont.mono(10.5))
                            .monospacedDigit()
                    }
                    .foregroundStyle(thread.summary.agentState == .working ? p.accentText : p.faint)
                    .padding(.horizontal, 7)
                    .frame(height: 24)
                    .background(thread.summary.agentState == .working ? p.accentSoft : p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)
                }

                if let issueLabel = thread.summary.linkedIssueLabel, !issueLabel.isEmpty {
                    let issueURL = SafeURL.httpURL(from: thread.summary.linkedIssueUrl)
                    Button {
                        if let url = issueURL {
                            NSWorkspace.shared.open(url)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: issueLabel.hasPrefix("PR") ? "arrow.triangle.pull" : "link")
                                .font(.system(size: 9.5))
                            Text(issueLabel)
                                .font(DreamFont.mono(10.5, weight: .medium))
                        }
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .fixedSize(horizontal: true, vertical: false)
                    .disabled(issueURL == nil)
                }

                if let worktreeId = thread.summary.orcaWorkspaceId, !worktreeId.isEmpty {
                    if isEditingWorktreeComment {
                        HStack(spacing: 6) {
                            TextField("Checkpoint note in Orca…", text: $worktreeCommentDraft)
                                .textFieldStyle(.plain)
                                .font(DreamFont.sans(11.5))
                                .foregroundStyle(p.text)
                                .focused($worktreeCommentFocused)
                                .onSubmit {
                                    let note = worktreeCommentDraft
                                    isEditingWorktreeComment = false
                                    Task {
                                        await controller.updateWorktreeComment(
                                            threadId: thread.id,
                                            worktreeId: worktreeId,
                                            comment: note
                                        )
                                    }
                                }
                                .onExitCommand { isEditingWorktreeComment = false }
                            Button("Save") {
                                let note = worktreeCommentDraft
                                isEditingWorktreeComment = false
                                Task {
                                    await controller.updateWorktreeComment(
                                        threadId: thread.id,
                                        worktreeId: worktreeId,
                                        comment: note
                                    )
                                }
                            }
                            .font(DreamFont.sans(11, weight: .medium))
                            .foregroundStyle(p.accentText)
                            .buttonStyle(DreamPressButtonStyle())
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(p.appSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.accent.opacity(0.5), lineWidth: 1))
                    } else {
                        Button {
                            worktreeCommentDraft = thread.summary.worktreeComment ?? ""
                            isEditingWorktreeComment = true
                            DispatchQueue.main.async { worktreeCommentFocused = true }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "text.bubble")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(thread.summary.worktreeComment != nil ? p.dim : p.faint)
                                Text(thread.summary.worktreeComment ?? "Add checkpoint note…")
                                    .font(DreamFont.sans(11.5))
                                    .foregroundStyle(thread.summary.worktreeComment != nil ? p.dim : p.faint)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(p.appSurface.opacity(0.65))
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.lineSubtle, lineWidth: 1))
                        }
                        .buttonStyle(DreamPressButtonStyle(scale: 0.995))
                    }
                }
            }
        }
    }

    private func workspaceStatusColor(_ status: OrcaWorkspaceStatus) -> Color {
        switch status {
        case .todo: p.faint
        case .inProgress: p.accent
        case .inReview: Color(hex: 0x3B82F6)
        case .completed: p.success
        }
    }

    private var agentContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Pending Orca Orchestration Decision Gates (1-click Approve / Request Changes)
            let pendingGates = controller.pendingGates(for: thread)
            if !pendingGates.isEmpty {
                ForEach(pendingGates) { gate in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 7) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(p.accent)
                            Text("Decision Gate · \(gate.title)")
                                .font(DreamFont.sans(12.5, weight: .semibold))
                                .foregroundStyle(p.text)
                            Spacer()
                        }
                        Text(gate.prompt)
                            .font(DreamFont.sans(12.5))
                            .foregroundStyle(p.dim)
                            .lineSpacing(3)
                        HStack(spacing: 8) {
                            Button("Approve & Continue") {
                                Task { await controller.resolveOrcaDecisionGate(gateId: gate.id, resolution: "Approved — proceed.") }
                            }
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.primaryButtonFg)
                            .padding(.horizontal, 11)
                            .frame(height: 26)
                            .background(p.primaryButtonBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .buttonStyle(DreamPressButtonStyle())

                            Button("Hold / Request Changes") {
                                Task { await controller.resolveOrcaDecisionGate(gateId: gate.id, resolution: "Hold — wait for review before proceeding.") }
                            }
                            .font(DreamFont.sans(12))
                            .foregroundStyle(p.dim)
                            .padding(.horizontal, 10)
                            .frame(height: 26)
                            .background(p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .buttonStyle(DreamPressButtonStyle())
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.accentSoft.opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.accent.opacity(0.35), lineWidth: 1))
                }
            }

            switch controller.activeAgentTab {
            case .chat:
                agentChatTabView
            case .diff:
                agentDiffTabView
            case .terminal:
                agentTerminalTabView
            }
        }
    }

    private var agentChatTabView: some View {
        LazyVStack(alignment: .leading, spacing: 14) {
            if let tool = thread.summary.toolActivity, thread.summary.agentState == .working {
                HStack(spacing: 9) {
                    CopycatSpinner(size: 12)
                    Text(tool)
                        .font(DreamFont.mono(11.5))
                        .foregroundStyle(p.dim)
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))
            }

            if !thread.messages.isEmpty {
                ForEach(thread.messages) { msg in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            if msg.isFromUser {
                                AvatarCircle(name: controller.currentUserDisplayName, isUser: true, size: 20)
                            } else {
                                SourceTile(source: .orca, harness: msg.agentHarness ?? thread.summary.agentHarness, size: 20)
                            }
                            Text(msg.isFromUser ? "You" : msg.authorName)
                                .font(DreamFont.sans(13, weight: .semibold))
                                .foregroundStyle(p.text)
                            Text(RelativeTimeFormatter.shortAge(from: msg.timestamp))
                                .font(DreamFont.sans(11.5))
                                .monospacedDigit()
                                .foregroundStyle(p.faint)
                        }
                        RichMessageBodyView(rawText: msg.body, fontSize: 13.5, lineSpacing: 4.8)
                            .padding(.leading, 28)
                    }
                    .padding(.vertical, 5)
                }
            } else if thread.summary.orcaTerminalId == nil {
                Text("No transcript available for this idle Orca session.")
                    .font(DreamFont.sans(13))
                    .foregroundStyle(p.faint)
            }

            if thread.summary.orcaTerminalId != nil {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 8) {
                        Button {
                            withAnimation(DreamMotion.snappy) {
                                controller.showRawTerminal.toggle()
                            }
                            if controller.showRawTerminal {
                                Task { await controller.loadTerminalOutputIfNeeded(for: thread) }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .foregroundStyle(p.faint)
                                    .rotationEffect(.degrees(controller.showRawTerminal ? 90 : 0))
                                Text(thread.summary.agentState == .working ? "Live terminal output" : "Terminal output")
                                    .font(DreamFont.sans(12, weight: .medium))
                                    .foregroundStyle(p.dim)
                                if thread.summary.agentState == .working {
                                    Circle().fill(p.accent).frame(width: 5, height: 5)
                                }
                                if controller.isLoadingTerminal && thread.rawTerminalTail == nil {
                                    CopycatSpinner(size: 10)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DreamPressButtonStyle())

                        Spacer()

                        if controller.showRawTerminal {
                            Button("Refresh") {
                                Task { await controller.loadTerminalOutputIfNeeded(for: thread) }
                            }
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                            .buttonStyle(DreamPressButtonStyle())
                        }
                    }
                    .padding(.horizontal, 12)
                    .frame(height: 32)

                    if controller.showRawTerminal {
                        let content = thread.rawTerminalTail ?? (controller.isLoadingTerminal ? "Reading live terminal…" : "No recent output.")
                        Text(content)
                            .font(DreamFont.mono(11))
                            .lineSpacing(3.5)
                            .foregroundStyle(Color(hex: 0xEDEEF0))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(Color(hex: 0x15171B))
                    }
                }
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))
            }
        }
    }

    // MARK: - Native Orca Git Diff Review (`D` shortcut)

    private var agentDiffTabView: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                if let snap = controller.activeWorktreeDiff {
                    Text(snap.isClean ? "Working tree clean" : "\(snap.files.count) changed \(snap.files.count == 1 ? "file" : "files")")
                        .font(DreamFont.sans(12.5, weight: .semibold))
                        .foregroundStyle(p.text)
                    if snap.totalAdditions > 0 || snap.totalDeletions > 0 {
                        Text("+\(snap.totalAdditions)")
                            .font(DreamFont.mono(11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(p.success)
                        Text("-\(snap.totalDeletions)")
                            .font(DreamFont.mono(11, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(p.danger)
                    }
                } else {
                    Text("Worktree diff")
                        .font(DreamFont.sans(12.5, weight: .semibold))
                        .foregroundStyle(p.text)
                }

                Spacer()

                Button {
                    Task { await controller.refreshActiveWorktreeDiff(force: true) }
                } label: {
                    HStack(spacing: 4) {
                        if controller.isLoadingWorktreeDiff {
                            CopycatSpinner(size: 10)
                        } else {
                            Image(systemName: "arrow.clockwise").font(.system(size: 10.5))
                        }
                        Text("Refresh")
                            .font(DreamFont.sans(11.5))
                    }
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(DreamPressButtonStyle())

                if let wtId = thread.summary.orcaWorkspaceId, !wtId.isEmpty {
                    Button {
                        Task { await controller.openChangedDiffInOrca(worktreeId: wtId) }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.up.right.square").font(.system(size: 10.5))
                            Text("Open in Orca Diff")
                                .font(DreamFont.sans(11.5, weight: .medium))
                        }
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(p.accentSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
            }

            if controller.isLoadingWorktreeDiff && controller.activeWorktreeDiff == nil {
                HStack(spacing: 8) {
                    CopycatSpinner(size: 12)
                    Text("Inspecting local git worktree diff…")
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.dim)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let err = controller.activeWorktreeDiff?.errorMessage {
                Text(err)
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(p.faint)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.appSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let snap = controller.activeWorktreeDiff, snap.files.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("No uncommitted changes")
                        .font(DreamFont.sans(13, weight: .medium))
                        .foregroundStyle(p.text)
                    Text("This worktree has a clean working tree on \(snap.branch ?? "its current branch").")
                        .font(DreamFont.sans(12))
                        .foregroundStyle(p.faint)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.lineSubtle, lineWidth: 1))
            } else if let snap = controller.activeWorktreeDiff {
                // File list with 1-click Comment-to-Agent action
                VStack(spacing: 2) {
                    ForEach(snap.files) { file in
                        let selected = controller.selectedDiffFilePath == file.path
                        HStack(spacing: 8) {
                            Button {
                                controller.selectedDiffFilePath = file.path
                            } label: {
                                HStack(spacing: 8) {
                                    Text(file.statusCode)
                                        .font(DreamFont.mono(10, weight: .semibold))
                                        .foregroundStyle(diffStatusColor(file.statusCode))
                                        .frame(width: 18, height: 18)
                                        .background(diffStatusColor(file.statusCode).opacity(0.14))
                                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                    Text(file.path)
                                        .font(DreamFont.mono(11.5, weight: selected ? .semibold : .regular))
                                        .foregroundStyle(selected ? p.text : p.dim)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if file.additions > 0 {
                                        Text("+\(file.additions)")
                                            .font(DreamFont.mono(10.5))
                                            .monospacedDigit()
                                            .foregroundStyle(p.success)
                                    }
                                    if file.deletions > 0 {
                                        Text("-\(file.deletions)")
                                            .font(DreamFont.mono(10.5))
                                            .monospacedDigit()
                                            .foregroundStyle(p.danger)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                controller.commentOnChangedFile(file)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "text.bubble")
                                        .font(.system(size: 9.5))
                                    Text("Comment")
                                        .font(DreamFont.sans(11, weight: .medium))
                                }
                                .foregroundStyle(p.dim)
                                .padding(.horizontal, 7)
                                .frame(height: 22)
                                .background(p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                            }
                            .buttonStyle(DreamPressButtonStyle())
                            .help("Pre-fill agent composer with this file path")
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 30)
                        .background(selected ? p.rowSelected : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    }
                }
                .padding(6)
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1))

                // Unified diff hunk viewer for selected file
                if let activeFile = snap.files.first(where: { $0.path == controller.selectedDiffFilePath }) ?? snap.files.first {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text(activeFile.path)
                                .font(DreamFont.mono(11, weight: .medium))
                                .foregroundStyle(p.dim)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            Button("Comment on file →") {
                                controller.commentOnChangedFile(activeFile)
                            }
                            .font(DreamFont.sans(11, weight: .medium))
                            .foregroundStyle(p.accentText)
                            .buttonStyle(DreamPressButtonStyle())
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(p.appSurface)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                        LazyVStack(alignment: .leading, spacing: 0) {
                            let diffLines = activeFile.diffExcerpt.components(separatedBy: "\n")
                            ForEach(Array(diffLines.enumerated()), id: \.offset) { _, line in
                                Text(line.isEmpty ? " " : line)
                                    .font(DreamFont.mono(11))
                                    .foregroundStyle(diffLineForeground(line))
                                    .textSelection(.enabled)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 1.5)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(diffLineBackground(line))
                            }
                        }
                        .padding(.vertical, 6)
                        .background(p.appRaised)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                }
            }
        }
    }

    private func diffStatusColor(_ code: String) -> Color {
        switch code {
        case "A", "?": p.success
        case "D": p.danger
        case "R": p.infoText
        default: p.accentText
        }
    }

    private func diffLineForeground(_ line: String) -> Color {
        if line.hasPrefix("@@") { return p.accentText }
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return p.success }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return p.danger }
        return p.dim
    }

    private func diffLineBackground(_ line: String) -> Color {
        if line.hasPrefix("@@") { return p.accentSoft.opacity(0.45) }
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return p.success.opacity(p.isDark ? 0.14 : 0.09) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return p.danger.opacity(p.isDark ? 0.14 : 0.09) }
        return Color.clear
    }

    // MARK: - Full-Height Terminal Tab (`T` shortcut)

    private var agentTerminalTabView: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "terminal")
                        .font(.system(size: 11))
                        .foregroundStyle(p.dim)
                    Text(thread.summary.agentState == .working ? "Live terminal stream" : "Terminal buffer")
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.text)
                    if thread.summary.agentState == .working {
                        Circle().fill(p.accent).frame(width: 5.5, height: 5.5)
                    }
                }
                Spacer()
                Button(copiedTerminal ? "Copied" : "Copy") {
                    if let tail = thread.rawTerminalTail {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(tail, forType: .string)
                        copiedTerminal = true
                        Task {
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            copiedTerminal = false
                        }
                    }
                }
                .font(DreamFont.sans(11.5))
                .foregroundStyle(thread.rawTerminalTail == nil ? p.faint : p.dim)
                .buttonStyle(DreamPressButtonStyle())
                .disabled(thread.rawTerminalTail == nil)

                Button("Refresh") {
                    Task { await controller.loadTerminalOutputIfNeeded(for: thread) }
                }
                .font(DreamFont.sans(11.5, weight: .medium))
                .foregroundStyle(p.accentText)
                .buttonStyle(DreamPressButtonStyle())
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(p.appSurface)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

            let content = thread.rawTerminalTail ?? (controller.isLoadingTerminal ? "Reading live terminal…" : "No live terminal buffer available.")
            Text(content)
                .font(DreamFont.mono(11.5))
                .lineSpacing(3.8)
                .foregroundStyle(Color(hex: 0xEDEEF0))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, minHeight: 220, alignment: .topLeading)
                .padding(14)
                .background(Color(hex: 0x15171B))
        }
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }

}

/// Isolated child view for the bottom reply composer so per-keystroke edits to `draftText`/`agentReplyText`
/// never re-evaluate the message scroll view, Teams speaker grouping, or attributed prose blocks.
private struct ThreadReplyComposerSection: View {
    @Bindable var controller: WorkspaceController
    let thread: ThreadDetail
    @Environment(\.dream) private var p
    @FocusState private var composerFocused: Bool

    private var isAgentThread: Bool {
        thread.summary.source == .orca
    }

    private var isSendingThisThread: Bool {
        controller.isSending(threadId: thread.id)
    }

    var body: some View {
        let binding = isAgentThread ? $controller.agentReplyText : $controller.draftText
        let canSend = !binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSendingThisThread
        let placeholder: String = {
            if isAgentThread {
                if thread.summary.title.count > 24 {
                    return "Message \(thread.summary.agentHarness?.displayName ?? "agent") in Orca…"
                }
                return "Message \(thread.summary.title) in Orca…"
            }
            if !controller.m365Auth.signedIn {
                return "Connect Microsoft 365 in Connections to reply on \(thread.summary.source.displayName)…"
            }
            let target = thread.summary.channelOrWorkspace ?? thread.summary.senderName
            return "Reply to \(target)…"
        }()

        VStack(spacing: 6) {
            ForEach(controller.scheduledMessages(for: thread.id)) { message in
                ScheduledMessageBanner(controller: controller, message: message)
            }
            composerBox(binding: binding, canSend: canSend, placeholder: placeholder)
        }
        .onChange(of: controller.focusComposerToken) { _, _ in
            composerFocused = true
        }
        .onChange(of: composerFocused) { _, focused in
            controller.composerExpanded = focused
            if focused {
                Task { await controller.markShownThreadRead(thread.id) }
            }
        }
    }

    private func composerBox(binding: Binding<String>, canSend: Bool, placeholder: String) -> some View {
        VStack(spacing: 0) {
            // Quick prompt chips when an Orca agent is waiting/blocked (pre-fills composer, zero auto-send!)
            if isAgentThread && (thread.summary.agentState == .waiting || thread.summary.agentState == .blocked) && controller.agentReplyText.isEmpty {
                HStack(spacing: 6) {
                    ForEach(["Looks good, proceed", "Run tests & verify", "Summarize changes"], id: \.self) { chip in
                        Button(chip) {
                            controller.agentReplyText = chip
                            composerFocused = true
                        }
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 9)
                        .frame(height: 23)
                        .background(p.wash)
                        .clipShape(Capsule())
                        .buttonStyle(DreamPressButtonStyle())
                    }
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 5)
                .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }
            }

            if thread.summary.source == .outlook {
                HStack(spacing: 6) {
                    Image(systemName: controller.outlookReplyAll ? "arrowshape.turn.up.left.2" : "arrowshape.turn.up.left")
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.faint)
                    let recipientsNote: String = {
                        if !controller.outlookReplyAll {
                            return "Reply to \(thread.summary.senderName)"
                        }
                        let extras = [thread.summary.toRecipientsSummary, thread.summary.ccRecipientsSummary]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · CC: ")
                        return extras.isEmpty ? "Reply all to thread" : "Reply all: \(extras)"
                    }()
                    Text(recipientsNote)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.dim)
                        .lineLimit(1)
                    Spacer()
                    HStack(spacing: 2) {
                        replyModePill("Reply", active: !controller.outlookReplyAll) {
                            controller.outlookReplyAll = false
                        }
                        replyModePill("Reply all", active: controller.outlookReplyAll) {
                            controller.outlookReplyAll = true
                        }
                    }
                    .padding(2)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(p.lineSubtle).frame(height: 1)
                }
            }

            HStack(spacing: 10) {
                TextField(placeholder, text: binding, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(DreamFont.sans(13.5))
                    .foregroundStyle(p.text)
                    .lineLimit(1...5)
                    .focused($composerFocused)

                if !isAgentThread {
                    SendLaterButton(enabled: canSend && controller.m365Auth.signedIn) { controller.openSendLater() }
                }

                Button {
                    if isAgentThread {
                        Task { await controller.sendAgentReply(threadId: thread.id, text: controller.agentReplyText) }
                    } else {
                        Task { await controller.sendHumanReply() }
                    }
                } label: {
                    Text(isSendingThisThread ? "Sending…" : "Send ⌘↵")
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(canSend ? p.primaryButtonFg : p.faint)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(canSend ? p.primaryButtonBg : p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(DreamPressButtonStyle())
                .disabled(!canSend)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
        }
        .background(p.appSurface)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(composerFocused ? p.accent.opacity(0.55) : p.lineStrong, lineWidth: 1)
        )
    }

    private func replyModePill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DreamFont.sans(10.5, weight: active ? .medium : .regular))
                .foregroundStyle(active ? p.text : p.faint)
                .padding(.horizontal, 7)
                .frame(height: 19)
                .background(active ? p.appRaised : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.97))
    }
}

/// Opens a chat at its newest message and follows new ones, unless the user has scrolled up to read history.
private struct LatestMessageAnchor: ViewModifier {
    let enabled: Bool
    @State private var isAtLatest = true

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(enabled ? .bottom : .top, for: .initialOffset)
            .defaultScrollAnchor(enabled && isAtLatest ? .bottom : .top, for: .sizeChanges)
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY >= geometry.contentSize.height - 60
            } action: { _, atLatest in
                isAtLatest = atLatest
            }
    }
}
