import AppKit
import SingleWorkspaceCore
import SwiftUI

// MARK: - 1. Time-Based Snooze Overlay (`H` key or Clock Button)

struct SnoozeOverlay: View {
    @Bindable var controller: WorkspaceController
    let targetRow: InboxRowSummary
    @Environment(\.dream) private var p
    @State private var hoveredId: String? = nil

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.44 : 0.14)
                .ignoresSafeArea()
                .onTapGesture { controller.closeSnoozePicker() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "clock")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(p.accent)
                    Text("Snooze until…")
                        .font(DreamFont.sans(14, weight: .semibold))
                        .foregroundStyle(p.text)
                    Spacer()
                    Button { controller.closeSnoozePicker() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                // Target summary context
                HStack(spacing: 7) {
                    SourceTile(source: targetRow.source, harness: targetRow.agentHarness, size: 14)
                    Text(targetRow.channelOrWorkspace ?? targetRow.senderName)
                        .font(DreamFont.sans(11.5, weight: .medium))
                        .foregroundStyle(p.dim)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(p.faint)
                    Text(targetRow.title)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.appSurface.opacity(0.7))
                .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }

                VStack(spacing: 2) {
                    ForEach(SnoozePreset.allCases) { preset in
                        let wake = preset.wakeDate()
                        let isHovered = hoveredId == preset.id
                        Button {
                            Task { await controller.snoozeThread(targetRow.id, preset: preset) }
                        } label: {
                            HStack(spacing: 10) {
                                KeycapBadge(key: preset.shortcutKey)
                                Text(preset.label)
                                    .font(DreamFont.sans(13, weight: .medium))
                                    .foregroundStyle(p.text)
                                Spacer()
                                Text(wake.formatted(date: .abbreviated, time: .shortened))
                                    .font(DreamFont.sans(11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(p.faint)
                            }
                            .padding(.horizontal, 12)
                            .frame(height: 36)
                            .background(isHovered ? p.wash : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(DreamPressButtonStyle(scale: 0.985))
                        .onHover { hoveredId = $0 ? preset.id : (hoveredId == preset.id ? nil : hoveredId) }
                    }

                    Divider().overlay(p.lineSubtle).padding(.vertical, 4).padding(.horizontal, 8)

                    let isMuteHovered = hoveredId == "mute"
                    Button {
                        controller.closeSnoozePicker()
                        Task { await controller.snoozeLater(threadId: targetRow.id) }
                    } label: {
                        HStack(spacing: 10) {
                            KeycapBadge(key: "L")
                            Image(systemName: "bell.slash")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.dim)
                            Text("Mute permanently")
                                .font(DreamFont.sans(13))
                                .foregroundStyle(p.dim)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 34)
                        .background(isMuteHovered ? p.wash : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DreamPressButtonStyle(scale: 0.985))
                    .onHover { hoveredId = $0 ? "mute" : (hoveredId == "mute" ? nil : hoveredId) }
                }
                .padding(8)
            }
            .frame(width: 360)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.55), radius: 22, x: 0, y: 12)
            .padding(.top, 84)
        }
    }
}

// MARK: - 2. Human ↔ Orca Agent Handoff Overlay (`A` key — Copycat's 100× Moat)

struct AgentHandoffOverlay: View {
    @Bindable var controller: WorkspaceController
    let sourceThread: ThreadDetail
    @Environment(\.dream) private var p

    enum HandoffTargetMode: String, CaseIterable, Identifiable {
        case existing = "Existing session"
        case newWorktree = "+ New worktree"
        var id: String { rawValue }
    }

    @State private var targetMode: HandoffTargetMode = .existing
    @State private var selectedAgentId: String = ""
    @State private var selectedRepoId: String = ""
    @State private var newWorktreeName: String = ""
    @State private var spawnAgentChoice: OrcaSpawnAgentChoice = .claude
    @State private var instructionText: String = ""
    @FocusState private var promptFocused: Bool

