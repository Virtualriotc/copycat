import SingleWorkspaceCore
import SwiftUI

/// Native Master-Detail Split View for dedicated Microsoft Teams (`⌘2`) and Microsoft Outlook (`⌘3`) views.
/// - Teams splits cleanly into **Direct Messages**, **Group Chats**, and **Subscribed Channels (`#`)**.
/// - Outlook shows sender, subject, preview, attachment paperclip, and snooze badges side-by-side with full reader.
/// - Single-layer elevation (zero border+shadow stacking), `ScrollViewReader` keyboard follow, and inline `/` filter.
struct ChannelSplitView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @FocusState private var railFilterFocused: Bool

    private var isTeams: Bool { controller.destination == .teams }
    private var channelSource: SourceKind { isTeams ? .teams : .outlook }

    var body: some View {
        HStack(spacing: 0) {
            leftListPane
                .frame(width: 318)
                .background(p.appSurface.opacity(p.isDark ? 0.55 : 0.68))
                .overlay(alignment: .trailing) {
                    Rectangle().fill(p.line).frame(width: 1)
                }

            rightDetailPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(p.appBg)
        }
        .onAppear {
            controller.ensureSplitSelection()
        }
        .onChange(of: controller.inlineFilterActive) { _, active in
            if active { DispatchQueue.main.async { railFilterFocused = true } }
        }
    }

    // MARK: - Left Conversation Rail

    private var leftListPane: some View {
        VStack(spacing: 0) {
            // Compact 48pt Rail Header
            HStack(spacing: 8) {
                SourceTile(source: channelSource, size: 19)
                Text(isTeams ? "Teams" : "Outlook")
                    .font(DreamFont.sans(15, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(p.text)

                if controller.rows.count > 0 {
                    Text("\(controller.rows.count)")
                        .font(DreamFont.sans(11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(p.wash)
                        .clipShape(Capsule())
                }

                Spacer()

                Button {
                    controller.toggleInlineFilter()
                } label: {
                    Image(systemName: "line.3.horizontal.decrease")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle((controller.inlineFilterActive || controller.unreadOnlyFilter) ? p.accent : p.faint)
                        .frame(width: 24, height: 24)
                        .background((controller.inlineFilterActive || controller.unreadOnlyFilter) ? p.accentSoft : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(DreamPressButtonStyle(scale: 0.94))
                .help("Filter (/)")

                Button {
                    Task { await controller.syncAllNow() }
                } label: {
                    Group {
                        if controller.isSyncing {
                            CopycatSpinner(size: 11)
                        } else {
                            Image(systemName: controller.syncHasProblem ? "exclamationmark.arrow.circlepath" : "arrow.clockwise")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(controller.syncHasProblem ? p.danger : p.faint)
                        }
                    }
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(DreamPressButtonStyle(scale: 0.94))
                .help(controller.syncStatusHelp)
            }
            .frame(height: 48)
            .padding(.horizontal, 14)

            // Non-truncating Compact Bucket Pills (fits 2-digit counts cleanly inside 318pt)
            HStack(spacing: 3) {
                compactBucketPill(.needsYou, label: "Reply", count: controller.bucketCount(.needsYou))
                compactBucketPill(.inProgress, label: "Waiting", count: controller.bucketCount(.inProgress))
                compactBucketPill(.closed, label: "Done", count: nil)
                compactBucketPill(.hidden, label: "Muted", count: controller.bucketCount(.hidden))
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 9)
            .overlay(alignment: .bottom) {
                Rectangle().fill(p.line).frame(height: 1)
            }

            if controller.inlineFilterActive {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.faint)
                    TextField("Filter…", text: $controller.inlineFilterQuery)
                        .textFieldStyle(.plain)
                        .font(DreamFont.sans(12))
                        .foregroundStyle(p.text)
                        .focused($railFilterFocused)
                        .onChange(of: controller.inlineFilterQuery) { _, _ in
                            controller.applyLocalFilter()
                            controller.ensureSplitSelection()
                        }
                    Button {
                        controller.unreadOnlyFilter.toggle()
                        controller.applyLocalFilter()
                        controller.ensureSplitSelection()
                    } label: {
                        Text("Unread")
                            .font(DreamFont.sans(10.5, weight: controller.unreadOnlyFilter ? .medium : .regular))
                            .foregroundStyle(controller.unreadOnlyFilter ? p.accentText : p.dim)
                            .padding(.horizontal, 6)
                            .frame(height: 19)
                            .background(controller.unreadOnlyFilter ? p.accentSoft : p.wash)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(DreamPressButtonStyle())

                    Button {
                        controller.toggleInlineFilter()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(p.faint)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .help("Clear filter (Esc)")
                }
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(p.appBg.opacity(0.6))
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
            }

            if !controller.m365Auth.signedIn {
                notConnectedRailBanner
            }

            if controller.rows.isEmpty {
                railEmptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if isTeams {
                                teamsGroupedList
                            } else {
                                ForEach(controller.rows) { row in
                                    splitCard(row: row)
                                        .id(row.id)
                                }
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                    }
                    .onChange(of: controller.openThreadId) { _, nextId in
                        if let nextId {
                            withAnimation(DreamMotion.micro) {
                                proxy.scrollTo(nextId, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var teamsGroupedList: some View {
        let dms = controller.rows.filter { $0.recipientType != "channel" && $0.channelOrWorkspace == nil }
        let groups = controller.rows.filter { $0.recipientType != "channel" && $0.channelOrWorkspace != nil }
        let channels = controller.rows.filter { $0.recipientType == "channel" }
        let sectionCount = [dms, groups, channels].filter { !$0.isEmpty }.count

        if sectionCount > 1 {
            if !dms.isEmpty {
                collapsibleRailSection(id: "teams-dm", title: "DIRECT MESSAGES", items: dms)
            }
            if !groups.isEmpty {
                collapsibleRailSection(id: "teams-grp", title: "GROUP CHATS", items: groups)
                    .padding(.top, dms.isEmpty ? 0 : 6)
            }
            if !channels.isEmpty {
                collapsibleRailSection(id: "teams-ch", title: "CHANNELS", items: channels)
                    .padding(.top, (dms.isEmpty && groups.isEmpty) ? 0 : 6)
            }
        } else {
            ForEach(controller.rows) { row in
                splitCard(row: row)
                    .id(row.id)
            }
        }
    }

    private func collapsibleRailSection(id: String, title: String, items: [InboxRowSummary]) -> some View {
        let collapsed = controller.collapsedInboxSections.contains(id)
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                withAnimation(DreamMotion.snappy) {
                    controller.toggleInboxSectionCollapsed(id)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 7.5, weight: .semibold))
                        .foregroundStyle(p.faint)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 9)
                    Text(title)
                        .font(DreamFont.mono(9.5, weight: .medium))
                        .tracking(0.8)
                        .foregroundStyle(p.faint)
                    Text("\(items.count)")
                        .font(DreamFont.mono(9.5))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.top, 4)
                .padding(.bottom, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(DreamPressButtonStyle())

            if !collapsed {
                ForEach(items) { row in
                    splitCard(row: row)
                        .id(row.id)
                }
            }
        }
    }

    private func compactBucketPill(_ bucket: InboxBucket, label: String, count: Int?) -> some View {
        let active = controller.activeBucket == bucket
        return Button {
            controller.selectBucket(bucket)
        } label: {
            HStack(spacing: 4) {
                Text(label)
                    .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? p.text : p.dim)
                    .lineLimit(1)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(DreamFont.sans(10.5, weight: active ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(active ? p.accentText : p.faint)
                }
            }
            .padding(.horizontal, 7.5)
            .frame(height: 24)
            .background(active ? p.appRaised : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(active ? p.line : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.97))
    }

    private func splitCard(row: InboxRowSummary) -> some View {
        ChannelSplitCard(
            row: row,
            isTeams: isTeams,
            isSelected: controller.openThreadId == row.id || (controller.openThreadId == nil && controller.selectedThreadId == row.id),
            folderTag: controller.folder(for: row.folderId),
            folders: controller.folders,
            outlookMailFolders: controller.outlookMailFolders,
            showHiddenReason: controller.activeBucket == .hidden,
            showFollowUpReminders: controller.followUpRemindersEnabled,
            onSelect: {
                controller.selectedThreadId = row.id
                Task { await controller.openThread(id: row.id) }
            },
            onQuickLabel: {
                controller.openQuickLabelPicker(for: row)
            },
            onSnooze: {
                controller.openSnoozePicker(for: row)
            },
            onToggleUnread: {
                Task { await controller.toggleUnread(threadId: row.id) }
            },
            onToggleStar: {
                Task { await controller.toggleStar(threadId: row.id) }
            },
            onAssignFolder: { folderId in
                Task { await controller.assignThread(row.id, toFolder: folderId) }
            },
            onStartNewFolder: {
                controller.startNewLabel()
            },
            onMarkDone: {
                Task { await controller.markDone(threadId: row.id) }
            },
            onArchiveOutlook: {
                Task { await controller.archiveOutlookEmail(threadId: row.id) }
            },
            onForwardOutlook: {
                controller.selectedThreadId = row.id
                controller.openForwardCompose()
            },
            onMoveOutlookFolder: { folder in
                Task { await controller.moveOutlookEmail(threadId: row.id, destinationId: folder.id, destinationLabel: folder.displayName) }
            },
            onDeleteOutlook: {
                Task { await controller.deleteOutlookEmail(threadId: row.id) }
            },
            onMute: {
                Task { await controller.snoozeLater(threadId: row.id) }
            },
            onPromote: {
                Task { await controller.promoteToNeedsYou(threadId: row.id) }
            }
        )
        .draggable(row.id)
    }

    private var notConnectedRailBanner: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(controller.m365Auth.configuredURL.isEmpty
                 ? "Connect your MCP server to sync \(isTeams ? "Teams" : "Outlook")."
                 : "Sign in with \(controller.m365Auth.serverName) to sync live \(isTeams ? "Teams chats & channels" : "Outlook mail").")
                .font(DreamFont.sans(12))
                .foregroundStyle(p.dim)
            Button {
                if controller.m365Auth.configuredURL.isEmpty {
                    controller.selectConnectionsView()
                } else {
                    Task { await controller.signInM365() }
                }
            } label: {
                Text(controller.isSigningInM365 ? "Waiting for sign-in…" : (controller.m365Auth.configuredURL.isEmpty ? "Open Connections" : "Sign in"))
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.primaryButtonFg)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(p.primaryButtonBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(DreamPressButtonStyle())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.appRaised)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(p.line, lineWidth: 1))
        .padding(10)
    }

    private var hasActiveSearchOrFilter: Bool {
        !controller.inlineFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.unreadOnlyFilter
    }

    private var railEmptyState: some View {
        VStack(spacing: 6) {
            Text(emptyHeading)
                .font(DreamFont.sans(13.5, weight: .medium))
                .foregroundStyle(p.text)
            Text(hasActiveSearchOrFilter
                 ? "Try another keyword or clear your filter."
                 : (isTeams
                    ? "Switch tabs above, subscribe to Channels in Connections, or press ⌘⇧R."
                    : "Switch tabs above or press ⌘⇧R to sync."))
                .font(DreamFont.sans(12))
                .foregroundStyle(p.faint)
                .multilineTextAlignment(.center)
            if hasActiveSearchOrFilter {
                Button("Clear filter") {
                    controller.inlineFilterQuery = ""
                    controller.unreadOnlyFilter = false
                    controller.inlineFilterActive = false
                    controller.applyLocalFilter()
                }
                .font(DreamFont.sans(11.5, weight: .medium))
                .foregroundStyle(p.dim)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(p.wash)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(DreamPressButtonStyle())
                .padding(.top, 4)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Right Reader & Composer Pane

    @ViewBuilder
    private var rightDetailPane: some View {
        if let thread = controller.activeThread, thread.summary.source == channelSource {
            ThreadDetailView(controller: controller, thread: thread, embeddedInSplit: true)
        } else {
            VStack(spacing: 12) {
                if controller.activeBucket == .needsYou && controller.rows.isEmpty && !hasActiveSearchOrFilter && controller.m365Auth.signedIn {
                    CopycatMark(size: 36)
                } else {
                    SourceTile(source: channelSource, size: 32)
                }
                Text(emptyHeading)
                    .font(DreamFont.sans(15.5, weight: .semibold))
                    .foregroundStyle(p.text)
                Text(controller.rows.isEmpty
                     ? emptyDetailBody
                     : "Select a conversation on the left or press J / K to browse.")
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(p.faint)
                if controller.rows.isEmpty {
                    HStack(spacing: 8) {
                        if hasActiveSearchOrFilter {
                            Button("Clear filter") {
                                controller.inlineFilterQuery = ""
                                controller.unreadOnlyFilter = false
                                controller.inlineFilterActive = false
                                controller.applyLocalFilter()
                            }
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.primaryButtonFg)
                            .padding(.horizontal, 12)
                            .frame(height: 27)
                            .background(p.primaryButtonBg)
                            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            .buttonStyle(DreamPressButtonStyle())
                        } else {
                            Button("New Message") { controller.openCompose() }
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.primaryButtonFg)
                                .padding(.horizontal, 12)
                                .frame(height: 27)
                                .background(p.primaryButtonBg)
                                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                .buttonStyle(DreamPressButtonStyle())
                                .help("New message (C / ⌘N)")
                            if isTeams {
                                Button("Manage Channels") {
                                    controller.selectConnectionsView()
                                }
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.dim)
                                .padding(.horizontal, 11)
                                .frame(height: 27)
                                .background(p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                .buttonStyle(DreamPressButtonStyle())
                            }
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var emptyHeading: String {
        if hasActiveSearchOrFilter {
            return "No matching conversations"
        }
        switch controller.activeBucket {
        case .needsYou: return isTeams ? "Teams is all clear" : "Outlook is all clear"
        case .inProgress: return "Nothing waiting on others"
        case .closed: return "No completed items"
        case .hidden: return "No muted items"
        }
    }

    private var emptyDetailBody: String {
        if hasActiveSearchOrFilter {
            return "No \(isTeams ? "Teams" : "Outlook") conversations match your current filter."
        }
        let name = isTeams ? "Teams" : "Outlook"
        switch controller.activeBucket {
        case .needsYou: return "Everything awaiting your reply in \(name) is clear."
        case .inProgress: return "Nothing waiting on others in \(name)."
        case .closed: return "No completed \(name) items yet."
        case .hidden: return "No muted \(name) items."
        }
    }
}

/// Rich 2-line (Teams) / 3-line (Outlook) split-pane conversation card with single-layer elevation & inline hover actions.
private struct ChannelSplitCard: View {
    let row: InboxRowSummary
    let isTeams: Bool
    let isSelected: Bool
    let folderTag: InboxFolder?
    let folders: [InboxFolder]
    let outlookMailFolders: [OutlookMailFolder]
    let showHiddenReason: Bool
    let showFollowUpReminders: Bool
    let onSelect: () -> Void
    let onQuickLabel: () -> Void
    let onSnooze: () -> Void
    let onToggleUnread: () -> Void
    let onToggleStar: () -> Void
    let onAssignFolder: (String?) -> Void
    let onStartNewFolder: () -> Void
    let onMarkDone: () -> Void
    let onArchiveOutlook: () -> Void
    let onForwardOutlook: () -> Void
    let onMoveOutlookFolder: (OutlookMailFolder) -> Void
    let onDeleteOutlook: () -> Void
    let onMute: () -> Void
    let onPromote: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    private var isChannel: Bool { isTeams && row.recipientType == "channel" }
    private var isGroupChat: Bool { isTeams && !isChannel && row.channelOrWorkspace != nil }

    private var primaryName: String {
        if isTeams, let ch = row.channelOrWorkspace, !ch.isEmpty {
            return ch
        }
        return row.senderName
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .topTrailing) {
                    if isChannel {
                        Image(systemName: "number")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(p.brandTeams)
                            .frame(width: 28, height: 28)
                            .background(p.brandTeams.opacity(p.isDark ? 0.20 : 0.11))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if isGroupChat {
                        Image(systemName: "person.2.fill")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(p.brandTeams)
                            .frame(width: 28, height: 28)
                            .background(p.brandTeams.opacity(p.isDark ? 0.18 : 0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        AvatarCircle(name: primaryName, isUser: false, size: 28)
                    }

                    if row.isUnread {
                        Circle()
                            .fill(p.accent)
                            .frame(width: 7, height: 7)
                            .overlay(Circle().strokeBorder(isSelected ? p.appRaised : p.appSurface, lineWidth: 1.5))
                            .offset(x: 2, y: -2)
                    }
                }
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 5) {
                        Text(primaryName)
                            .font(DreamFont.sans(13, weight: (row.isUnread || row.replyState == .needsYourReply) ? .semibold : .medium))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if row.hasAttachments && !hovered {
                            Image(systemName: "paperclip")
                                .font(.system(size: 9.5))
                                .foregroundStyle(p.faint)
                        }
                        if row.isStarred && !hovered {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9.5))
                                .foregroundStyle(Color(hex: 0xD99018))
                        }

                        Spacer(minLength: 4)

                        if hovered {
                            HStack(spacing: 3) {
                                miniIcon("tag", active: row.folderId != nil, help: "Label (F)", action: onQuickLabel)
                                miniIcon("clock", active: row.snoozeUntil != nil, help: "Snooze (H)", action: onSnooze)
                                if !isTeams {
                                    miniIcon("archivebox", active: false, help: "Archive in Outlook (⇧E)", action: onArchiveOutlook)
                                    miniIcon("trash", active: false, color: p.danger, help: "Delete in Outlook (⌘⌫)", action: onDeleteOutlook)
                                } else {
                                    miniIcon("checkmark", active: false, help: "Mark done (E)", action: onMarkDone)
                                }
                            }
                        } else {
                            Text(RelativeTimeFormatter.shortAge(from: row.updatedAt))
                                .font(DreamFont.sans(11))
                                .monospacedDigit()
                                .foregroundStyle(row.isUnread ? p.accentText : p.faint)
                        }
                    }

                    if isChannel, let team = row.projectName {
                        Text(team)
                            .font(DreamFont.sans(11))
                            .foregroundStyle(p.faint)
                            .lineLimit(1)
                    } else if !isTeams {
                        Text(row.title)
                            .font(DreamFont.sans(12.5, weight: row.isUnread ? .medium : .regular))
                            .foregroundStyle(row.isUnread ? p.text : p.dim)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        if row.replyState == .youReplied {
                            Image(systemName: "arrowshape.turn.up.left")
                                .font(.system(size: 9.5))
                                .foregroundStyle(p.faint)
                        }
                        Text(row.preview.isEmpty ? row.title : row.preview)
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                            .lineLimit(isTeams ? 2 : 1)
                            .truncationMode(.tail)
                    }

                    let hasSnooze = (row.snoozeUntil.map { $0 > Date() } ?? false)
                    let followUp = showFollowUpReminders ? FollowUp.label(for: row) : nil
                    if row.whyBadge == "Mentioned" || followUp != nil || folderTag != nil || hasSnooze || row.linkedThreadId != nil || (showHiddenReason && row.hiddenReason != nil) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                if let followUp {
                                    Text(followUp)
                                        .font(DreamFont.sans(10, weight: .medium))
                                        .foregroundStyle(p.accentText)
                                        .padding(.horizontal, 6)
                                        .frame(height: 17)
                                        .background(p.accentSoft)
                                        .clipShape(Capsule())
                                }
                                if row.whyBadge == "Mentioned" {
                                    Text("Mentioned")
                                        .font(DreamFont.sans(10, weight: .medium))
                                        .foregroundStyle(p.accentText)
                                        .padding(.horizontal, 6)
                                        .frame(height: 17)
                                        .background(p.accentSoft)
                                        .clipShape(Capsule())
                                }
                                if let snooze = row.snoozeUntil, snooze > Date() {
                                    HStack(spacing: 3) {
                                        Image(systemName: "clock").font(.system(size: 8.5))
                                        Text(SnoozePreset.shortWakeLabel(for: snooze)).font(DreamFont.sans(10, weight: .medium))
                                    }
                                    .foregroundStyle(p.accentText)
                                    .padding(.horizontal, 6)
                                    .frame(height: 17)
                                    .background(p.accentSoft)
                                    .clipShape(Capsule())
                                }
                                if row.linkedThreadId != nil {
                                    HStack(spacing: 3) {
                                        Image(systemName: "arrow.triangle.branch").font(.system(size: 8.5))
                                        Text("Agent").font(DreamFont.sans(10, weight: .medium))
                                    }
                                    .foregroundStyle(p.accentText)
                                    .padding(.horizontal, 6)
                                    .frame(height: 17)
                                    .background(p.accentSoft)
                                    .clipShape(Capsule())
                                }
                                if let folderTag {
                                    HStack(spacing: 4) {
                                        Circle().fill(folderTag.swatchColor(in: p)).frame(width: 5, height: 5)
                                        Text(folderTag.name)
                                            .font(DreamFont.sans(10))
                                            .foregroundStyle(p.dim)
                                    }
                                    .padding(.horizontal, 6)
                                    .frame(height: 17)
                                    .background(p.wash)
                                    .clipShape(Capsule())
                                }
                                if showHiddenReason, let reason = row.hiddenReason {
                                    Text(reason)
                                        .font(DreamFont.sans(10))
                                        .foregroundStyle(p.faint)
                                        .padding(.horizontal, 6)
                                        .frame(height: 17)
                                        .background(p.wash)
                                        .clipShape(Capsule())
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, p.fluid.density == .compact ? 6 : (p.fluid.density == .comfortable ? 12 : 9))
            .background(
                RoundedRectangle(cornerRadius: p.cardRadius, style: .continuous)
                    .fill(isSelected ? p.appRaised : (hovered ? p.rowHover : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: p.cardRadius, style: .continuous)
                    .strokeBorder(isSelected ? p.lineStrong : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.99))
        .onHover { hovered = $0 }
        .contextMenu {
            if showHiddenReason {
                Button("Move to Needs reply", action: onPromote)
                Divider()
            }
            Button("Quick label… (F)", action: onQuickLabel)
            Button("Snooze until… (H)", action: onSnooze)
            Button(row.isUnread ? "Mark as read (U)" : "Mark as unread (U)", action: onToggleUnread)
            Button(row.isStarred ? "Unstar (S)" : "Star (S)", action: onToggleStar)
            Menu("Move to label") {
                ForEach(folders) { folder in
                    Button {
                        onAssignFolder(folder.id)
                    } label: {
                        if row.folderId == folder.id {
                            Label(folder.name, systemImage: "checkmark")
                        } else {
                            Text(folder.name)
                        }
                    }
                }
                if row.folderId != nil {
                    Divider()
                    Button("Remove label") { onAssignFolder(nil) }
                }
                Divider()
                Button("+ New label…", action: onStartNewFolder)
            }
            Divider()
            Button("Mark done (E)", action: onMarkDone)
            if !isTeams {
                Button("Forward email… (⌘⇧F)", action: onForwardOutlook)
                Button("Archive in Outlook (⇧E)", action: onArchiveOutlook)
                let moveFolders = outlookMailFolders.filter { $0.displayName.caseInsensitiveCompare("Archive") != .orderedSame }
                if !moveFolders.isEmpty {
                    Menu("Move to Outlook folder") {
                        ForEach(moveFolders) { folder in
                            Button(folder.displayName) { onMoveOutlookFolder(folder) }
                        }
                    }
                }
                Button("Delete in Outlook (⌘⌫)", role: .destructive, action: onDeleteOutlook)
            }
            Button("Mute (L)", action: onMute)
        }
    }

    private func miniIcon(_ symbol: String, active: Bool, color: Color? = nil, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(active ? (color ?? p.accent) : (color ?? p.dim))
                .frame(width: 20, height: 20)
                .background(p.appRaised)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(p.line, lineWidth: 1))
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.92))
        .help(help)
    }
}
