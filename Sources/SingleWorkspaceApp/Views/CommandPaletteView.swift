import SingleWorkspaceCore
import SwiftUI

struct PaletteCommand: Identifiable {
    let id: String
    let label: String
    let hotkey: String
    let run: @MainActor () -> Void
}

/// Calm 520pt floating ⌘K Command Palette backed by SQLite FTS5 search.
struct CommandPaletteView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @FocusState private var queryFocused: Bool

    private var commands: [PaletteCommand] {
        let onThreadSurface = controller.destination == .inbox || controller.isSplitChannelDestination
        let targetId = controller.resolveTargetThreadId(explicit: nil)
        let targetRow = targetId.flatMap { id in controller.allWorkRows.first(where: { $0.id == id }) }
        let isOutlookTarget = (controller.activeThread?.summary.source == .outlook) || (targetRow?.source == .outlook)
        let hasActiveHumanThread = onThreadSurface && controller.activeThread != nil && controller.activeThread?.summary.source != .orca
        let canSendLaterNow: Bool = {
            guard hasActiveHumanThread, let thread = controller.activeThread,
                  (controller.m365Auth.signedIn || controller.inMemoryMode),
                  !controller.isSending(threadId: thread.id),
                  !controller.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return true
        }()

        var all: [PaletteCommand] = [
            PaletteCommand(id: "cmd-compose", label: "New message (Email or Teams)…", hotkey: "C") {
                controller.closePalette()
                controller.openCompose()
            },
            PaletteCommand(id: "cmd-new-teams-dm", label: "New Teams DM…", hotkey: "") {
                controller.closePalette()
                controller.openCompose()
                controller.composeDraft.channel = .teams
                controller.composeDraft.teamsMode = .newDM
            },
            PaletteCommand(id: "cmd-fluid-ui", label: "Customize Fluid UI / Ask Maintainer Agent…", hotkey: "⌘⇧U") {
                controller.closePalette()
                controller.openFluidUICustomizer()
            },
            PaletteCommand(id: "cmd-new-agent", label: "New Orca worktree agent…", hotkey: "⌘⇧T") {
                controller.closePalette()
                controller.openNewAgentModal()
            },
        ]

        if !controller.scheduledMessages.isEmpty {
            all.append(PaletteCommand(id: "cmd-scheduled", label: "Scheduled messages (\(controller.scheduledMessages.count))…", hotkey: "") {
                controller.closePalette()
                controller.isScheduledListOpen = true
            })
        }
        if canSendLaterNow {
            all.append(PaletteCommand(id: "cmd-send-later", label: "Send later…", hotkey: "⌘⇧↵") {
                controller.closePalette()
                controller.openSendLater()
            })
        }

        if !controller.orcaSessions.isEmpty {
            all.append(contentsOf: [
                PaletteCommand(id: "cmd-agent-diff", label: "Review agent Git Diff", hotkey: "D") {
                    controller.closePalette()
                    let targetId = (controller.activeThread?.summary.source == .orca ? controller.activeThread?.id : nil)
                        ?? controller.selectedOrcaSessionId
                        ?? controller.filteredOrcaSessions.first?.id
                        ?? controller.orcaSessions.first?.id
                    controller.selectAgentsView()
                    controller.orcaViewMode = .agentChats
                    if let targetId {
                        controller.selectedOrcaSessionId = targetId
                        Task {
                            await controller.openThread(id: targetId, forceLoad: true)
                            controller.selectAgentTab(.diff)
                        }
                    }
                },
                PaletteCommand(id: "cmd-agent-terminal", label: "Open agent Terminal", hotkey: "T") {
                    controller.closePalette()
                    let targetId = (controller.activeThread?.summary.source == .orca ? controller.activeThread?.id : nil)
                        ?? controller.selectedOrcaSessionId
                        ?? controller.filteredOrcaSessions.first?.id
                        ?? controller.orcaSessions.first?.id
                    controller.selectAgentsView()
                    controller.orcaViewMode = .agentChats
                    if let targetId {
                        controller.selectedOrcaSessionId = targetId
                        Task {
                            await controller.openThread(id: targetId, forceLoad: true)
                            controller.selectAgentTab(.terminal)
                        }
                    }
                }
            ])
        }

        all.append(contentsOf: [
            PaletteCommand(id: "cmd-inbox", label: "Go to All Inbox", hotkey: "⌘1") {
                controller.closePalette()
                controller.selectInboxRoot()
            },
            PaletteCommand(id: "cmd-teams", label: "Go to Microsoft Teams", hotkey: "⌘2") {
                controller.closePalette()
                controller.selectTeamsView()
            },
            PaletteCommand(id: "cmd-outlook", label: "Go to Microsoft Outlook", hotkey: "⌘3") {
                controller.closePalette()
                controller.selectOutlookView()
            },
            PaletteCommand(id: "cmd-agents", label: "Go to Agents", hotkey: "⌘4") {
                controller.closePalette()
                controller.selectAgentsView()
            },
            PaletteCommand(id: "cmd-connections", label: "Manage Connections & Channels", hotkey: "⌘5") {
                controller.closePalette()
                controller.selectConnectionsView()
            },
        ])

        if hasActiveHumanThread {
            all.append(PaletteCommand(id: "cmd-handoff", label: "Hand off thread to Orca agent…", hotkey: "A") {
                controller.closePalette()
                controller.openAgentHandoff()
            })
        }

        if targetRow != nil {
            all.append(contentsOf: [
                PaletteCommand(id: "cmd-snooze", label: "Snooze selected conversation…", hotkey: "H") {
                    controller.closePalette()
                    controller.openSnoozePicker()
                },
                PaletteCommand(id: "cmd-quick-label", label: "Quick label selected conversation…", hotkey: "F") {
                    controller.closePalette()
                    controller.openQuickLabelPicker()
                },
                PaletteCommand(id: "cmd-unread", label: "Toggle read / unread", hotkey: "U") {
                    controller.closePalette()
                    Task { await controller.toggleUnread() }
                },
                PaletteCommand(id: "cmd-star", label: "Star / unstar selected", hotkey: "S") {
                    controller.closePalette()
                    Task { await controller.toggleStar() }
                },
                PaletteCommand(id: "cmd-done", label: "Mark done", hotkey: "E") {
                    controller.closePalette()
                    Task { await controller.markDone() }
                },
                PaletteCommand(id: "cmd-mute", label: "Mute selected conversation", hotkey: "L") {
                    controller.closePalette()
                    Task { await controller.snoozeLater() }
                },
            ])
        }

        if isOutlookTarget {
            all.append(contentsOf: [
                PaletteCommand(id: "cmd-outlook-forward", label: "Forward Outlook email…", hotkey: "⌘⇧F") {
                    controller.closePalette()
                    controller.openForwardCompose()
                },
                PaletteCommand(id: "cmd-outlook-archive", label: "Archive email in Outlook", hotkey: "⇧E") {
                    controller.closePalette()
                    Task { await controller.archiveOutlookEmail() }
                },
                PaletteCommand(id: "cmd-outlook-delete", label: "Delete email in Outlook", hotkey: "⌘⌫") {
                    controller.closePalette()
                    Task { await controller.deleteOutlookEmail() }
                },
            ])
        }

        if (controller.destination == .inbox && controller.openThreadId == nil) || controller.isSplitChannelDestination {
            all.append(PaletteCommand(id: "cmd-filter", label: "Filter current view", hotkey: "/") {
                controller.closePalette()
                controller.toggleInlineFilter()
            })
        }

        all.append(contentsOf: [
            PaletteCommand(id: "cmd-new-folder", label: "New label…", hotkey: "⌘⇧N") {
                controller.closePalette()
                controller.startNewLabel()
            },
            PaletteCommand(id: "cmd-catch-up", label: "Catch up on the last 24 hours", hotkey: "") {
                controller.closePalette()
                controller.openLastDayCatchUp()
            },
            PaletteCommand(id: "cmd-starred", label: "Go to Starred", hotkey: "") {
                controller.closePalette()
                controller.selectStarred()
            },
            PaletteCommand(id: "cmd-group-toggle", label: "Switch inbox grouping (\(controller.inboxGroupingMode == .bySource ? "Timeline" : "By Source"))", hotkey: "") {
                controller.closePalette()
                controller.selectInboxRoot()
                controller.inboxGroupingMode = (controller.inboxGroupingMode == .bySource) ? .chronological : .bySource
            },
            PaletteCommand(id: "cmd-orca-mode", label: "Switch Agents view (\(controller.orcaViewMode == .agentChats ? "Unified Flow" : "By Project"))", hotkey: "⌘⇧O") {
                controller.closePalette()
                controller.selectAgentsView()
                controller.toggleOrcaViewMode()
            },
            PaletteCommand(id: "cmd-sync", label: "Sync Orca, Teams & Outlook", hotkey: "⌘⇧R") {
                controller.closePalette()
                Task { await controller.syncAllNow() }
            },
            PaletteCommand(id: "cmd-undo", label: "Undo last action", hotkey: "Z") {
                controller.closePalette()
                Task { await controller.undoLastAction() }
            },
            PaletteCommand(id: "cmd-shortcuts", label: "Keyboard shortcuts", hotkey: "?") {
                controller.closePalette()
                controller.showShortcutsOverlay = true
            },
            PaletteCommand(id: "cmd-theme", label: "Toggle Light / Dark theme", hotkey: "⌘⇧D") {
                controller.closePalette()
                controller.toggleTheme()
            },
            PaletteCommand(id: "cmd-check-updates", label: "Check for updates (GitHub)", hotkey: "") {
                controller.closePalette()
                Task { await controller.checkForUpdates(userInitiated: true) }
            },
            PaletteCommand(id: "cmd-feedback", label: "Report issue / Send feedback (GitHub)…", hotkey: "") {
                controller.closePalette()
                controller.openGitHubFeedback()
            },
            PaletteCommand(id: "cmd-settings", label: "Settings", hotkey: "⌘,") {
                controller.closePalette()
                controller.selectSettingsView()
            }
        ] + controller.folders.map { folder in
            PaletteCommand(id: "cmd-folder-\(folder.id)", label: "Label: \(folder.name)", hotkey: "") {
                controller.closePalette()
                controller.selectFolder(folder.id)
            }
        })
        let q = controller.paletteQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.label.lowercased().contains(q) }
    }

    private var visibleThreadHits: [InboxRowSummary] {
        controller.paletteQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? [] : controller.paletteResults
    }

    private var totalSelectableCount: Int {
        visibleThreadHits.count + commands.count
    }

    private var clampedSelectionIndex: Int {
        guard totalSelectableCount > 0 else { return 0 }
        return max(0, min(totalSelectableCount - 1, controller.paletteSelectionIndex))
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.42 : 0.14)
                .ignoresSafeArea()
                .onTapGesture { controller.closePalette() }

            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14.5))
                        .foregroundStyle(p.faint)

                    TextField("Search conversations, projects, or commands…", text: $controller.paletteQuery)
                        .textFieldStyle(.plain)
                        .font(DreamFont.sans(15))
                        .foregroundStyle(p.text)
                        .focused($queryFocused)
                        .onChange(of: controller.paletteQuery) { _, _ in
                            Task { await controller.updatePaletteSearch() }
                        }
                        .onSubmit { executeSelected() }

                    Button { controller.closePalette() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 18)
                .frame(height: 52)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(p.line).frame(height: 1)
                }

                if visibleThreadHits.isEmpty && commands.isEmpty {
                    Text("No matching conversations or commands")
                        .font(DreamFont.sans(13))
                        .foregroundStyle(p.faint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 28)
                } else {
                    let estimatedHeight = CGFloat(visibleThreadHits.count * 38 + commands.count * 38)
                        + CGFloat((!visibleThreadHits.isEmpty ? 28 : 0) + (!visibleThreadHits.isEmpty && !commands.isEmpty ? 28 : 0) + 14)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                if !visibleThreadHits.isEmpty {
                                    sectionLabel("CONVERSATIONS")
                                    ForEach(Array(visibleThreadHits.enumerated()), id: \.element.id) { idx, row in
                                        let selected = idx == clampedSelectionIndex
                                        Button {
                                            openHit(row)
                                        } label: {
                                            HStack(spacing: 12) {
                                                SourceTile(source: row.source, harness: row.agentHarness, size: 18)
                                                Text(row.title)
                                                    .font(DreamFont.sans(13.5, weight: selected ? .medium : .regular))
                                                    .foregroundStyle(p.text)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(row.projectName ?? row.channelOrWorkspace ?? row.senderName)
                                                    .font(DreamFont.sans(12))
                                                    .foregroundStyle(p.faint)
                                                    .lineLimit(1)
                                            }
                                            .padding(.horizontal, 12)
                                            .frame(height: 36)
                                            .background(
                                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                    .fill(selected ? p.rowSelected : Color.clear)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                    .strokeBorder(selected ? p.line : Color.clear, lineWidth: 1)
                                            )
                                            .padding(.horizontal, 8)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                                        .id("palette-\(idx)")
                                    }
                                }

                                if !commands.isEmpty {
                                    if !visibleThreadHits.isEmpty {
                                        sectionLabel("COMMANDS")
                                    }
                                    ForEach(Array(commands.enumerated()), id: \.element.id) { idx, cmd in
                                        let combinedIndex = visibleThreadHits.count + idx
                                        let selected = combinedIndex == clampedSelectionIndex
                                        Button(action: cmd.run) {
                                            HStack(spacing: 12) {
                                                Text("›")
                                                    .font(DreamFont.sans(14, weight: .semibold))
                                                    .foregroundStyle(selected ? p.accent : p.faint)
                                                    .frame(width: 12)
                                                Text(cmd.label)
                                                    .font(DreamFont.sans(13.5, weight: selected ? .medium : .regular))
                                                    .foregroundStyle(p.text)
                                                Spacer()
                                                if !cmd.hotkey.isEmpty {
                                                    KeycapBadge(key: cmd.hotkey)
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .frame(height: 36)
                                            .background(
                                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                    .fill(selected ? p.rowSelected : Color.clear)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                                                    .strokeBorder(selected ? p.line : Color.clear, lineWidth: 1)
                                            )
                                            .padding(.horizontal, 8)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                                        .id("palette-\(combinedIndex)")
                                    }
                                }
                            }
                            .padding(.vertical, 6)
                        }
                        .onChange(of: clampedSelectionIndex) { _, nextIdx in
                            proxy.scrollTo("palette-\(nextIdx)", anchor: .center)
                        }
                    }
                    .frame(height: min(336, estimatedHeight))
                    .onChange(of: controller.paletteSelectionIndex) { _, raw in
                        if totalSelectableCount > 0 && raw >= totalSelectableCount {
                            controller.paletteSelectionIndex = totalSelectableCount - 1
                        }
                    }
                }

                HStack(spacing: 18) {
                    HStack(spacing: 5) {
                        Text("↑ ↓").foregroundStyle(p.dim)
                        Text("Move").foregroundStyle(p.faint)
                    }
                    HStack(spacing: 5) {
                        Text("↵").foregroundStyle(p.dim)
                        Text("Open").foregroundStyle(p.faint)
                    }
                    Spacer()
                }
                .font(DreamFont.sans(11.5))
                .padding(.horizontal, 18)
                .frame(height: 32)
                .overlay(alignment: .top) {
                    Rectangle().fill(p.line).frame(height: 1)
                }
            }
            .frame(width: 520)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 24, x: 0, y: 12)
            .padding(.top, 64)
        }
        .onAppear { queryFocused = true }
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title)
            .font(DreamFont.mono(9.5))
            .tracking(0.8)
            .foregroundStyle(p.faint)
            .padding(.horizontal, 18)
            .padding(.top, 8)
            .padding(.bottom, 4)
    }

    private func openHit(_ row: InboxRowSummary) {
        controller.jumpToThread(id: row.id)
    }

    private func executeSelected() {
        let idx = clampedSelectionIndex
        if idx < visibleThreadHits.count {
            openHit(visibleThreadHits[idx])
        } else if let cmd = commands[safe: idx - visibleThreadHits.count] {
            cmd.run()
        }
    }
}