    private var availableAgents: [InboxRowSummary] {
        let active = controller.filteredOrcaSessions
        return active.isEmpty ? controller.orcaSessions : active
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.48 : 0.16)
                .ignoresSafeArea()
                .onTapGesture { controller.closeAgentHandoff() }

            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(spacing: 10) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(p.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Hand off to Orca Agent")
                            .font(DreamFont.sans(14.5, weight: .semibold))
                            .foregroundStyle(p.text)
                        Text("Links this \(sourceThread.summary.source.displayName) thread to a live coding agent.")
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                    }
                    Spacer()
                    Button { controller.closeAgentHandoff() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 14) {
                    // Source context pill
                    HStack(spacing: 8) {
                        SourceTile(source: sourceThread.summary.source, size: 16)
                        Text(sourceThread.summary.channelOrWorkspace ?? sourceThread.summary.senderName)
                            .font(DreamFont.sans(12, weight: .semibold))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                        Text("·")
                            .foregroundStyle(p.faint)
                        Text(sourceThread.summary.title)
                            .font(DreamFont.sans(12))
                            .foregroundStyle(p.dim)
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(p.appSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.lineSubtle, lineWidth: 1))

                    // Target mode switcher (`Existing session` vs `+ New worktree`)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(targetMode == .existing ? "TARGET AGENT SESSION" : "NEW ISOLATED ORCA WORKTREE")
                                .font(DreamFont.mono(9.5, weight: .medium))
                                .tracking(0.8)
                                .foregroundStyle(p.faint)
                            Spacer()
                            if !controller.orcaProjects.isEmpty {
                                HStack(spacing: 2) {
                                    ForEach(HandoffTargetMode.allCases) { mode in
                                        let active = targetMode == mode
                                        Button {
                                            targetMode = mode
                                        } label: {
                                            Text(mode.rawValue)
                                                .font(DreamFont.sans(11, weight: active ? .medium : .regular))
                                                .foregroundStyle(active ? p.text : p.dim)
                                                .padding(.horizontal, 8)
                                                .frame(height: 21)
                                                .background(active ? p.appRaised : Color.clear)
                                                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        }
                                        .buttonStyle(DreamPressButtonStyle(scale: 0.98))
                                    }
                                }
                                .padding(2)
                                .background(p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                            }
                        }

                        if targetMode == .newWorktree {
                            VStack(spacing: 8) {
                                HStack(spacing: 10) {
                                    Text("Project")
                                        .font(DreamFont.sans(12, weight: .medium))
                                        .foregroundStyle(p.faint)
                                        .frame(width: 56, alignment: .leading)
                                    Picker("", selection: $selectedRepoId) {
                                        ForEach(controller.orcaProjects) { repo in
                                            Text(repo.name).tag(repo.id)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                HStack(spacing: 10) {
                                    Text("Worktree")
                                        .font(DreamFont.sans(12, weight: .medium))
                                        .foregroundStyle(p.faint)
                                        .frame(width: 56, alignment: .leading)
                                    TextField("e.g. fix-oauth-refresh", text: $newWorktreeName)
                                        .textFieldStyle(.plain)
                                        .font(DreamFont.mono(12))
                                        .foregroundStyle(p.text)
                                        .padding(.horizontal, 8)
                                        .frame(height: 26)
                                        .background(p.appSurface)
                                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                                }
                                HStack(spacing: 10) {
                                    Text("Agent")
                                        .font(DreamFont.sans(12, weight: .medium))
                                        .foregroundStyle(p.faint)
                                        .frame(width: 56, alignment: .leading)
                                    HStack(spacing: 4) {
                                        ForEach(OrcaSpawnAgentChoice.allCases) { choice in
                                            let active = spawnAgentChoice == choice
                                            Button(choice.label) {
                                                spawnAgentChoice = choice
                                            }
                                            .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                                            .foregroundStyle(active ? p.accentText : p.dim)
                                            .padding(.horizontal, 8)
                                            .frame(height: 24)
                                            .background(active ? p.accentSoft : p.wash)
                                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                            .buttonStyle(DreamPressButtonStyle())
                                        }
                                    }
                                    Spacer()
                                }
                            }
                            .padding(10)
                            .background(p.appSurface.opacity(0.6))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.lineSubtle, lineWidth: 1))
                        } else if availableAgents.isEmpty {
                            Text("No live Orca agent terminals detected. Switch to \"+ New worktree\" or open Orca and press ⌘⇧R.")
                                .font(DreamFont.sans(12.5))
                                .foregroundStyle(p.dim)
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(p.appSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        } else {
                            ScrollView {
                                VStack(spacing: 3) {
                                    ForEach(availableAgents.prefix(8)) { agent in
                                        let active = selectedAgentId == agent.id
                                        Button {
                                            selectedAgentId = agent.id
                                        } label: {
                                            HStack(spacing: 9) {
                                                StatusGlyph(state: agent.agentState ?? .done, size: 8.5)
                                                Text(agent.projectName ?? "Orca")
                                                    .font(DreamFont.sans(12, weight: .medium))
                                                    .foregroundStyle(p.dim)
                                                Text("/")
                                                    .foregroundStyle(p.faint)
                                                Text(agent.title)
                                                    .font(DreamFont.sans(12.5, weight: active ? .semibold : .regular))
                                                    .foregroundStyle(p.text)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(agent.senderName)
                                                    .font(DreamFont.mono(10.5))
                                                    .foregroundStyle(p.faint)
                                                if active {
                                                    Image(systemName: "checkmark.circle.fill")
                                                        .font(.system(size: 13))
                                                        .foregroundStyle(p.accent)
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .frame(height: 32)
                                            .background(active ? p.rowSelected : Color.clear)
                                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                    .strokeBorder(active ? p.lineStrong : Color.clear, lineWidth: 1)
                                            )
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                                    }
                                }
                            }
                            .frame(maxHeight: 144)
                        }
                    }

                    // Editable instruction payload
                    VStack(alignment: .leading, spacing: 6) {
                        Text("PROMPT TO SEND")
                            .font(DreamFont.mono(9.5, weight: .medium))
                            .tracking(0.8)
                            .foregroundStyle(p.faint)

                        TextEditor(text: $instructionText)
                            .font(DreamFont.sans(13))
                            .foregroundStyle(p.text)
                            .scrollContentBackground(.hidden)
                            .focused($promptFocused)
                            .padding(8)
                            .frame(height: 132)
                            .background(p.appSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(promptFocused ? p.accent.opacity(0.55) : p.line, lineWidth: 1)
                            )
                    }

                    // Footer buttons
                    HStack(spacing: 10) {
                        Button("Cancel") {
                            controller.closeAgentHandoff()
                        }
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())

                        Spacer()

                        let hasPrompt = !instructionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        let canSend: Bool = {
                            guard hasPrompt else { return false }
                            if targetMode == .newWorktree {
                                return !selectedRepoId.isEmpty && !newWorktreeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            }
                            return !selectedAgentId.isEmpty && !controller.isSending(threadId: selectedAgentId)
                        }()
                        Button {
                            let prompt = instructionText
                            if targetMode == .newWorktree {
                                let repoId = selectedRepoId
                                let slug = newWorktreeName
                                let choice = spawnAgentChoice
                                let note = "From \(sourceThread.summary.source.displayName): \(sourceThread.summary.senderName)"
                                Task {
                                    await controller.spawnNewOrcaAgent(
                                        repoId: repoId,
                                        name: slug,
                                        agent: choice,
                                        prompt: prompt,
                                        comment: note,
                                        linkedHumanThreadId: sourceThread.id
                                    )
                                }
                            } else {
                                let agentId = selectedAgentId
                                Task {
                                    await controller.dispatchHandoffToAgent(
                                        humanThread: sourceThread,
                                        agentThreadId: agentId,
                                        prompt: prompt
                                    )
                                }
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: targetMode == .newWorktree ? "plus.square.on.square" : "paperplane.fill")
                                    .font(.system(size: 10.5))
                                Text(targetMode == .newWorktree ? "Launch Worktree ⌘↵" : "Send to Agent ⌘↵")
                                    .font(DreamFont.sans(12.5, weight: .medium))
                            }
                            .foregroundStyle(canSend ? p.primaryButtonFg : p.faint)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(canSend ? p.primaryButtonBg : p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(!canSend)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(18)
            }
            .frame(width: 530)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 26, x: 0, y: 14)
            .padding(.top, 56)
        }
        .onAppear {
            let visibleCandidates = Array(availableAgents.prefix(8))
            if let linked = sourceThread.summary.linkedThreadId,
               visibleCandidates.contains(where: { $0.id == linked }) {
                selectedAgentId = linked
            } else {
                selectedAgentId = visibleCandidates.first?.id ?? ""
            }
            selectedRepoId = controller.orcaProjects.first?.id ?? ""
            let rawSlug = sourceThread.summary.title
                .lowercased()
                .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            newWorktreeName = String(rawSlug.prefix(28))
            if availableAgents.isEmpty && !controller.orcaProjects.isEmpty {
                targetMode = .newWorktree
            }
            let latestExcerpt = sourceThread.messages.suffix(2)
                .map { "\($0.authorName): \($0.body)" }
                .joined(separator: "\n")
            let contextSource = sourceThread.summary.channelOrWorkspace ?? sourceThread.summary.senderName
            instructionText = """
            Context from \(sourceThread.summary.source.displayName) (\(contextSource) — \(sourceThread.summary.title)):
            \(latestExcerpt.prefix(700))

            Please investigate this and draft a concise status update I can reply with.
            """
            promptFocused = true
        }
    }
}

// MARK: - 3. Universal Quick Compose Overlay (`C` / `⌘N` — Email + Teams with 5s Undo Safety)

struct QuickComposeOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    @State private var showCC: Bool = false
    @State private var forwardTo: String = ""
    @State private var forwardSubject: String = ""
    @State private var forwardComment: String = ""
    @FocusState private var toFocused: Bool
    @FocusState private var bodyFocused: Bool

