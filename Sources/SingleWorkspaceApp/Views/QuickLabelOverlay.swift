import SingleWorkspaceCore
import SwiftUI

/// Gmail-speed floating Quick Label Picker (`F` key or hover tag icon).
/// Supports type-to-filter, instant create-on-Enter, smart local AI suggestions,
/// and 1-click "Always auto-label future messages from <Sender / Chat / Project>" memory.
struct QuickLabelOverlay: View {
    @Bindable var controller: WorkspaceController
    let targetRow: InboxRowSummary
    @Environment(\.dream) private var p

    @State private var query: String = ""
    @State private var rememberForFuture: Bool = true
    @FocusState private var inputFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingFolders: [InboxFolder] {
        guard !trimmedQuery.isEmpty else { return controller.folders }
        return controller.folders.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var exactFolderMatch: Bool {
        !trimmedQuery.isEmpty && controller.folders.contains { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    private var suggestions: [String] {
        guard trimmedQuery.isEmpty else { return [] }
        return SmartLabelEngine.suggestLabels(for: targetRow, existingFolders: controller.folders)
    }

    private var ruleCandidate: SmartLabelEngine.RuleCandidate? {
        SmartLabelEngine.recommendedRule(for: targetRow)
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.42 : 0.14)
                .ignoresSafeArea()
                .onTapGesture { controller.closeQuickLabelPicker() }

            VStack(alignment: .leading, spacing: 0) {
                // Header + search/create field
                HStack(spacing: 10) {
                    Image(systemName: "tag")
                        .font(.system(size: 13))
                        .foregroundStyle(p.accent)
                    TextField("Add or create label…", text: $query)
                        .textFieldStyle(.plain)
                        .font(DreamFont.sans(14))
                        .foregroundStyle(p.text)
                        .focused($inputFocused)
                        .onChange(of: query) { _, _ in
                            controller.quickLabelSelectedIndex = 0
                        }
                        .onSubmit { submitPrimaryAction() }
                    Button { controller.closeQuickLabelPicker() } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(DreamPressButtonStyle())
                }
                .padding(.horizontal, 16)
                .frame(height: 46)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(p.line).frame(height: 1)
                }

                // Target conversation context line
                HStack(spacing: 7) {
                    SourceTile(source: targetRow.source, harness: targetRow.agentHarness, size: 14)
                    Text(targetRow.projectName ?? targetRow.channelOrWorkspace ?? targetRow.senderName)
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
                .overlay(alignment: .bottom) {
                    Rectangle().fill(p.lineSubtle).frame(height: 1)
                }

                // Scrollable Labels & Smart Suggestions (bounded height for 580pt min window)
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            if !matchingFolders.isEmpty {
                                Text("YOUR LABELS")
                                    .font(DreamFont.mono(9.5, weight: .medium))
                                    .tracking(0.8)
                                    .foregroundStyle(p.faint)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 8)
                                    .padding(.bottom, 2)

                                let clampedIdx = max(0, min(matchingFolders.count - 1, controller.quickLabelSelectedIndex))
                                ForEach(Array(matchingFolders.enumerated()), id: \.element.id) { idx, folder in
                                    let assigned = targetRow.folderId == folder.id
                                    let highlighted = idx == clampedIdx
                                    Button {
                                        Task {
                                            await controller.applyQuickLabel(
                                                row: targetRow,
                                                folderId: assigned ? nil : folder.id,
                                                rememberRule: !assigned && rememberForFuture
                                            )
                                        }
                                    } label: {
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(folder.swatchColor(in: p))
                                                .frame(width: 8, height: 8)
                                            Text(folder.name)
                                                .font(DreamFont.sans(13, weight: (assigned || highlighted) ? .medium : .regular))
                                                .foregroundStyle(p.text)
                                            Spacer()
                                            if assigned {
                                                Image(systemName: "checkmark")
                                                    .font(.system(size: 11, weight: .semibold))
                                                    .foregroundStyle(p.accent)
                                            }
                                        }
                                        .padding(.horizontal, 12)
                                        .frame(height: 33)
                                        .background(
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .fill(highlighted ? p.rowSelected : (assigned ? p.wash : Color.clear))
                                        )
                                        .padding(.horizontal, 8)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                                    .id("ql-\(idx)")
                                }
                            }

                        if !trimmedQuery.isEmpty && !exactFolderMatch {
                            Button {
                                let name = trimmedQuery
                                Task {
                                    await controller.createAndApplyQuickLabel(
                                        row: targetRow,
                                        name: name,
                                        rememberRule: rememberForFuture
                                    )
                                }
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundStyle(p.accent)
                                    Text("Create \"\(trimmedQuery)\" & apply")
                                        .font(DreamFont.sans(13, weight: .medium))
                                        .foregroundStyle(p.text)
                                    Spacer()
                                    if matchingFolders.isEmpty {
                                        KeycapBadge(key: "↵")
                                    }
                                }
                                .padding(.horizontal, 12)
                                .frame(height: 34)
                                .background(p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(DreamPressButtonStyle(scale: 0.99))
                            .padding(.horizontal, 8)
                            .padding(.top, 6)
                        }

                    if !suggestions.isEmpty {
                        Text("SUGGESTED LABELS")
                            .font(DreamFont.mono(9.5, weight: .medium))
                            .tracking(0.8)
                            .foregroundStyle(p.faint)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 4)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(suggestions, id: \.self) { label in
                                    Button {
                                        Task {
                                            await controller.createAndApplyQuickLabel(
                                                row: targetRow,
                                                name: label,
                                                rememberRule: rememberForFuture
                                            )
                                        }
                                    } label: {
                                        HStack(spacing: 5) {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 10))
                                                .foregroundStyle(p.accent)
                                            Text(label)
                                                .font(DreamFont.sans(12, weight: .medium))
                                                .foregroundStyle(p.text)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 9)
                                        .frame(height: 26)
                                        .background(p.wash)
                                        .clipShape(Capsule())
                                        .overlay(Capsule().strokeBorder(p.line, lineWidth: 1))
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.bottom, 6)
                    }

                    if targetRow.folderId != nil {
                        Button {
                            Task {
                                await controller.applyQuickLabel(row: targetRow, folderId: nil, rememberRule: false)
                            }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "xmark.circle")
                                    .font(.system(size: 12))
                                Text("Remove current label")
                                    .font(DreamFont.sans(12))
                            }
                            .foregroundStyle(p.faint)
                            .padding(.horizontal, 16)
                            .frame(height: 30)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.bottom, 6)
                }
                .onChange(of: controller.quickLabelSelectedIndex) { _, nextIdx in
                    let clamped = max(0, min(matchingFolders.count - 1, nextIdx))
                    proxy.scrollTo("ql-\(clamped)", anchor: .center)
                }
                }
                .frame(maxHeight: 240)

                // Gmail-style Auto-Remember toggle
                if let candidate = ruleCandidate {
                    Button {
                        rememberForFuture.toggle()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: rememberForFuture ? "checkmark.square.fill" : "square")
                                .font(.system(size: 13))
                                .foregroundStyle(rememberForFuture ? p.accent : p.faint)
                            Text("Auto-label future messages from \(candidate.displayLabel)")
                                .font(DreamFont.sans(12))
                                .foregroundStyle(p.dim)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .frame(height: 38)
                        .background(p.appSurface)
                        .overlay(alignment: .top) {
                            Rectangle().fill(p.line).frame(height: 1)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 400)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 22, x: 0, y: 12)
            .padding(.top, 78)
        }
        .onChange(of: controller.quickLabelSelectedIndex) { _, newVal in
            let maxIdx = max(0, matchingFolders.count - 1)
            if newVal > maxIdx {
                controller.quickLabelSelectedIndex = maxIdx
            }
        }
        .onAppear { inputFocused = true }
    }

    private func submitPrimaryAction() {
        // Select top matching existing label first (prevents creating duplicate "arch" when "Architecture" matches!)
        if !matchingFolders.isEmpty {
            let clamped = max(0, min(matchingFolders.count - 1, controller.quickLabelSelectedIndex))
            let picked = matchingFolders[clamped]
            let assigned = targetRow.folderId == picked.id
            Task {
                await controller.applyQuickLabel(
                    row: targetRow,
                    folderId: assigned ? nil : picked.id,
                    rememberRule: !assigned && rememberForFuture
                )
            }
        } else if !trimmedQuery.isEmpty {
            let name = trimmedQuery
            Task {
                await controller.createAndApplyQuickLabel(row: targetRow, name: name, rememberRule: rememberForFuture)
            }
        }
    }
}
