import SingleWorkspaceCore
import SwiftUI

/// Calm, Orca-faithful Agents workspace:
/// - Default (`By Project`): Grouped like Orca (`Project → Agent Sessions`) on a clean 268pt left rail + calm chat pane.
/// - Alternate (`Unified Flow`, ⌘⇧O): Quiet chronological feed across active sessions with minimal target-locked reply bar.
struct OrcaAgentsView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @FocusState private var unifiedComposerFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if !controller.orcaRuntimeConnected && controller.orcaSessions.isEmpty {
                orcaOfflineState
            } else if controller.orcaViewMode == .agentChats {
                projectGroupedSplitView
            } else {
                calmUnifiedFlowView
            }
        }
        .background(p.appBg)
        .task(id: controller.selectedOrcaSessionId) {
            if controller.orcaViewMode == .agentChats, let id = controller.selectedOrcaSessionId {
                await controller.openThread(id: id)
            }
        }
        .onChange(of: controller.orcaViewMode) { _, mode in
            if mode == .agentChats, let id = controller.selectedOrcaSessionId ?? controller.filteredOrcaSessions.first?.id {
                controller.selectedOrcaSessionId = id
                Task { await controller.openThread(id: id) }
            }
        }
        .onChange(of: controller.focusComposerToken) { _, _ in
            if controller.orcaViewMode == .unifiedFlow {
                unifiedComposerFocused = true
            }
        }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Text("Agents")
                .font(DreamFont.sans(16, weight: .medium))
                .tracking(-0.2)
                .foregroundStyle(p.text)
                .fixedSize(horizontal: true, vertical: false)

            // Calm filter tabs (`Active` default so dozens of historical tabs never overwhelm)
            HStack(spacing: 2) {
                ForEach(OrcaAgentFilter.allCases) { filter in
                    let active = controller.orcaAgentFilter == filter
                    Button {
                        controller.setOrcaFilter(filter)
                    } label: {
                        Text(filter.label)
                            .font(DreamFont.sans(12, weight: active ? .medium : .regular))
                            .foregroundStyle(active ? p.text : p.faint)
                            .padding(.horizontal, 8)
                            .frame(height: 24)
                            .background(active ? p.washStrong : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.leading, 2)

            Spacer()

            // Launch new isolated Orca worktree agent directly from Copycat (`⌘⇧T`)
            if controller.orcaRuntimeConnected && !controller.orcaProjects.isEmpty {
                Button {
                    controller.openNewAgentModal()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .semibold))
                        Text("New")
                            .font(DreamFont.sans(12, weight: .medium))
                    }
                    .foregroundStyle(p.accentText)
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(p.accentSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(DreamPressButtonStyle())
                .help("Spawn new Orca worktree agent (⌘⇧T)")
            }

            // Quiet Dual-View Switcher (By Project vs Unified Flow)
            HStack(spacing: 2) {
                modeSegment(.agentChats, icon: "folder")
                modeSegment(.unifiedFlow, icon: "text.alignleft")
            }
            .padding(2)
            .background(p.wash)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

            Button {
                Task { await controller.syncOrcaLive(silent: false) }
            } label: {
                Group {
                    if controller.isSyncing {
                        CopycatSpinner(size: 12)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(p.faint)
                    }
                }
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(DreamPressButtonStyle(scale: 0.94))
            .help("Refresh Orca projects & sessions")
        }
        .frame(height: 46)
        .padding(.horizontal, 18)
        .overlay(alignment: .bottom) {
            Rectangle().fill(p.line).frame(height: 1)
        }
    }

    private func modeSegment(_ mode: OrcaViewMode, icon: String) -> some View {
        let active = controller.orcaViewMode == mode
        return Button {
            withAnimation(DreamMotion.snappy) {
                controller.orcaViewMode = mode
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5))
                Text(mode.label)
                    .font(DreamFont.sans(12, weight: active ? .medium : .regular))
            }
            .foregroundStyle(active ? p.text : p.dim)
            .padding(.horizontal, 10)
            .frame(height: 23)
            .background(active ? p.appRaised : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("Switch Agents view (⌘⇧O)")
    }

    private var orcaOfflineState: some View {
        VStack(spacing: 10) {
            Text("Orca is not running")
                .font(DreamFont.sans(15, weight: .medium))
                .foregroundStyle(p.text)
            Text(controller.orcaStatusNote)
                .font(DreamFont.sans(13))
                .foregroundStyle(p.faint)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            Button("Refresh Orca") {
                Task { await controller.syncOrcaLive(silent: false) }
            }
            .font(DreamFont.sans(12.5, weight: .medium))
            .foregroundStyle(p.text)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(p.wash)
            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Mode A: By Project (Exact Orca Sidebar Grouping)

    private var projectGroupedSplitView: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        let groups = controller.groupedOrcaProjects
                        if groups.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("No matching sessions")
                                    .font(DreamFont.sans(12.5, weight: .medium))
                                    .foregroundStyle(p.dim)
                                if controller.orcaAgentFilter != .all && !controller.orcaSessions.isEmpty {
                                    let sessWord = controller.orcaSessions.count == 1 ? "session" : "sessions"
                                    Button("Show all \(controller.orcaSessions.count) \(sessWord)") {
                                        controller.setOrcaFilter(.all)
                                    }
                                    .font(DreamFont.sans(12))
                                    .foregroundStyle(p.accentText)
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.top, 18)
                        } else {
                            ForEach(groups) { group in
                                projectSection(group)
                            }
                        }

                        if !controller.orcaAutomations.isEmpty {
                            automationsSection
                        }
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 8)
                }
                .onChange(of: controller.selectedOrcaSessionId) { _, nextId in
                    if let nextId {
                        withAnimation(DreamMotion.snappy) {
                            proxy.scrollTo(nextId, anchor: .center)
                        }
                    }
                }
            }
            .frame(width: 268)
            .background(p.appSurface.opacity(0.6))
            .overlay(alignment: .trailing) {
                Rectangle().fill(p.line).frame(width: 1)
            }

            if let active = controller.activeThread, active.summary.source == .orca {
                ThreadDetailView(controller: controller, thread: active, embeddedInSplit: true)
            } else {
                VStack(spacing: 6) {
                    Text("Select a session")
                        .font(DreamFont.sans(14.5, weight: .medium))
                        .foregroundStyle(p.dim)
                    Text("Use J / K or click any Orca agent tab on the left.")
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.faint)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func projectSection(_ group: GroupedOrcaProject) -> some View {
        let collapsed = controller.collapsedProjectNames.contains(group.name)
        return VStack(alignment: .leading, spacing: 1) {
            Button {
                withAnimation(DreamMotion.snappy) {
                    controller.toggleProjectCollapsed(group.name)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(p.faint)
                        .rotationEffect(.degrees(collapsed ? 0 : 90))
                        .frame(width: 10)
                    Text(group.name)
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.dim)
                        .lineLimit(1)
                    Spacer()
                    if group.workingCount > 0 || group.needsReplyCount > 0 {
                        Circle()
                            .fill(p.accent)
                            .frame(width: 5.5, height: 5.5)
                    }
                    Text("\(group.sessions.count)")
                        .font(DreamFont.sans(11))
                        .monospacedDigit()
                        .foregroundStyle(p.faint)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 6)

            if !collapsed {
                ForEach(group.sessions) { session in
                    let selected = controller.selectedOrcaSessionId == session.id
                    let isSubagent = session.parentPaneKey != nil
                    Button {
                        controller.selectedOrcaSessionId = session.id
                    } label: {
                        HStack(alignment: .center, spacing: 8) {
                            if isSubagent {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(p.faint)
                            }
                            StatusGlyph(state: session.agentState ?? .done, size: 8.5)
                            VStack(alignment: .leading, spacing: 1.5) {
                                HStack(spacing: 4) {
                                    if session.isPinned {
                                        Image(systemName: "pin.fill")
                                            .font(.system(size: 8.5))
                                            .foregroundStyle(p.accent)
                                    }
                                    Text(session.title)
                                        .font(DreamFont.sans(12.5, weight: selected ? .medium : .regular))
                                        .foregroundStyle(selected ? p.text : p.dim)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                }
                                HStack(spacing: 5) {
                                    Text(session.senderName)
                                        .font(DreamFont.sans(11))
                                        .foregroundStyle(p.faint)
                                    if let st = OrcaWorkspaceStatus.from(raw: session.workspaceStatus), st == .inReview {
                                        Text("· In review")
                                            .font(DreamFont.sans(10.5, weight: .medium))
                                            .foregroundStyle(p.infoText)
                                    } else if let branch = session.branchName, branch != "main" {
                                        Text("· \(branch)")
                                            .font(DreamFont.sans(11))
                                            .foregroundStyle(p.faint)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                }
                            }
                            Spacer(minLength: 4)
                            Text(RelativeTimeFormatter.shortAge(from: session.updatedAt))
                                .font(DreamFont.sans(11))
                                .monospacedDigit()
                                .foregroundStyle(p.faint)
                        }
                        .padding(.leading, isSubagent ? 28 : 18)
                        .padding(.trailing, 8)
                        .padding(.vertical, p.fluid.density == .compact ? 4 : (p.fluid.density == .comfortable ? 9 : 6))
                        .background(selected ? p.sidebarActive : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                    .id(session.id)
                }
            }
        }
    }

    private var automationsSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            Divider().overlay(p.lineSubtle).padding(.vertical, 6).padding(.horizontal, 6)
            HStack(spacing: 5) {
                Image(systemName: "bolt.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(p.faint)
                Text("AUTOMATIONS")
                    .font(DreamFont.mono(9.5, weight: .medium))
                    .tracking(0.7)
                    .foregroundStyle(p.faint)
                Spacer()
                Text("\(controller.orcaAutomations.count)")
                    .font(DreamFont.sans(10.5))
                    .monospacedDigit()
                    .foregroundStyle(p.faint)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 2)

            ForEach(controller.orcaAutomations.prefix(6)) { auto in
                HStack(spacing: 7) {
                    Circle()
                        .fill(auto.enabled ? p.success : p.faint.opacity(0.5))
                        .frame(width: 5.5, height: 5.5)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(auto.name)
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.dim)
                            .lineLimit(1)
                        Text("\(auto.schedule) · \(auto.provider)")
                            .font(DreamFont.sans(10.5))
                            .foregroundStyle(p.faint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button("Run") {
                        Task { await controller.runOrcaAutomation(auto) }
                    }
                    .font(DreamFont.sans(10.5, weight: .medium))
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 7)
                    .frame(height: 20)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Mode B: Calm Unified Flow (Quiet, Hairline-Separated Stream — Zero Card Clutter)

    private var selectedTargetSession: InboxRowSummary? {
        guard let targetId = controller.effectiveUnifiedReplyTargetId else { return nil }
        return controller.filteredOrcaSessions.first(where: { $0.id == targetId })
    }

    private var calmUnifiedFlowView: some View {
        ZStack(alignment: .bottom) {
            if controller.filteredOrcaSessions.isEmpty {
                VStack(spacing: 10) {
                    Text("No matching agent sessions")
                        .font(DreamFont.sans(15, weight: .medium))
                        .foregroundStyle(p.text)
                    Text("Switch the filter above or launch a new Orca worktree agent with ⌘⇧T.")
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.faint)
                        .multilineTextAlignment(.center)
                    if controller.orcaAgentFilter != .all && !controller.orcaSessions.isEmpty {
                        let sessWord = controller.orcaSessions.count == 1 ? "session" : "sessions"
                        Button("Show all \(controller.orcaSessions.count) \(sessWord)") {
                            controller.setOrcaFilter(.all)
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 12)
                        .frame(height: 27)
                        .background(p.accentSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(.bottom, 90)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(controller.filteredOrcaSessions) { session in
                                let targeted = session.id == selectedTargetSession?.id
                                UnifiedAgentRow(
                                    session: session,
                                    isTargeted: targeted,
                                    onTarget: { controller.unifiedReplyTargetId = session.id },
                                    onOpenProjectView: {
                                        controller.selectedOrcaSessionId = session.id
                                        controller.orcaViewMode = .agentChats
                                    },
                                    onOpenInOrca: {
                                        Task { await controller.openInOrca(terminalHandle: session.orcaTerminalId) }
                                    }
                                )
                                .id(session.id)
                            }
                        }
                        .frame(maxWidth: 740, alignment: .leading)
                        .padding(.horizontal, 36)
                        .padding(.top, 10)
                        .padding(.bottom, 128)
                        .frame(maxWidth: .infinity)
                    }
                    .onChange(of: controller.effectiveUnifiedReplyTargetId) { _, nextId in
                        if let nextId {
                            withAnimation(DreamMotion.snappy) {
                                proxy.scrollTo(nextId, anchor: .center)
                            }
                        }
                    }
                }
            }

            VStack(spacing: 0) {
                LinearGradient(
                    colors: [p.appBg.opacity(0), p.appBg],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 18)
                .allowsHitTesting(false)

                calmUnifiedComposer
                    .frame(maxWidth: 740)
                    .padding(.horizontal, 36)
                    .padding(.bottom, 14)
                    .frame(maxWidth: .infinity)
                    .background(p.appBg)
            }
        }
    }

    private var calmUnifiedComposer: some View {
        VStack(spacing: 0) {
            if let target = selectedTargetSession {
                HStack(spacing: 8) {
                    Text("To")
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)

                    Menu {
                        ForEach(controller.filteredOrcaSessions) { s in
                            Button("\(s.projectName ?? "Orca") · \(s.title)") {
                                controller.unifiedReplyTargetId = s.id
                            }
                        }
                    } label: {
                        Text("\(target.projectName ?? "Orca") · \(target.title)")
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                            .padding(.horizontal, 8)
                            .frame(height: 22)
                            .background(p.wash)
                            .clipShape(Capsule())
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.top, 9)
                .padding(.bottom, 4)
            }

            let isSendingTarget = selectedTargetSession.map { controller.isSending(threadId: $0.id) } ?? false
            let canSend = !controller.unifiedComposerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && selectedTargetSession != nil && !isSendingTarget
            HStack(spacing: 10) {
                TextField(
                    "Reply to \(selectedTargetSession?.title ?? "agent")…",
                    text: $controller.unifiedComposerText,
                    axis: .vertical
                )
                .textFieldStyle(.plain)
                .font(DreamFont.sans(13.5))
                .foregroundStyle(p.text)
                .lineLimit(1...5)
                .focused($unifiedComposerFocused)

                Button {
                    if let id = selectedTargetSession?.id {
                        Task { await controller.sendAgentReply(threadId: id, text: controller.unifiedComposerText, origin: .unifiedFlow) }
                    }
                } label: {
                    Text(isSendingTarget ? "Sending…" : "Send ⌘↵")
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(canSend ? p.primaryButtonFg : p.faint)
                        .padding(.horizontal, 11)
                        .frame(height: 27)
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
                .strokeBorder(unifiedComposerFocused ? p.accent.opacity(0.55) : p.lineStrong, lineWidth: 1)
        )
    }
}

private struct UnifiedAgentRow: View {
    let session: InboxRowSummary
    let isTargeted: Bool
    let onTarget: () -> Void
    let onOpenProjectView: () -> Void
    let onOpenInOrca: () -> Void

    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                StatusGlyph(state: session.agentState ?? .done, size: 9)

                Text(session.projectName ?? "Orca")
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.dim)

                Text("/")
                    .font(DreamFont.sans(12))
                    .foregroundStyle(p.faint)

                Text(session.title)
                    .font(DreamFont.sans(13, weight: .medium))
                    .foregroundStyle(p.text)
                    .lineLimit(1)

                Spacer()

                if isTargeted && !hovered {
                    Text("Reply target")
                        .font(DreamFont.sans(10.5, weight: .medium))
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 7)
                        .frame(height: 19)
                        .background(p.accentSoft)
                        .clipShape(Capsule())
                }

                if hovered {
                    Button("Open", action: onOpenProjectView)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.dim)
                        .buttonStyle(DreamPressButtonStyle())
                    Button("Orca ↗", action: onOpenInOrca)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.dim)
                        .buttonStyle(DreamPressButtonStyle())
                } else {
                    Text(session.senderName)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)
                }

                Text(RelativeTimeFormatter.shortAge(from: session.updatedAt))
                    .font(DreamFont.sans(11.5))
                    .monospacedDigit()
                    .foregroundStyle(p.faint)
            }

            Text(session.preview)
                .font(DreamFont.sans(13))
                .lineSpacing(3)
                .foregroundStyle(p.dim)
                .lineLimit(2)
                .padding(.leading, 17)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isTargeted ? p.rowSelected : (hovered ? p.rowHover : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(isTargeted ? p.lineStrong : Color.clear, lineWidth: 1)
        )
        .overlay(alignment: .bottom) {
            if !isTargeted {
                Rectangle().fill(p.lineSubtle).frame(height: 1).padding(.horizontal, 10)
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .onTapGesture(perform: onTarget)
        .onHover { hovered = $0 }
    }
}