    private var isForwardMode: Bool { controller.forwardSourceThread != nil }
    private var draft: ComposeDraft { controller.composeDraft }

    private var teamsTargets: [InboxRowSummary] {
        controller.allWorkRows.filter { $0.source == .teams }
    }

    private var activeToBinding: Binding<String> {
        isForwardMode ? $forwardTo : $controller.composeDraft.to
    }

    private var activeSubjectBinding: Binding<String> {
        isForwardMode ? $forwardSubject : $controller.composeDraft.subject
    }

    private var activeBodyBinding: Binding<String> {
        isForwardMode ? $forwardComment : $controller.composeDraft.body
    }

    private var activeToText: String { isForwardMode ? forwardTo : draft.to }
    private var activeBodyText: String { isForwardMode ? forwardComment : draft.body }

    private var contactSuggestions: [ColleagueContact] {
        let activeInput: String
        if isForwardMode {
            activeInput = forwardTo
        } else if draft.channel == .teams && draft.teamsMode == .newDM {
            activeInput = draft.teamsDMRecipient
        } else {
            activeInput = draft.to
        }
        let q = activeInput.split(separator: ",").last.map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !q.isEmpty, !q.contains("@") else { return [] }
        return controller.knownContacts.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.email.localizedCaseInsensitiveContains(q)
        }.prefix(5).map { $0 }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.48 : 0.16)
                .ignoresSafeArea()
                .onTapGesture { controller.closeCompose() }

            VStack(alignment: .leading, spacing: 0) {
                // Header + segmented channel toggle
                HStack(spacing: 12) {
                    Text(isForwardMode ? "Forward Email" : "New Message")
                        .font(DreamFont.sans(14.5, weight: .semibold))
                        .foregroundStyle(p.text)

                    if !isForwardMode {
                        HStack(spacing: 2) {
                            ForEach(ComposeDraft.Channel.allCases) { ch in
                                let active = draft.channel == ch
                                Button {
                                    controller.composeDraft.channel = ch
                                } label: {
                                    HStack(spacing: 5) {
                                        SourceTile(source: ch == .outlook ? .outlook : .teams, size: 13)
                                        Text(ch.rawValue)
                                            .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
                                            .foregroundStyle(active ? p.text : p.dim)
                                    }
                                    .padding(.horizontal, 9)
                                    .frame(height: 23)
                                    .background(active ? p.appRaised : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                                }
                                .buttonStyle(DreamPressButtonStyle(scale: 0.98))
                            }
                        }
                        .padding(2)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }

                    Spacer()

                    Button { controller.closeCompose() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 10) {
                    if isForwardMode || draft.channel == .outlook {
                        // To row + CC toggle
                        HStack(spacing: 8) {
                            Text("To")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 48, alignment: .leading)
                            TextField("name@company.com (comma-separated)", text: activeToBinding)
                                .textFieldStyle(.plain)
                                .font(DreamFont.sans(13))
                                .foregroundStyle(p.text)
                                .focused($toFocused)
                                .onChange(of: activeToText) { _, val in
                                    let token = val.split(separator: ",").last.map { String($0).trimmingCharacters(in: .whitespaces) } ?? ""
                                    if token.count >= 2 && !token.contains("@") {
                                        controller.searchComposeContacts(query: token)
                                    }
                                }
                            if !isForwardMode && !showCC {
                                Button("CC") { showCC = true }
                                    .font(DreamFont.sans(11.5))
                                    .foregroundStyle(p.faint)
                                    .buttonStyle(DreamPressButtonStyle())
                            }
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }

                        if !contactSuggestions.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(contactSuggestions) { person in
                                        Button {
                                            applyContact(person)
                                        } label: {
                                            Text("\(person.name) · \(person.email)")
                                                .font(DreamFont.sans(11))
                                                .foregroundStyle(p.text)
                                                .lineLimit(1)
                                                .padding(.horizontal, 8)
                                                .frame(height: 22)
                                                .background(p.wash)
                                                .clipShape(Capsule())
                                        }
                                        .buttonStyle(DreamPressButtonStyle())
                                    }
                                }
                            }
                            .frame(height: 24)
                        }

                        if !isForwardMode && showCC {
                            HStack(spacing: 8) {
                                Text("CC")
                                    .font(DreamFont.sans(12, weight: .medium))
                                    .foregroundStyle(p.faint)
                                    .frame(width: 48, alignment: .leading)
                                TextField("Optional CC email addresses", text: $controller.composeDraft.cc)
                                    .textFieldStyle(.plain)
                                    .font(DreamFont.sans(13))
                                    .foregroundStyle(p.text)
                            }
                            .padding(.vertical, 6)
                            .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }
                        }

                        HStack(spacing: 8) {
                            Text("Subject")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 48, alignment: .leading)
                            TextField("Subject", text: activeSubjectBinding)
                                .textFieldStyle(.plain)
                                .font(DreamFont.sans(13, weight: .medium))
                                .foregroundStyle(p.text)
                                .disabled(isForwardMode)
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }
                    } else {
                        // Teams target: Existing chat/channel OR start a new 1:1 DM via `graphs__create_chat`
                        HStack(spacing: 8) {
                            Text("To")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 36, alignment: .leading)

                            if draft.teamsMode == .newDM {
                                TextField("colleague@company.com", text: $controller.composeDraft.teamsDMRecipient)
                                    .textFieldStyle(.plain)
                                    .font(DreamFont.sans(13))
                                    .foregroundStyle(p.text)
                                    .onChange(of: draft.teamsDMRecipient) { _, val in
                                        let token = val.trimmingCharacters(in: .whitespaces)
                                        if token.count >= 2 && !token.contains("@") {
                                            controller.searchComposeContacts(query: token)
                                        }
                                    }
                            } else if teamsTargets.isEmpty {
                                Text("Sync Microsoft Teams first in Connections")
                                    .font(DreamFont.sans(12.5))
                                    .foregroundStyle(p.faint)
                                Spacer()
                            } else {
                                Picker("", selection: $controller.composeDraft.teamsThreadId) {
                                    ForEach(teamsTargets) { row in
                                        Text(row.channelOrWorkspace ?? row.senderName).tag(row.id)
                                    }
                                }
                                .labelsHidden()
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }

                            HStack(spacing: 2) {
                                ForEach(ComposeDraft.TeamsMode.allCases) { m in
                                    let active = draft.teamsMode == m
                                    Button(m.rawValue) { controller.composeDraft.teamsMode = m }
                                        .font(DreamFont.sans(10.5, weight: active ? .medium : .regular))
                                        .foregroundStyle(active ? p.text : p.dim)
                                        .padding(.horizontal, 7)
                                        .frame(height: 21)
                                        .background(active ? p.appRaised : Color.clear)
                                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        .buttonStyle(DreamPressButtonStyle(scale: 0.98))
                                }
                            }
                            .padding(2)
                            .background(p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                        }
                        .padding(.vertical, 6)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }

                        if draft.teamsMode == .newDM && !contactSuggestions.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(contactSuggestions) { person in
                                        Button {
                                            controller.composeDraft.teamsDMRecipient = person.email
                                        } label: {
                                            Text("\(person.name) · \(person.email)")
                                                .font(DreamFont.sans(11))
                                                .foregroundStyle(p.text)
                                                .lineLimit(1)
                                                .padding(.horizontal, 8)
                                                .frame(height: 22)
                                                .background(p.wash)
                                                .clipShape(Capsule())
                                        }
                                        .buttonStyle(DreamPressButtonStyle())
                                    }
                                }
                            }
                            .frame(height: 24)
                        }
                    }

                    ZStack(alignment: .topLeading) {
                        TextEditor(text: activeBodyBinding)
                            .font(DreamFont.sans(13.5))
                            .foregroundStyle(p.text)
                            .scrollContentBackground(.hidden)
                            .focused($bodyFocused)
                            .frame(height: 168)
                            .padding(8)

                        if activeBodyText.isEmpty {
                            Text(isForwardMode ? "Optional note to include…" : (draft.channel == .outlook ? "Write your email…" : "Write a Teams message…"))
                                .font(DreamFont.sans(13.5))
                                .foregroundStyle(p.faint)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 10)
                                .allowsHitTesting(false)
                        }
                    }
                    .background(p.appSurface)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(bodyFocused ? p.accent.opacity(0.55) : p.line, lineWidth: 1)
                    )

                    HStack(spacing: 10) {
                        HStack(spacing: 5) {
                            Image(systemName: "shield.checkered")
                                .font(.system(size: 10.5))
                                .foregroundStyle(p.faint)
                            Text("5s Undo (Z) grace window before delivery")
                                .font(DreamFont.sans(11.5))
                                .foregroundStyle(p.faint)
                        }
                        Spacer()

                        let canSend: Bool = {
                            guard controller.m365Auth.signedIn else { return false }
                            if isForwardMode {
                                return forwardTo.contains("@")
                            }
                            guard !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                                return false
                            }
                            if draft.channel == .outlook {
                                return draft.to.contains("@")
                            }
                            if draft.teamsMode == .newDM {
                                return draft.teamsDMRecipient.contains("@")
                            }
                            return !draft.teamsThreadId.isEmpty && !controller.isSending(threadId: draft.teamsThreadId)
                        }()

                        if !isForwardMode && !draft.isEmpty {
                            Button("Discard") { controller.discardComposeDraft() }
                                .font(DreamFont.sans(12))
                                .foregroundStyle(p.dim)
                                .buttonStyle(DreamPressButtonStyle())
                                .help("Delete this draft. Esc keeps it")
                        }

                        Button {
                            sendAction()
                        } label: {
                            Text(isForwardMode ? "Forward ⌘↵" : "Send ⌘↵")
                                .font(DreamFont.sans(12.5, weight: .medium))
                                .foregroundStyle(canSend ? p.primaryButtonFg : p.faint)
                                .padding(.horizontal, 14)
                                .frame(height: 30)
                                .background(canSend ? p.primaryButtonBg : p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(!canSend)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.top, 4)
                }
                .padding(18)
            }
            .frame(width: 540)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 26, x: 0, y: 14)
            .padding(.top, 56)
        }
        .onAppear {
            if let fwd = controller.forwardSourceThread {
                let rawSubj = fwd.summary.title
                forwardSubject = rawSubj.lowercased().hasPrefix("fwd:") ? rawSubj : "Fwd: \(rawSubj)"
                forwardTo = ""
                forwardComment = ""
                toFocused = true
                bodyFocused = false
            } else {
                if !teamsTargets.contains(where: { $0.id == draft.teamsThreadId }) {
                    // Never point a written draft at someone else: if its chat is gone, the user picks again.
                    controller.composeDraft.teamsThreadId = draft.isEmpty ? (teamsTargets.first?.id ?? "") : ""
                }
                showCC = !draft.cc.isEmpty
                toFocused = (draft.channel == .outlook && draft.to.isEmpty)
                bodyFocused = !toFocused
            }
        }
    }

    private func applyContact(_ person: ColleagueContact) {
        if isForwardMode {
            var parts = forwardTo.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            if !parts.isEmpty { parts.removeLast() }
            parts.append(person.email)
            forwardTo = parts.joined(separator: ", ")
        } else {
            var parts = draft.to.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
            if !parts.isEmpty { parts.removeLast() }
            parts.append(person.email)
            controller.composeDraft.to = parts.joined(separator: ", ")
        }
    }

    private func sendAction() {
        if let fwd = controller.forwardSourceThread {
            let trimmedBody = forwardComment.trimmingCharacters(in: .whitespacesAndNewlines)
            let toList = forwardTo.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            controller.closeCompose()
            Task {
                await controller.forwardOutlookEmail(sourceThread: fwd, to: toList, comment: trimmedBody)
            }
            return
        }
        Task { await controller.sendComposeDraft() }
    }
}

