import AppKit
import SingleWorkspaceCore
import SwiftUI

struct NativeWindowChromeConfigurator: NSViewRepresentable {
    let surfaceColor: NSColor
    let isDark: Bool

    final class Coordinator {
        var lastIsDark: Bool?
        weak var configuredWindow: NSWindow?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            apply(to: view.window, coordinator: context.coordinator)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            apply(to: nsView.window, coordinator: context.coordinator)
        }
    }

    private func apply(to window: NSWindow?, coordinator: Coordinator) {
        guard let window else { return }
        if coordinator.configuredWindow === window && coordinator.lastIsDark == isDark {
            return
        }
        coordinator.configuredWindow = window
        coordinator.lastIsDark = isDark
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.backgroundColor = surfaceColor
        window.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
    }
}

/// Native macOS Copycat App Shell:
/// Behind-window translucent sidebar vibrancy framing the crisp 12pt rounded canvas,
/// with Compose (`C`), Next Meeting strip, Slack/Gmail-style Labels, physical modal transitions, and Sonner 5s Undo toast.
struct RootShellView: View {
    @Bindable var controller: WorkspaceController
    var enableLiveServices: Bool = true
    @State private var keyboardRouter = KeyboardRouter()
    @State private var dropTargetedFolderId: String? = nil
    @FocusState private var inlineFolderFocused: Bool
    @FocusState private var renameFolderFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var palette: DreamPalette {
        DreamPalette.forMode(controller.themeMode, fluid: controller.fluidUI)
    }

    private var modalTransition: AnyTransition {
        if reduceMotion { return .opacity }
        return .asymmetric(
            insertion: .scale(scale: 0.96).combined(with: .opacity),
            removal: .scale(scale: 0.98).combined(with: .opacity)
        )
    }

