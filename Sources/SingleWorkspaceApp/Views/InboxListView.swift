import SingleWorkspaceCore
import SwiftUI

/// Structured workspace inbox supporting:
/// - **All Inbox** (defaults to clean collapsible sections **By Source**: Teams · Outlook · Agents, or toggle to **Timeline**)
/// - **Dedicated Teams** (cleanly separated into **Direct Messages** & **Group Chats**)
/// - **Dedicated Outlook** (pure email view with real sender names & automated CI/newsletter muting)
/// - **Custom Labels / Folders & Starred** (Gmail-speed inline hover tag/star/done/mute + drag-and-drop)
struct InboxListView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @FocusState private var filterFocused: Bool

    private var isViewingCustomCollection: Bool {
        controller.destination == .inbox && (controller.starredOnlyFilter || controller.activeFolder != nil)
    }

    private var isAllInboxRoot: Bool {
        controller.destination == .inbox && !isViewingCustomCollection
    }

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            tabAndFilterBar
            if controller.inlineFilterActive {
                inlineFilterBar
            }
            if !controller.m365Auth.signedIn && (controller.destination == .teams || controller.destination == .outlook || isAllInboxRoot) {
                m365ConnectBanner
            }
            if isAllInboxRoot, let catchUp = controller.currentCatchUp {
                CatchUpPanel(controller: controller, catchUp: catchUp)
            }
            rowsContent
        }
        .background(p.appBg)
        .onChange(of: controller.inlineFilterActive) { _, active in
            if active {
                DispatchQueue.main.async { filterFocused = true }
            }
        }
    }

    // MARK: - Top Header

    private var topHeader: some View {
        HStack(spacing: 10) {
            headerIdentity

            Spacer()

            if isViewingCustomCollection {
                Button("All Inbox") {
                    controller.selectInboxRoot()
                }
                .font(DreamFont.sans(12))
                .foregroundStyle(p.dim)
                .padding(.horizontal, 9)
                .frame(height: 25)
                .background(p.wash)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(.plain)
            } else if isAllInboxRoot {
                groupingModeToggle
            }

            if controller.hasPersonalConnector && isAllInboxRoot {
                scopeToggle
            }

            Button {
                controller.toggleInlineFilter()
            } label: {
                Image(systemName: "line.3.horizontal.decrease")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle((controller.inlineFilterActive || controller.unreadOnlyFilter) ? p.accent : p.faint)
                    .frame(width: 28, height: 28)
                    .background((controller.inlineFilterActive || controller.unreadOnlyFilter) ? p.accentSoft : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(DreamPressButtonStyle(scale: 0.94))
            .help("Filter list (/)")

            Button {
                Task { await controller.syncAllNow() }
            } label: {
                Group {
                    if controller.isSyncing {
                        CopycatSpinner(size: 12)
                    } else {
                        Image(systemName: controller.syncHasProblem ? "exclamationmark.arrow.circlepath" : "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(controller.syncHasProblem ? p.danger : p.faint)
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(DreamPressButtonStyle(scale: 0.94))
            .help(controller.syncStatusHelp)
        }
        .frame(height: 52)
        .padding(.horizontal, 20)
    }

    @ViewBuilder
    private var headerIdentity: some View {
        if let folder = controller.activeFolder, controller.destination == .inbox {
            Image(systemName: "folder.fill")
                .font(.system(size: 14))
                .foregroundStyle(folder.swatchColor(in: p))
            Text(folder.name)
                .font(DreamFont.sans(16, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(p.text)
            Text("\(controller.rows.count)")
                .font(DreamFont.sans(12))
                .monospacedDigit()
                .foregroundStyle(p.faint)
        } else if controller.starredOnlyFilter && controller.destination == .inbox {
            Image(systemName: "star.fill")
                .font(.system(size: 13.5))
                .foregroundStyle(Color(hex: 0xD99018))
            Text("Starred")
                .font(DreamFont.sans(16, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(p.text)
            Text("\(controller.rows.count)")
                .font(DreamFont.sans(12))
                .monospacedDigit()
                .foregroundStyle(p.faint)
        } else if controller.destination == .teams {
            SourceTile(source: .teams, size: 18)
            Text("Microsoft Teams")
                .font(DreamFont.sans(16, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(p.text)
        } else if controller.destination == .outlook {
            SourceTile(source: .outlook, size: 18)
            Text("Microsoft Outlook")
                .font(DreamFont.sans(16, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(p.text)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("All Inbox")
                    .font(DreamFont.sans(16, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(p.text)

                let tCount = controller.countForSource(.teams)
                let oCount = controller.countForSource(.outlook)
                let aCount = controller.countForSource(.orca)
                let summaryParts: [String] = [
                    tCount > 0 ? "\(tCount) Teams" : nil,
                    oCount > 0 ? "\(oCount) Outlook" : nil,
                    aCount > 0 ? (aCount == 1 ? "1 Agent" : "\(aCount) Agents") : nil
                ].compactMap { $0 }
                if !summaryParts.isEmpty {
                    Text(summaryParts.joined(separator: " · "))
                        .font(DreamFont.sans(12))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                }
            }
        }
    }

    private var inlineFilterBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11.5))
                .foregroundStyle(p.faint)
            TextField("Filter by sender, subject, channel, or project…", text: $controller.inlineFilterQuery)
                .textFieldStyle(.plain)
                .font(DreamFont.sans(12.5))
                .foregroundStyle(p.text)
                .focused($filterFocused)
                .onChange(of: controller.inlineFilterQuery) { _, _ in
                    controller.applyLocalFilter()
                }

            Button {
                controller.unreadOnlyFilter.toggle()
                controller.applyLocalFilter()
            } label: {
                Text("Unread")
                    .font(DreamFont.sans(11.5, weight: controller.unreadOnlyFilter ? .medium : .regular))
                    .foregroundStyle(controller.unreadOnlyFilter ? p.accentText : p.dim)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(controller.unreadOnlyFilter ? p.accentSoft : p.wash)
                    .clipShape(Capsule())
            }
            .buttonStyle(DreamPressButtonStyle())

            Button {
                controller.toggleInlineFilter()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(p.faint)
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(DreamPressButtonStyle())
            .help("Clear filter (Esc)")
        }
        .padding(.horizontal, 20)
        .frame(height: 36)
        .background(p.appSurface.opacity(0.65))
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
    }

    private var groupingModeToggle: some View {
        HStack(spacing: 2) {
            ForEach(InboxGroupingMode.allCases, id: \.self) { mode in
                let active = controller.inboxGroupingMode == mode
                Button {
                    withAnimation(DreamMotion.snappy) {
                        controller.inboxGroupingMode = mode
                    }
                } label: {
                    Text(mode.label)
                        .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? p.text : p.dim)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(active ? p.appRaised : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(p.wash)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private var m365ConnectBanner: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(p.accent)
                .frame(width: 6, height: 6)
            Text(controller.m365Auth.configuredURL.isEmpty
                 ? "Connect your Teams & Outlook MCP server to load live chats and mail."
                 : "Sign in with \(controller.m365Auth.serverName) to load live Teams chats and Outlook mail.")
                .font(DreamFont.sans(12.5))
                .foregroundStyle(p.dim)
                .lineLimit(1)
            Spacer()
            Button {
                if controller.m365Auth.configuredURL.isEmpty {
                    controller.selectConnectionsView()
                } else {
                    Task { await controller.signInM365() }
                }
            } label: {
                Text(controller.isSigningInM365
                     ? "Waiting for sign-in…"
                     : (controller.m365Auth.configuredURL.isEmpty ? "Connect" : "Sign in with \(controller.m365Auth.serverName)"))
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.primaryButtonFg)
                    .padding(.horizontal, 11)
                    .frame(height: 25)
                    .background(p.primaryButtonBg)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 20)
        .frame(height: 40)
        .background(p.appSurface)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.line).frame(height: 1)
        }
    }

    private var scopeToggle: some View {
        HStack(spacing: 2) {
            scopePill(label: "All", scope: nil)
            scopePill(label: "Work", scope: .work)
            scopePill(label: "Personal", scope: .personal)
        }
        .padding(2)
        .background(p.wash)
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func scopePill(label: String, scope: ConnectorScope?) -> some View {
        let active = controller.activeScopeFilter == scope
        return Button {
            controller.activeScopeFilter = scope
            controller.applyLocalFilter()
        } label: {
            Text(label)
                .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                .foregroundStyle(active ? p.text : p.dim)
                .padding(.horizontal, 8)
                .frame(height: 21)
                .background(active ? p.appRaised : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Bucket Tabs & Source Chips

    private var tabAndFilterBar: some View {
        HStack(spacing: 0) {
            if isViewingCustomCollection {
                Text(controller.starredOnlyFilter ? "All starred conversations across Teams, Outlook & Agents" : "All conversations tagged with this label")
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(p.faint)
                    .lineLimit(1)
            } else {
                HStack(spacing: 20) {
                    bucketTab(.needsYou, count: controller.bucketCount(.needsYou))
                    bucketTab(.inProgress, count: controller.bucketCount(.inProgress))
                    bucketTab(.closed, count: nil)
                    bucketTab(.hidden, count: controller.bucketCount(.hidden))
                }
            }

            Spacer(minLength: 14)

            if controller.destination == .inbox {
                HStack(spacing: 4) {
                    sourceChip(label: "All", source: nil, count: nil)
                    sourceChip(label: nil, source: .teams, count: isViewingCustomCollection ? nil : controller.countForSource(.teams))
                    sourceChip(label: nil, source: .outlook, count: isViewingCustomCollection ? nil : controller.countForSource(.outlook))
                    sourceChip(label: nil, source: .orca, count: isViewingCustomCollection ? nil : controller.countForSource(.orca))
                    if controller.connectors.first(where: { $0.source == .whatsapp })?.enabled == true {
                        sourceChip(label: nil, source: .whatsapp, count: isViewingCustomCollection ? nil : controller.countForSource(.whatsapp))
                    }
                    if controller.connectors.first(where: { $0.source == .gmail })?.enabled == true {
                        sourceChip(label: nil, source: .gmail, count: isViewingCustomCollection ? nil : controller.countForSource(.gmail))
                    }
                }
            }
        }
        .frame(height: 38)
        .padding(.horizontal, 2)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.line).frame(height: 1)
        }
        .padding(.horizontal, 18)
    }

    private func bucketTab(_ bucket: InboxBucket, count: Int?) -> some View {
        let active = controller.activeBucket == bucket
        return Button {
            controller.activeBucket = bucket
            controller.selectedRowIndex = 0
            controller.applyLocalFilter()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(bucket.label)
                    .font(DreamFont.sans(13, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? p.text : p.dim)
                if let count, count > 0 {
                    Text("\(count)")
                        .font(DreamFont.sans(11))
                        .monospacedDigit()
                        .foregroundStyle(active ? p.dim : p.faint)
                }
            }
            .frame(height: 38)
            .overlay(alignment: .bottom) {
                if active {
                    Rectangle()
                        .fill(p.isDark ? p.accent : p.text)
                        .frame(height: 1.5)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func sourceChip(label: String?, source: SourceKind?, count: Int?) -> some View {
        let active = controller.activeSourceFilter == source
        return Button {
            controller.activeSourceFilter = source
            controller.selectedRowIndex = 0
            controller.applyLocalFilter()
        } label: {
            HStack(spacing: 4) {
                if let source {
                    SourceTile(source: source, harness: source == .orca ? .antigravity : nil, size: 14)
                }
                if let label {
                    Text(label)
                        .font(DreamFont.sans(12, weight: active ? .medium : .regular))
                        .foregroundStyle(active ? p.text : p.dim)
                }
                if let count, count > 0 {
                    Text("\(count)")
                        .font(DreamFont.sans(11))
                        .monospacedDigit()
                        .foregroundStyle(active ? p.text : p.faint)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(active ? p.washStrong : Color.clear)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(source?.fullConnectorName ?? "All sources")
    }

    // MARK: - Structured Rows Content

    private struct RowSection: Identifiable {
        let id: String
        let title: String
        let source: SourceKind?
        let items: [(index: Int, row: InboxRowSummary)]
    }

    private var structuredSections: [RowSection]? {
        let indexed = Array(controller.rows.enumerated()).map { (index: $0.offset, row: $0.element) }
        guard !indexed.isEmpty else { return nil }

        // 1. All Inbox in `By Source` mode -> Teams, Outlook, Agents cleanly separated!
        if isAllInboxRoot && controller.inboxGroupingMode == .bySource && controller.activeSourceFilter == nil {
            let order: [(SourceKind, String)] = [
                (.teams, "Microsoft Teams"),
                (.outlook, "Microsoft Outlook"),
                (.orca, "Orca Agents"),
                (.whatsapp, "Personal WhatsApp"),
                (.gmail, "Personal Gmail")
            ]
            let built: [RowSection] = order.compactMap { src, title in
                let matches = indexed.filter { $0.row.source == src }
                guard !matches.isEmpty else { return nil }
                return RowSection(id: "src-\(src.rawValue)", title: title, source: src, items: matches)
            }
            return built.count > 1 ? built : nil
        }

        // 2. Dedicated Teams view -> Direct Messages vs Group Chats
        if controller.destination == .teams {
            let dms = indexed.filter { $0.row.channelOrWorkspace == nil }
            let groups = indexed.filter { $0.row.channelOrWorkspace != nil }
            var sections: [RowSection] = []
            if !dms.isEmpty { sections.append(RowSection(id: "teams-dm", title: "Direct Messages", source: .teams, items: dms)) }
            if !groups.isEmpty { sections.append(RowSection(id: "teams-grp", title: "Group Chats", source: .teams, items: groups)) }
            return sections.count > 1 ? sections : nil
        }

        return nil
    }

    private var rowsContent: some View {
        Group {
            if controller.rows.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if let sections = structuredSections {
                                ForEach(sections) { section in
                                    sectionHeader(section)
                                    if !controller.collapsedInboxSections.contains(section.id) {
                                        ForEach(section.items, id: \.row.id) { item in
                                            rowItemView(row: item.row)
                                                .id(item.row.id)
                                        }
                                    }
                                }
                            } else {
                                ForEach(controller.rows) { row in
                                    rowItemView(row: row)
                                        .id(row.id)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 4)
                        .padding(.bottom, 24)
                    }
                    .onChange(of: controller.selectedThreadId) { _, nextId in
                        if let nextId {
                            withAnimation(DreamMotion.micro) {
                                proxy.scrollTo(nextId, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sectionHeader(_ section: RowSection) -> some View {
        let collapsed = controller.collapsedInboxSections.contains(section.id)
        return HStack(spacing: 7) {
            Button {
                withAnimation(DreamMotion.snappy) {
                    controller.toggleInboxSectionCollapsed(section.id)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(p.faint)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 10)
                    if let src = section.source {
                        SourceTile(source: src, harness: src == .orca ? .antigravity : nil, size: 15)
                    }
                    Text(section.title)
                        .font(DreamFont.sans(12, weight: .semibold))
                        .foregroundStyle(p.dim)
                    Text("\(section.items.count)")
                        .font(DreamFont.sans(10.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                        .padding(.horizontal, 6)
                        .frame(height: 17)
                        .background(p.wash)
                        .clipShape(Capsule())
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            if let src = section.source, src == .teams || src == .outlook || src == .orca {
                Button {
                    switch src {
                    case .teams: controller.selectTeamsView()
                    case .outlook: controller.selectOutlookView()
                    case .orca:
                        controller.selectAgentsView()
                    default: break
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Open")
                            .font(DreamFont.sans(11))
                        Image(systemName: "arrow.right")
                            .font(.system(size: 9))
                    }
                    .foregroundStyle(p.faint)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .padding(.bottom, 6)
    }

    private func rowItemView(row: InboxRowSummary) -> some View {
        InboxRowView(
            row: row,
            folderTag: isViewingCustomCollection ? nil : controller.folder(for: row.folderId),
            folders: controller.folders,
            outlookMailFolders: controller.outlookMailFolders,
            isSelected: controller.selectedThreadId == row.id,
            showHiddenReason: !isViewingCustomCollection && controller.activeBucket == .hidden,
            showFollowUpReminders: controller.followUpRemindersEnabled,
            rowHeight: controller.fluidUI.density.inboxRowHeight,
            onOpen: {
                controller.selectedThreadId = row.id
                if row.source == .orca {
                    controller.jumpToThread(id: row.id)
                } else {
                    Task { await controller.openThread(id: row.id) }
                }
            },
            onPromote: {
                Task { await controller.promoteToNeedsYou(threadId: row.id) }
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
            }
        )
        .draggable(row.id)
    }

    private var hasActiveSearchOrFilter: Bool {
        !controller.inlineFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || controller.unreadOnlyFilter
    }

    private var emptyState: some View {
        let isInboxZero = isAllInboxRoot
            && controller.activeBucket == .needsYou
            && !hasActiveSearchOrFilter
            && controller.activeSourceFilter == nil
            && controller.activeScopeFilter == nil
            && controller.m365Auth.signedIn
        return VStack(spacing: 12) {
            if isInboxZero {
                CopycatMark(size: 40)
                Text("Inbox Zero")
                    .font(DreamFont.sans(18, weight: .semibold))
                    .tracking(-0.3)
                    .foregroundStyle(p.text)
                Text(controller.clearedTodayCount > 0
                     ? "All clear — \(controller.clearedTodayCount) handled today."
                     : "Everything awaiting your reply across Teams, Outlook & Agents is clear.")
                    .font(DreamFont.sans(13))
                    .foregroundStyle(p.dim)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)

                HStack(spacing: 8) {
                    if controller.waitingCount > 0 {
                        Button("Waiting (\(controller.waitingCount))") {
                            controller.selectBucket(.inProgress)
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.text)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                    }
                    if controller.activeOrcaAttentionCount > 0 {
                        Button("Agents (\(controller.activeOrcaAttentionCount))") {
                            controller.selectAgentsView()
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.text)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                    }
                    Button("New Message") {
                        controller.openCompose()
                    }
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.primaryButtonFg)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(p.primaryButtonBg)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .buttonStyle(DreamPressButtonStyle())
                    .help("New message (C / ⌘N)")
                }
                .padding(.top, 4)
            } else {
                Text(emptyTitle)
                    .font(DreamFont.sans(16, weight: .medium))
                    .foregroundStyle(p.text)
                Text(emptySubtitle)
                    .font(DreamFont.sans(13))
                    .foregroundStyle(p.faint)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
                if hasActiveSearchOrFilter {
                    Button("Clear filter") {
                        controller.inlineFilterQuery = ""
                        controller.unreadOnlyFilter = false
                        controller.inlineFilterActive = false
                        controller.applyLocalFilter()
                    }
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 12)
                    .frame(height: 27)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .buttonStyle(DreamPressButtonStyle())
                    .padding(.top, 2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTitle: String {
        if hasActiveSearchOrFilter {
            return "No matching conversations"
        }
        if let folder = controller.activeFolder, controller.destination == .inbox {
            return "No conversations labeled \"\(folder.name)\""
        }
        if controller.starredOnlyFilter && controller.destination == .inbox {
            return "No starred conversations"
        }
        let prefix = controller.destination == .teams ? "Teams: " : (controller.destination == .outlook ? "Outlook: " : "")
        switch controller.activeBucket {
        case .needsYou: return "\(prefix)Nothing waiting for your reply"
        case .inProgress: return "\(prefix)Nothing waiting on others"
        case .closed: return "\(prefix)No completed items"
        case .hidden: return "\(prefix)No muted notifications"
        }
    }

    private var emptySubtitle: String {
        if hasActiveSearchOrFilter {
            return "Try a different keyword or clear the active filter."
        }
        if controller.activeFolder != nil && controller.destination == .inbox {
            return "Press F on any row, hover and click the tag icon, or drag any conversation onto this label on the left."
        }
        if controller.starredOnlyFilter && controller.destination == .inbox {
            return "Press S on any conversation or click the star icon to pin important threads here."
        }
        if !controller.m365Auth.signedIn {
            if !controller.m365Auth.configuredURL.isEmpty {
                return "Sign in with \(controller.m365Auth.serverName) above to sync Teams & Outlook, or press ⌘4 to view your Orca agents."
            }
            return "Connect your Teams & Outlook MCP server above, or press ⌘4 to view your Orca agents."
        }
        return "Press ⌘K to search any conversation or agent across your workspace."
    }
}

/// Calm 42pt row with clear reply state, subtle label pill, drag-to-folder, and Gmail-speed hover actions (Label F · Star S · Done E · Mute L).
private struct InboxRowView: View {
    let row: InboxRowSummary
    let folderTag: InboxFolder?
    let folders: [InboxFolder]
    let outlookMailFolders: [OutlookMailFolder]
    let isSelected: Bool
    let showHiddenReason: Bool
    let showFollowUpReminders: Bool
    let rowHeight: CGFloat
    let onOpen: () -> Void
    let onPromote: () -> Void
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

    @Environment(\.dream) private var p
    @State private var hovered = false

    private var isNeedsReply: Bool {
        row.replyState == .needsYourReply && row.bucket == .needsYou
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                // Column 1: Single clean leading state dot/glyph + 20x20 source tile (no double orange dots!)
                HStack(spacing: 7) {
                    if row.source == .orca, let state = row.agentState {
                        StatusGlyph(state: state, size: 7.5)
                    } else {
                        Circle()
                            .fill(row.isUnread ? p.accent : Color.clear)
                            .frame(width: 5.5, height: 5.5)
                    }
                    SourceTile(source: row.source, harness: row.agentHarness, size: 20)
                }
                .frame(width: 35, alignment: .leading)

                // Column 2: Clean single primary sender/group/project label (172pt fixed track)
                let col2Label: String = {
                    if row.source == .orca {
                        return row.projectName ?? row.senderName
                    }
                    if let ch = row.channelOrWorkspace, !ch.isEmpty {
                        return ch
                    }
                    return row.senderName
                }()

                Text(col2Label)
                    .font(DreamFont.sans(13, weight: (row.isUnread || isNeedsReply) ? .medium : .regular))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(width: 172, alignment: .leading)

                // Column 3: Subject + inline single-line preview (zero duplication)
                Group {
                    if showHiddenReason, let reason = row.hiddenReason {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(row.title)
                                .font(DreamFont.sans(13))
                                .foregroundStyle(p.dim)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Text(reason)
                                .font(DreamFont.sans(11))
                                .foregroundStyle(p.faint)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(p.wash)
                                .clipShape(Capsule())
                                .fixedSize()
                        }
                    } else {
                        HStack(spacing: 6) {
                            if row.replyState == .youReplied {
                                Image(systemName: "arrowshape.turn.up.left")
                                    .font(.system(size: 10))
                                    .foregroundStyle(p.faint)
                            }
                            let displayTitle: String = {
                                let dupPrefix = "\(col2Label) · "
                                if row.title.hasPrefix(dupPrefix) {
                                    return String(row.title.dropFirst(dupPrefix.count))
                                }
                                return row.title
                            }()
                            let titlePrefix = displayTitle.trimmingCharacters(in: CharacterSet(charactersIn: "…"))
                            let titleDuplicatesCol2 = displayTitle.caseInsensitiveCompare(col2Label) == .orderedSame
                            let previewDuplicatesTitle = !titlePrefix.isEmpty && row.preview.hasPrefix(titlePrefix)
                            if previewDuplicatesTitle || titleDuplicatesCol2 || displayTitle.isEmpty {
                                Text(row.preview)
                                    .font(DreamFont.sans(13, weight: row.isUnread ? .medium : .regular))
                                    .foregroundColor(row.replyState == .youReplied ? p.dim : p.text)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            } else {
                                (
                                    Text(displayTitle)
                                        .font(DreamFont.sans(13, weight: row.isUnread ? .medium : .regular))
                                        .foregroundColor(row.replyState == .youReplied ? p.dim : p.text)
                                    + Text("   ")
                                        .font(DreamFont.sans(12.5))
                                    + Text(row.preview)
                                        .font(DreamFont.sans(12.5))
                                        .foregroundColor(p.faint)
                                )
                                .lineLimit(1)
                                .truncationMode(.tail)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                // Column 4: Gmail-speed inline hover actions OR quiet status + timestamp
                if hovered {
                    HStack(spacing: 4) {
                        if showHiddenReason {
                            Button("Needs reply", action: onPromote)
                                .font(DreamFont.sans(11.5, weight: .medium))
                                .foregroundStyle(p.accentText)
                                .padding(.horizontal, 8)
                                .frame(height: 22)
                                .background(p.accentSoft)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                .buttonStyle(.plain)
                        }
                        inlineActionIcon("tag", active: row.folderId != nil, help: "Label (F)", action: onQuickLabel)
                        inlineActionIcon("clock", active: row.snoozeUntil != nil, help: "Snooze (H)", action: onSnooze)
                        inlineActionIcon(row.isStarred ? "star.fill" : "star", active: row.isStarred, activeColor: Color(hex: 0xD99018), help: row.isStarred ? "Unstar (S)" : "Star (S)", action: onToggleStar)
                        inlineActionIcon("checkmark", active: false, help: "Mark done (E)", action: onMarkDone)
                        if row.source == .outlook {
                            inlineActionIcon("archivebox", active: false, help: "Archive in Outlook (⇧E)", action: onArchiveOutlook)
                            inlineActionIcon("trash", active: false, activeColor: p.danger, help: "Delete in Outlook (⌘⌫)", action: onDeleteOutlook)
                        }
                        inlineActionIcon("bell.slash", active: false, help: "Mute (L)", action: onMute)
                    }
                    .fixedSize()
                } else {
                    if row.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.system(size: 10.5))
                            .foregroundStyle(p.faint)
                    }
                    if row.linkedThreadId != nil {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 10))
                            .foregroundStyle(p.accentText)
                            .help("Linked to Orca agent")
                    }
                    if let snooze = row.snoozeUntil, snooze > Date() {
                        HStack(spacing: 3) {
                            Image(systemName: "clock")
                                .font(.system(size: 9))
                            Text(SnoozePreset.shortWakeLabel(for: snooze))
                                .font(DreamFont.sans(10.5, weight: .medium))
                        }
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(p.accentSoft)
                        .clipShape(Capsule())
                        .fixedSize()
                    }
                    if row.isStarred {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color(hex: 0xD99018))
                    }
                    if let folderTag {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(folderTag.swatchColor(in: p))
                                .frame(width: 5, height: 5)
                            Text(folderTag.name)
                                .font(DreamFont.sans(10.5))
                                .foregroundStyle(p.dim)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 19)
                        .background(p.wash)
                        .clipShape(Capsule())
                        .fixedSize()
                    }
                    if row.replyState == .working {
                        Text("Working")
                            .font(DreamFont.sans(11))
                            .foregroundStyle(p.accentText)
                    } else if showFollowUpReminders, let followUp = FollowUp.label(for: row) {
                        Text(followUp)
                            .font(DreamFont.sans(11, weight: .medium))
                            .foregroundStyle(p.accentText)
                            .fixedSize()
                    } else if row.replyState == .youReplied {
                        Text("Replied")
                            .font(DreamFont.sans(11))
                            .foregroundStyle(p.faint)
                    } else if row.whyBadge == "Mentioned" {
                        Text("Mentioned")
                            .font(DreamFont.sans(11, weight: .medium))
                            .foregroundStyle(p.accentText)
                    }

                    Text(RelativeTimeFormatter.shortAge(from: row.updatedAt))
                        .font(DreamFont.sans(12))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                        .frame(width: 34, alignment: .trailing)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .frame(height: rowHeight)
            .background(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .fill(isSelected ? p.rowSelected : (hovered ? p.rowHover : Color.clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                    .strokeBorder(isSelected ? p.lineStrong : Color.clear, lineWidth: 1)
            )
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(p.lineSubtle)
                    .frame(height: 1)
                    .padding(.horizontal, 12)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering in
            hovered = isHovering
        }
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
            if row.source == .outlook {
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

    private func inlineActionIcon(
        _ symbol: String,
        active: Bool,
        activeColor: Color? = nil,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(active ? (activeColor ?? p.accent) : (activeColor ?? p.dim))
                .frame(width: 24, height: 24)
                .background(p.appRaised.opacity(0.9))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.line, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(help)
    }
}