// MARK: - 4. Spawn New Isolated Orca Worktree Agent (`⌘⇧T` or `+ New` in Agents)

struct NewOrcaAgentOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    @State private var selectedRepoId: String = ""
    @State private var worktreeName: String = ""
    @State private var agentChoice: OrcaSpawnAgentChoice = .claude
    @State private var promptText: String = ""
    @FocusState private var nameFocused: Bool
    @FocusState private var promptFocused: Bool

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.48 : 0.16)
                .ignoresSafeArea()
                .onTapGesture { controller.closeNewAgentModal() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "cpu")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(p.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("New Orca Worktree Agent")
                            .font(DreamFont.sans(14.5, weight: .semibold))
                            .foregroundStyle(p.text)
                        Text("Creates an isolated git worktree and starts your agent in its first terminal.")
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                    }
                    Spacer()
                    Button { controller.closeNewAgentModal() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 12) {
                    if controller.orcaProjects.isEmpty {
                        Text("No Orca repositories detected. Open Orca on your Mac and register a project first.")
                            .font(DreamFont.sans(12.5))
                            .foregroundStyle(p.dim)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(p.appSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else {
                        HStack(spacing: 10) {
                            Text("Project")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 64, alignment: .leading)
                            Picker("", selection: $selectedRepoId) {
                                ForEach(controller.orcaProjects) { repo in
                                    Text(repo.name).tag(repo.id)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 4)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }

                        HStack(spacing: 10) {
                            Text("Worktree")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 64, alignment: .leading)
                            TextField("e.g. fix-edge-caching", text: $worktreeName)
                                .textFieldStyle(.plain)
                                .font(DreamFont.mono(12.5))
                                .foregroundStyle(p.text)
                                .focused($nameFocused)
                        }
                        .padding(.vertical, 5)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }

                        HStack(spacing: 10) {
                            Text("Agent")
                                .font(DreamFont.sans(12, weight: .medium))
                                .foregroundStyle(p.faint)
                                .frame(width: 64, alignment: .leading)
                            HStack(spacing: 5) {
                                ForEach(OrcaSpawnAgentChoice.allCases) { choice in
                                    let active = agentChoice == choice
                                    Button(choice.label) {
                                        agentChoice = choice
                                    }
                                    .font(DreamFont.sans(12, weight: active ? .medium : .regular))
                                    .foregroundStyle(active ? p.accentText : p.dim)
                                    .padding(.horizontal, 9)
                                    .frame(height: 25)
                                    .background(active ? p.accentSoft : p.wash)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .buttonStyle(DreamPressButtonStyle())
                                }
                            }
                            Spacer()
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("INITIAL PROMPT")
                                .font(DreamFont.mono(9.5, weight: .medium))
                                .tracking(0.8)
                                .foregroundStyle(p.faint)

                            ZStack(alignment: .topLeading) {
                                TextEditor(text: $promptText)
                                    .font(DreamFont.sans(13))
                                    .foregroundStyle(p.text)
                                    .scrollContentBackground(.hidden)
                                    .focused($promptFocused)
                                    .frame(height: 120)
                                    .padding(8)

                                if promptText.isEmpty {
                                    Text("Describe the task, bug, or PR to work on…")
                                        .font(DreamFont.sans(13))
                                        .foregroundStyle(p.faint)
                                        .padding(.horizontal, 13)
                                        .padding(.vertical, 10)
                                        .allowsHitTesting(false)
                                }
                            }
                            .background(p.appSurface)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(promptFocused ? p.accent.opacity(0.55) : p.line, lineWidth: 1)
                            )
                        }
                    }

                    HStack(spacing: 10) {
                        Button("Cancel") {
                            controller.closeNewAgentModal()
                        }
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())

                        Spacer()

                        let canLaunch = !selectedRepoId.isEmpty && !worktreeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        Button {
                            let repoId = selectedRepoId
                            let slug = worktreeName
                            let choice = agentChoice
                            let brief = promptText
                            Task {
                                await controller.spawnNewOrcaAgent(
                                    repoId: repoId,
                                    name: slug,
                                    agent: choice,
                                    prompt: brief
                                )
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 9.5))
                                Text("Launch Agent ⌘↵")
                                    .font(DreamFont.sans(12.5, weight: .medium))
                            }
                            .foregroundStyle(canLaunch ? p.primaryButtonFg : p.faint)
                            .padding(.horizontal, 14)
                            .frame(height: 30)
                            .background(canLaunch ? p.primaryButtonBg : p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(!canLaunch)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.top, 2)
                }
                .padding(18)
            }
            .frame(width: 520)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 26, x: 0, y: 14)
            .padding(.top, 56)
        }
        .onAppear {
            selectedRepoId = controller.orcaProjects.first?.id ?? ""
            nameFocused = true
        }
    }
}