    var body: some View {
        let _ = controller.fluidUIVersion
        ZStack {
            HStack(spacing: 0) {
                sidebar
                mainInsetPanel
            }
            .padding(.top, 9)
            .padding(.trailing, 9)
            .padding(.bottom, 9)
            .background {
                ZStack {
                    if controller.fluidUI.translucentSidebar {
                        NativeSidebarVibrancy(material: .sidebar)
                        palette.appSurface.opacity(palette.isDark ? 0.78 : 0.72)
                    } else {
                        palette.appSurface
                    }
                }
                .ignoresSafeArea()
            }

            // ⌘K Command Palette — 0ms instant (Emil Kowalski / Raycast rule)
            if controller.isPaletteOpen {
                CommandPaletteView(controller: controller)
            }

            if let targetRow = controller.quickLabelTargetRow {
                QuickLabelOverlay(controller: controller, targetRow: targetRow)
                    .transition(modalTransition)
            }

            if let snoozeRow = controller.snoozeTargetRow {
                SnoozeOverlay(controller: controller, targetRow: snoozeRow)
                    .transition(modalTransition)
            }

            if let sourceThread = controller.handoffSourceThread {
                AgentHandoffOverlay(controller: controller, sourceThread: sourceThread)
                    .transition(modalTransition)
            }

            if controller.isComposeOpen {
                QuickComposeOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.sendLaterTarget != nil {
                SendLaterOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.isScheduledListOpen {
                ScheduledMessagesOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.isNewAgentModalOpen {
                NewOrcaAgentOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.isFluidUIModalOpen {
                FluidUICustomizerOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.isFeedbackModalOpen {
                FeedbackOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.showShortcutsOverlay {
                ShortcutsHelpOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if controller.isOAuthModalVisible {
                OAuthSignInOverlay(controller: controller)
                    .transition(modalTransition)
            }

            if let update = controller.availableUpdate,
               controller.isUpdatePopupVisible,
               !controller.hasAnyModalOpen || controller.updateProgress != nil {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        UpdatePopupView(controller: controller, update: update)
                            .padding(.trailing, 20)
                            .padding(.bottom, controller.activeToast != nil ? 66 : 20)
                    }
                }
                .transition(reduceMotion ? .opacity : .offset(y: 12).combined(with: .scale(scale: 0.97)).combined(with: .opacity))
            }

            if let toast = controller.activeToast {
                VStack {
                    Spacer()
                    SonnerToastPill(toast: toast) {
                        Task { await controller.undoFromToast(toast) }
                    }
                    .padding(.bottom, 22)
                }
                .transition(reduceMotion ? .opacity : .offset(y: 12).combined(with: .scale(scale: 0.97)).combined(with: .opacity))
            }

            if let hud = controller.keyHUD {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        HStack(spacing: 9) {
                            Text(hud.keycap)
                                .font(DreamFont.mono(11.5, weight: .medium))
                                .foregroundStyle(Color(hex: 0x16171B))
                                .padding(.horizontal, 7)
                                .frame(minWidth: 24)
                                .frame(height: 23)
                                .background(Color.white)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            Text(hud.label)
                                .font(DreamFont.sans(12.5))
                                .foregroundStyle(.white)
                        }
                        .padding(.leading, 6)
                        .padding(.trailing, 12)
                        .padding(.vertical, 5)
                        .background(Color(hex: 0x16171B).opacity(0.92))
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .padding(.trailing, 24)
                        .padding(.bottom, 24)
                    }
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .background(NativeWindowChromeConfigurator(surfaceColor: palette.windowSurfaceNSColor, isDark: palette.isDark))
        .environment(\.dream, palette)
        .preferredColorScheme(palette.isDark ? .dark : .light)
        .onChange(of: controller.isCreatingFolderInline) { _, creating in
            if creating {
                DispatchQueue.main.async { inlineFolderFocused = true }
            }
        }
        .onAppear {
            if enableLiveServices {
                controller.isWindowOccluded = false
                keyboardRouter.install(controller: controller)
            }
        }
        .onDisappear {
            if enableLiveServices {
                keyboardRouter.uninstall()
                controller.pauseWindowScopedTasks()
            }
        }
        .task {
            if enableLiveServices {
                CopycatAppDelegate.controller = controller
                await controller.bootstrap()
            }
        }
    }

    // MARK: - Calm Translucent Sidebar (204pt Expanded / 58pt Collapsed Rail)

    @ViewBuilder
    private var sidebar: some View {
        if controller.sidebarCollapsed {
            VStack(spacing: 6) {
                Spacer().frame(height: 24)
                CopycatMark(size: 22)
                    .padding(.bottom, 10)

                SidebarRailIcon(icon: "square.and.pencil", active: false, hasDot: false, help: "New message (C / ⌘N)") {
                    controller.openCompose()
                }
                SidebarRailIcon(icon: "magnifyingglass", active: false, hasDot: false, help: "Search (⌘K)") {
                    controller.togglePalette()
                }
                SidebarRailIcon(icon: "tray", active: !controller.showOnboarding && controller.destination == .inbox && !controller.starredOnlyFilter && controller.selectedFolderId == nil, hasDot: controller.needsYouCount > 0, help: "All Inbox (⌘1)") {
                    controller.selectInboxRoot()
                }
                SidebarRailIcon(icon: "bubble.left.and.text.bubble.right", active: !controller.showOnboarding && controller.destination == .teams, hasDot: controller.teamsNeedsReplyCount > 0, help: "Teams (⌘2)") {
                    controller.selectTeamsView()
                }
                SidebarRailIcon(icon: "envelope", active: !controller.showOnboarding && controller.destination == .outlook, hasDot: controller.outlookNeedsReplyCount > 0, help: "Outlook (⌘3)") {
                    controller.selectOutlookView()
                }
                SidebarRailIcon(icon: "cpu", active: !controller.showOnboarding && controller.destination == .agents, hasDot: controller.activeOrcaAttentionCount > 0, help: "Agents (⌘4)") {
                    controller.selectAgentsView()
                }
                if controller.starredCount > 0 {
                    SidebarRailIcon(icon: "star", active: !controller.showOnboarding && controller.destination == .inbox && controller.starredOnlyFilter, hasDot: false, help: "Starred") {
                        controller.selectStarred()
                    }
                }
                if !controller.scheduledMessages.isEmpty {
                    SidebarRailIcon(icon: "clock", active: controller.isScheduledListOpen, hasDot: true, help: "Scheduled (\(controller.scheduledMessages.count))") {
                        controller.dismissAllOverlays()
                        controller.isScheduledListOpen = true
                    }
                }
                SidebarRailIcon(icon: "link", active: !controller.showOnboarding && controller.destination == .connections, hasDot: !controller.m365Auth.signedIn, help: "Connections (⌘5)") {
                    controller.selectConnectionsView()
                }

                Spacer()

                SidebarRailIcon(icon: "sidebar.left", active: false, hasDot: false, help: "Expand sidebar") {
                    withAnimation(DreamMotion.snappy) { controller.sidebarCollapsed = false }
                }
                SidebarRailIcon(icon: "slider.horizontal.3", active: !controller.showOnboarding && controller.destination == .settings, hasDot: false, help: "Settings (⌘,)") {
                    controller.selectSettingsView()
                }
            }
            .frame(width: 76)
            .padding(.bottom, 4)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Spacer().frame(height: 24)

                // Brand Row + Compose (`C`) + Collapse
                HStack(spacing: 8) {
                    CopycatMark(size: 21)
                    Text("Copycat")
                        .font(DreamFont.sans(14, weight: .semibold))
                        .tracking(-0.2)
                        .foregroundStyle(palette.text)
                    Spacer()

                    SidebarIconMiniButton(icon: "square.and.pencil", help: "New message (C / ⌘N)") {
                        controller.openCompose()
                    }

                    SidebarIconMiniButton(icon: "sidebar.left", help: "Collapse sidebar") {
                        withAnimation(DreamMotion.snappy) { controller.sidebarCollapsed = true }
                    }
                }
                .frame(height: 30)
                .padding(.leading, 4)
                .padding(.bottom, 6)

                // Search bar (`⌘K`)
                SidebarSearchTrigger {
                    controller.togglePalette()
                }
                .padding(.bottom, 10)

                // Structured channel homes + Gmail/Slack-style Labels
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 2) {
                        SidebarNavRow(
                            icon: "tray",
                            label: "All Inbox",
                            count: controller.needsYouCount,
                            active: !controller.showOnboarding
                                && controller.destination == .inbox
                                && controller.selectedFolderId == nil
                                && !controller.starredOnlyFilter
                        ) {
                            controller.selectInboxRoot()
                        }
                        .help("All Inbox (⌘1)")

                        SidebarNavRow(
                            icon: "bubble.left.and.text.bubble.right",
                            label: "Teams",
                            count: controller.teamsNeedsReplyCount,
                            active: !controller.showOnboarding && controller.destination == .teams
                        ) {
                            controller.selectTeamsView()
                        }
                        .help("Microsoft Teams (⌘2)")

                        SidebarNavRow(
                            icon: "envelope",
                            label: "Outlook",
                            count: controller.outlookNeedsReplyCount,
                            active: !controller.showOnboarding && controller.destination == .outlook
                        ) {
                            controller.selectOutlookView()
                        }
                        .help("Microsoft Outlook (⌘3)")

                        SidebarNavRow(
                            icon: "cpu",
                            label: "Agents",
                            count: controller.activeOrcaAttentionCount,
                            active: !controller.showOnboarding && controller.destination == .agents
                        ) {
                            controller.selectAgentsView()
                        }
                        .help("Orca Agents (⌘4)")

                        Divider()
                            .overlay(palette.lineSubtle)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)

                        inboxFoldersSubtree

                        Divider()
                            .overlay(palette.lineSubtle)
                            .padding(.vertical, 6)
                            .padding(.horizontal, 6)

                        SidebarNavRow(
                            icon: "link",
                            label: "Connections",
                            count: nil,
                            hasWarningDot: !controller.m365Auth.signedIn,
                            active: !controller.showOnboarding && controller.destination == .connections
                        ) {
                            controller.selectConnectionsView()
                        }
                        .help("Connections & Channels (⌘5)")
                    }
                }

                Spacer(minLength: 8)

                // Quiet Up Next Meeting Strip (only appears when a meeting is within 3 hours)
                if let meeting = controller.nextUpcomingMeeting {
                    nextMeetingSidebarCard(meeting)
                        .padding(.bottom, 6)
                }

                // Whisper-quiet Update Available pill when the user clicked "Later"
                if let update = controller.availableUpdate, !controller.isUpdatePopupVisible {
                    Button {
                        controller.reopenUpdatePopup()
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(palette.accent)
                                .frame(width: 6, height: 6)
                            Text("Update available")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(palette.text)
                            Spacer()
                            Text(update.badgeLabel.split(separator: "·").first.map { String($0).trimmingCharacters(in: .whitespaces) } ?? "New")
                                .font(DreamFont.mono(10))
                                .foregroundStyle(palette.accentText)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(palette.accentSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(palette.accent.opacity(0.25), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(DreamPressButtonStyle(scale: 0.98))
                    .padding(.bottom, 6)
                    .help("Open Copycat update popup")
                }

                HStack(spacing: 4) {
                    SidebarNavRow(
                        icon: "slider.horizontal.3",
                        label: "Settings",
                        count: nil,
                        active: !controller.showOnboarding && controller.destination == .settings
                    ) {
                        controller.selectSettingsView()
                    }
                    .help("Settings (⌘,)")

                    SidebarIconMiniButton(icon: "keyboard", help: "Keyboard shortcuts (?)") {
                        let opening = !controller.showShortcutsOverlay
                        if opening { controller.dismissAllOverlays() }
                        withAnimation(DreamMotion.modalEnter) {
                            controller.showShortcutsOverlay = opening
                        }
                    }

                    SidebarIconMiniButton(icon: palette.isDark ? "sun.max" : "moon", help: "Toggle Light / Dark (⌘⇧D)") {
                        controller.toggleTheme()
                    }
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.bottom, 4)
            .frame(width: controller.fluidUI.sidebarWidth.points)
        }
    }

    private func nextMeetingSidebarCard(_ meeting: CalendarEventSummary) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Circle().fill(palette.brandTeams).frame(width: 5.5, height: 5.5)
                Text(controller.shortMeetingCountdown(for: meeting))
                    .font(DreamFont.mono(10, weight: .medium))
                    .foregroundStyle(palette.dim)
                Spacer()
                if let url = SafeURL.httpURL(from: meeting.joinUrl) {
                    Button("Join ↗") {
                        NSWorkspace.shared.open(url)
                    }
                    .font(DreamFont.sans(10.5, weight: .semibold))
                    .foregroundStyle(palette.accentText)
                    .buttonStyle(DreamPressButtonStyle())
                }
            }
            Text(meeting.subject)
                .font(DreamFont.sans(12, weight: .medium))
                .foregroundStyle(palette.text)
                .lineLimit(1)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(palette.appRaised.opacity(palette.isDark ? 0.65 : 0.85))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(palette.line, lineWidth: 1))
    }

    // MARK: - Slack/Gmail-Style Labels & Starred

    private var inboxFoldersSubtree: some View {
        VStack(alignment: .leading, spacing: 1) {
            if controller.starredCount > 0 || controller.starredOnlyFilter {
                let active = !controller.showOnboarding && controller.destination == .inbox && controller.starredOnlyFilter
                SidebarSubRow(
                    icon: "star.fill",
                    iconColor: Color(hex: 0xD99018),
                    label: "Starred",
                    count: controller.starredCount,
                    active: active
                ) {
                    controller.selectStarred()
                }
            }

            if !controller.scheduledMessages.isEmpty {
                SidebarSubRow(
                    icon: "clock",
                    iconColor: palette.dim,
                    label: "Scheduled",
                    count: controller.scheduledMessages.count,
                    active: controller.isScheduledListOpen
                ) {
                    controller.dismissAllOverlays()
                    controller.isScheduledListOpen = true
                }
            }

            HStack(spacing: 4) {
                Button {
                    withAnimation(DreamMotion.snappy) {
                        controller.foldersSectionExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(palette.faint)
                            .rotationEffect(.degrees(controller.foldersSectionExpanded ? 90 : 0))
                            .frame(width: 9)
                        Text("LABELS")
                            .font(DreamFont.mono(9.5, weight: .medium))
                            .tracking(0.7)
                            .foregroundStyle(palette.faint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(DreamPressButtonStyle())

                Spacer()

                SidebarIconMiniButton(icon: "plus", help: "New label (⌘⇧N)", size: 20, iconSize: 10.5) {
                    controller.startNewLabel()
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 4)
            .padding(.top, 5)
            .padding(.bottom, 2)

            if controller.foldersSectionExpanded {
                ForEach(controller.folders) { folder in
                    folderSidebarRow(folder)
                }

                if controller.isCreatingFolderInline {
                    HStack(spacing: 6) {
                        Image(systemName: "folder")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.accent)
                            .frame(width: 14)
                        TextField("Label name…", text: $controller.newFolderNameInput)
                            .textFieldStyle(.plain)
                            .font(DreamFont.sans(12.5))
                            .foregroundStyle(palette.text)
                            .focused($inlineFolderFocused)
                            .onSubmit { Task { await controller.finishNewLabel() } }
                            .onExitCommand { controller.cancelNewLabel() }
                    }
                    .padding(.leading, 18)
                    .padding(.trailing, 8)
                    .frame(height: 26)
                    .background(palette.appRaised)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(palette.accent.opacity(0.6), lineWidth: 1))
                    .onClickOutside { Task { await controller.finishNewLabel() } }
                    .padding(.vertical, 1)
                } else if controller.folders.isEmpty {
                    SidebarSubRow(
                        icon: "folder.badge.plus",
                        iconColor: palette.faint,
                        label: "New label",
                        count: 0,
                        active: false
                    ) {
                        controller.startNewLabel()
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func folderSidebarRow(_ folder: InboxFolder) -> some View {
        let active = !controller.showOnboarding
            && controller.destination == .inbox
            && controller.selectedFolderId == folder.id
        let isDropTarget = dropTargetedFolderId == folder.id
        let count = controller.itemCount(forFolder: folder.id)

        if controller.renamingFolderId == folder.id {
            HStack(spacing: 6) {
                Image(systemName: "folder.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(folder.swatchColor(in: palette))
                    .frame(width: 14)
                TextField("Label name", text: $controller.renameFolderDraft)
                    .textFieldStyle(.plain)
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(palette.text)
                    .focused($renameFolderFocused)
                    .onSubmit { Task { await controller.finishRenaming(id: folder.id) } }
                    .onExitCommand { controller.cancelRenaming() }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(palette.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(palette.lineStrong, lineWidth: 1))
            .onClickOutside { Task { await controller.finishRenaming(id: folder.id) } }
        } else {
            SidebarSubRow(
                icon: "folder.fill",
                iconColor: folder.swatchColor(in: palette),
                label: folder.name,
                count: count,
                active: active,
                isDropTarget: isDropTarget
            ) {
                controller.selectFolder(folder.id)
            }
            .dropDestination(for: String.self) { threadIds, _ in
                guard let threadId = threadIds.first,
                      controller.allWorkRows.contains(where: { $0.id == threadId }) else { return false }
                Task { await controller.assignThread(threadId, toFolder: folder.id) }
                return true
            } isTargeted: { targeted in
                dropTargetedFolderId = targeted ? folder.id : (dropTargetedFolderId == folder.id ? nil : dropTargetedFolderId)
            }
            .contextMenu {
                Button("Rename…") {
                    Task {
                        await controller.startRenaming(folder)
                        DispatchQueue.main.async { renameFolderFocused = true }
                    }
                }
                Menu("Color") {
                    ForEach(InboxFolder.paletteNames, id: \.self) { colorName in
                        Button(colorName.capitalized) {
                            Task { await controller.updateFolderColor(id: folder.id, colorName: colorName) }
                        }
                    }
                }
                Divider()
                Button("Delete label", role: .destructive) {
                    Task { await controller.deleteFolder(id: folder.id) }
                }
            }
        }
    }

    // MARK: - Inset Main Panel (Zero full-window shadow -> 1.28 MB CoreAnimation / 39 MB RAM!)

    private var mainInsetPanel: some View {
        Group {
            if controller.showOnboarding {
                OnboardingView(controller: controller)
            } else {
                switch controller.destination {
                case .inbox:
                    if let thread = controller.activeThread, controller.openThreadId != nil {
                        ThreadDetailView(controller: controller, thread: thread)
                    } else {
                        InboxListView(controller: controller)
                    }
                case .teams, .outlook:
                    ChannelSplitView(controller: controller)
                case .agents:
                    OrcaAgentsView(controller: controller)
                case .connections:
                    ConnectionsView(controller: controller)
                case .settings:
                    SettingsView(controller: controller)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.appBg)
        .clipShape(RoundedRectangle(cornerRadius: controller.fluidUI.cornerStyle.panelRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: controller.fluidUI.cornerStyle.panelRadius, style: .continuous)
                .strokeBorder(palette.line, lineWidth: 1)
        )
    }
}

// MARK: - Hover-Aware Tactile Sidebar Subcomponents

private struct SidebarSearchTrigger: View {
    let action: () -> Void
    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(hovered ? p.dim : p.faint)
                Text("Search")
                    .font(DreamFont.sans(13))
                    .foregroundStyle(hovered ? p.dim : p.faint)
                Spacer()
                Text("⌘K")
                    .font(DreamFont.mono(10.5))
                    .foregroundStyle(p.faint)
            }
            .padding(.horizontal, 9)
            .frame(height: 29)
            .background(hovered ? p.appRaised.opacity(0.75) : p.appRaised.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 7.5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7.5, style: .continuous).strokeBorder(hovered ? p.lineStrong : p.line, lineWidth: 1))
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.985))
        .onHover { hovered = $0 }
    }
}

private struct SidebarNavRow: View {
    let icon: String
    let label: String
    let count: Int?
    var hasWarningDot: Bool = false
    let active: Bool
    let action: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundStyle(active ? p.text : (hovered ? p.dim : p.faint))
                    .frame(width: 15)
                Text(label)
                    .font(DreamFont.sans(13, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? p.text : (hovered ? p.text : p.dim))
                    .lineLimit(1)
                Spacer()
                if hasWarningDot {
                    Circle().fill(p.accent).frame(width: 5.5, height: 5.5)
                } else if let count, count > 0 {
                    Text("\(count)")
                        .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                        .monospacedDigit()
                        .foregroundStyle(active ? p.text : p.faint)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 29)
            .background(active ? p.sidebarActive : (hovered ? p.rowHover : Color.clear))
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.985))
        .onHover { hovered = $0 }
    }
}

private struct SidebarSubRow: View {
    let icon: String
    let iconColor: Color
    let label: String
    let count: Int
    let active: Bool
    var isDropTarget: Bool = false
    let action: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                    .foregroundStyle(iconColor)
                    .frame(width: 14)
                Text(label)
                    .font(DreamFont.sans(12.5, weight: active ? .medium : .regular))
                    .foregroundStyle(active ? p.text : (hovered ? p.text : p.dim))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(DreamFont.sans(11))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 26)
            .background(isDropTarget ? p.accentSoft : (active ? p.sidebarActive : (hovered ? p.rowHover : Color.clear)))
            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    .strokeBorder(isDropTarget ? p.accent : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.985))
        .onHover { hovered = $0 }
    }
}

private struct SidebarIconMiniButton: View {
    let icon: String
    let help: String
    var size: CGFloat = 26
    var iconSize: CGFloat = 12
    let action: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(hovered ? p.text : p.faint)
                .frame(width: size, height: size)
                .background(hovered ? p.wash : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.94))
        .onHover { hovered = $0 }
        .help(help)
    }
}

private struct SidebarRailIcon: View {
    let icon: String
    let active: Bool
    let hasDot: Bool
    let help: String
    let action: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: icon)
                    .font(.system(size: 14.5))
                    .foregroundStyle(active ? p.text : (hovered ? p.dim : p.faint))
                    .frame(width: 34, height: 34)
                    .background(active ? p.appRaised : (hovered ? p.wash : Color.clear))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(active ? p.line : Color.clear, lineWidth: 1)
                    )
                if hasDot {
                    Circle()
                        .fill(p.accent)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: -6, y: 6)
                }
            }
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.94))
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// Sonner-crafted bottom toast pill with warm amber dot + smooth linear 5-second depleting countdown strip on Outbox sends.
private struct SonnerToastPill: View {
    let toast: ToastPayload
    let onUndo: () -> Void
    @Environment(\.dream) private var p
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progressRemaining: CGFloat = 1.0