// MARK: - 5. Fluid UI Live Customizer & Local Maintainer Agent (`⌘⇧U`)

struct FluidUICustomizerOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    @State private var requestText: String = ""
    @State private var selectedAgent: OrcaSpawnAgentChoice = .claude
    @FocusState private var promptFocused: Bool

    private var hasCopycatRepoInOrca: Bool {
        controller.orcaProjects.contains {
            let n = $0.name.lowercased()
            let path = $0.path.lowercased()
            return n.contains("copycat") || n.contains("single-workspace") || path.contains("copycat") || path.contains("single-workspace")
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.48 : 0.16)
                .ignoresSafeArea()
                .onTapGesture { controller.closeFluidUICustomizer() }

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(p.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Fluid UI & Maintainer Agent")
                            .font(DreamFont.sans(14.5, weight: .semibold))
                            .foregroundStyle(p.text)
                        Text("Adapt Copycat live via ~/.config/copycat/ui.json — or hand deeper tweaks to your local coding agent.")
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                    }
                    Spacer()
                    Button { controller.closeFluidUICustomizer() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 13) {
                    // Live Accent Swatches
                    HStack(spacing: 10) {
                        Text("Accent")
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.dim)
                            .frame(width: 78, alignment: .leading)
                        HStack(spacing: 7) {
                            ForEach(FluidAccent.allCases) { accent in
                                let active = controller.fluidUI.accent == accent
                                Button {
                                    var next = controller.fluidUI
                                    next.accent = accent
                                    controller.applyFluidUI(next)
                                } label: {
                                    Circle()
                                        .fill(accent.colors(isDark: p.isDark).accent)
                                        .frame(width: 18, height: 18)
                                        .overlay(
                                            Circle()
                                                .strokeBorder(p.appRaised, lineWidth: active ? 2 : 0)
                                                .padding(2)
                                        )
                                        .overlay(
                                            Circle()
                                                .strokeBorder(active ? p.text : p.line, lineWidth: active ? 1.5 : 1)
                                        )
                                }
                                .buttonStyle(DreamPressButtonStyle(scale: 0.92))
                                .help(accent.label)
                            }
                        }
                        Spacer()
                        Button("Reset") {
                            controller.resetFluidUI()
                        }
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)
                        .buttonStyle(DreamPressButtonStyle())
                    }

                    // Live Segmented Pickers
                    tokenRow("Density") {
                        ForEach(FluidDensity.allCases) { d in
                            segChip(d.label, active: controller.fluidUI.density == d) {
                                var next = controller.fluidUI
                                next.density = d
                                controller.applyFluidUI(next)
                            }
                        }
                    }

                    tokenRow("Font") {
                        ForEach(FluidFontChoice.allCases) { f in
                            segChip(f.label, active: controller.fluidUI.fontFamily == f) {
                                var next = controller.fluidUI
                                next.fontFamily = f
                                controller.applyFluidUI(next)
                            }
                        }
                    }

                    tokenRow("Text Size") {
                        ForEach(FluidTextScale.allCases) { s in
                            segChip(s.label, active: controller.fluidUI.textScale == s) {
                                var next = controller.fluidUI
                                next.textScale = s
                                controller.applyFluidUI(next)
                            }
                        }
                    }

                    tokenRow("Corners") {
                        ForEach(FluidCornerStyle.allCases) { c in
                            segChip(c.label, active: controller.fluidUI.cornerStyle == c) {
                                var next = controller.fluidUI
                                next.cornerStyle = c
                                controller.applyFluidUI(next)
                            }
                        }
                    }

                    tokenRow("Sidebar") {
                        ForEach(FluidSidebarWidth.allCases) { w in
                            segChip(w.label, active: controller.fluidUI.sidebarWidth == w) {
                                var next = controller.fluidUI
                                next.sidebarWidth = w
                                controller.applyFluidUI(next)
                            }
                        }
                        segChip(
                            controller.fluidUI.translucentSidebar ? "Translucent" : "Solid",
                            active: controller.fluidUI.translucentSidebar
                        ) {
                            var next = controller.fluidUI
                            next.translucentSidebar.toggle()
                            controller.applyFluidUI(next)
                        }
                    }

                    Divider().overlay(p.lineSubtle)

                    // Plain-English Fluid UI / Local Maintainer Agent Request
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("DESCRIBE ANY UI TWEAK (INSTANT OR LOCAL MAINTAINER AGENT)")
                                .font(DreamFont.mono(9.5, weight: .medium))
                                .tracking(0.7)
                                .foregroundStyle(p.faint)
                            Spacer()
                            Button("Open ui.json") {
                                controller.fluidUI.saveToDisk()
                                NSWorkspace.shared.activateFileViewerSelecting([FluidUIConfig.configFileURL])
                            }
                            .font(DreamFont.mono(10))
                            .foregroundStyle(p.accentText)
                            .buttonStyle(DreamPressButtonStyle())
                        }

                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $requestText)
                                .font(DreamFont.sans(13))
                                .foregroundStyle(p.text)
                                .scrollContentBackground(.hidden)
                                .focused($promptFocused)
                                .frame(height: 82)
                                .padding(8)

                            if requestText.isEmpty {
                                Text("e.g. \"Compact rows, cobalt accent, sharp corners\" or \"Move timestamps left of badges and rebuild\"")
                                    .font(DreamFont.sans(12.5))
                                    .foregroundStyle(p.faint)
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 10)
                                    .allowsHitTesting(false)
                            }
                        }
                        .background(p.appSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(promptFocused ? p.accent.opacity(0.55) : p.line, lineWidth: 1)
                        )
                    }

                    HStack(spacing: 8) {
                        let hasPrompt = !requestText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

                        Button("Apply Live") {
                            let applied = controller.applyFluidPrompt(requestText)
                            if applied.isEmpty {
                                controller.showToast(ToastPayload(message: "Needs code edit — click Ask Maintainer Agent to apply locally"))
                            } else {
                                requestText = ""
                            }
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(hasPrompt ? p.text : p.faint)
                        .padding(.horizontal, 11)
                        .frame(height: 29)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(!hasPrompt)

                        Spacer()

                        if hasCopycatRepoInOrca {
                            Picker("", selection: $selectedAgent) {
                                ForEach(OrcaSpawnAgentChoice.allCases) { choice in
                                    Text(choice.label).tag(choice)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 106)
                        }

                        Button {
                            let req = requestText
                            let choice = selectedAgent
                            Task { await controller.launchMaintainerAgent(request: req, agent: choice) }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: hasCopycatRepoInOrca ? "cpu" : "doc.on.doc")
                                    .font(.system(size: 10.5))
                                Text(hasCopycatRepoInOrca ? "Ask Maintainer Agent ⌘↵" : "Copy Agent Prompt ⌘↵")
                                    .font(DreamFont.sans(12, weight: .medium))
                            }
                            .foregroundStyle(hasPrompt ? p.primaryButtonFg : p.faint)
                            .padding(.horizontal, 13)
                            .frame(height: 29)
                            .background(hasPrompt ? p.primaryButtonBg : p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(!hasPrompt)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                }
                .padding(18)
            }
            .frame(width: 560)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 26, x: 0, y: 14)
            .padding(.top, 52)
        }
        .onAppear { promptFocused = true }
    }

    private func tokenRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(DreamFont.sans(12, weight: .medium))
                .foregroundStyle(p.dim)
                .frame(width: 78, alignment: .leading)
            HStack(spacing: 4) {
                content()
            }
            Spacer()
        }
    }

    private func segChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(DreamFont.sans(11.5, weight: active ? .medium : .regular))
            .foregroundStyle(active ? p.accentText : p.dim)
            .padding(.horizontal, 9)
            .frame(height: 24)
            .background(active ? p.accentSoft : p.wash)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .buttonStyle(DreamPressButtonStyle(scale: 0.97))
    }
}