    private var statusColor: Color {
        if toast.isError { return p.danger }
        if toast.isPendingOutbox { return p.accent }
        return p.success
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 6.5, height: 6.5)
                Text(toast.message)
                    .font(DreamFont.sans(13, weight: .medium))
                    .foregroundStyle(p.text)
                    .lineLimit(2)

                if toast.undoActionId != nil || toast.undoBucketRestore != nil {
                    Button(action: onUndo) {
                        HStack(spacing: 5) {
                            Text("Undo")
                                .font(DreamFont.sans(12.5, weight: .medium))
                                .foregroundStyle(p.dim)
                            KeycapBadge(key: "Z")
                        }
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
            }
            .padding(.leading, 14)
            .padding(.trailing, 12)
            .padding(.vertical, 9)

            if toast.isPendingOutbox {
                GeometryReader { geo in
                    Rectangle()
                        .fill(p.accent)
                        .frame(width: geo.size.width * progressRemaining, height: 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 2)
                .onAppear {
                    progressRemaining = 1.0
                    guard !reduceMotion else { return }
                    withAnimation(.linear(duration: 5.0)) {
                        progressRemaining = 0.0
                    }
                }
            }
        }
        .background(p.appRaised)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
        .shadow(color: p.paletteShadow.opacity(0.55), radius: 16, x: 0, y: 6)
        .id(toast.id)
    }
}
