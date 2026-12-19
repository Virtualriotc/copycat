import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Compact, zero-bloat native macOS Menu Bar popover (`cat.fill`).
/// Surfaces next meeting (with 1-click Join ↗) + top 5 high-signal items awaiting reply with 1-click Open / Done.
struct MenuBarPopoverView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.openWindow) private var openWindow

    private var p: DreamPalette { DreamPalette.forMode(controller.themeMode, fluid: controller.fluidUI) }

    private var topUrgentRows: [InboxRowSummary] {
        Array(
            controller.inboxRowsPool
                .filter { $0.bucket == .needsYou || $0.agentState == .blocked }
                .prefix(5)
        )
    }

    private var nothingConnected: Bool {
        !controller.m365Auth.signedIn && !controller.orcaRuntimeConnected && controller.allWorkRows.isEmpty
    }

    private var emptyStateDetail: String {
        if nothingConnected { return "Connect Teams, Outlook or Orca in Copycat." }
        if controller.activeOrcaAttentionCount > 0 {
            return controller.activeOrcaAttentionCount == 1
                ? "1 agent active in background."
                : "\(controller.activeOrcaAttentionCount) agents active in background."
        }
        return "Everything awaiting your reply is clear."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack(spacing: 8) {
                CopycatMark(size: 18)
                Text("Copycat")
                    .font(DreamFont.sans(13.5, weight: .semibold))
                    .foregroundStyle(p.text)
                if controller.needsYouCount > 0 {
                    Text(controller.needsYouCount == 1 ? "1 needs reply" : "\(controller.needsYouCount) need reply")
                        .font(DreamFont.sans(11, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(p.accentText)
                        .padding(.horizontal, 6)
                        .frame(height: 18)
                        .background(p.accentSoft)
                        .clipShape(Capsule())
                }
                Spacer()
                Button {
                    Task { await controller.syncAllNow() }
                } label: {
                    Image(systemName: controller.syncHasProblem ? "exclamationmark.arrow.circlepath" : "arrow.clockwise")
                        .font(.system(size: 11.5))
                        .foregroundStyle(controller.isSyncing ? p.accent : (controller.syncHasProblem ? p.danger : p.dim))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(DreamPressButtonStyle())
                .help(controller.syncStatusHelp)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

            // Up Next Meeting Strip
            if let meeting = controller.nextUpcomingMeeting {
                HStack(spacing: 8) {
                    Image(systemName: "video.fill")
                        .font(.system(size: 10.5))
                        .foregroundStyle(p.brandTeams)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(meeting.subject)
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                        Text(controller.shortMeetingCountdown(for: meeting))
                            .font(DreamFont.sans(11))
                            .monospacedDigit()
                            .foregroundStyle(p.faint)
                    }
                    Spacer()
                    if let url = SafeURL.httpURL(from: meeting.joinUrl) {
                        Button("Join ↗") {
                            NSWorkspace.shared.open(url)
                        }
                        .font(DreamFont.sans(11, weight: .medium))
                        .foregroundStyle(p.primaryButtonFg)
                        .padding(.horizontal, 9)
                        .frame(height: 22)
                        .background(p.primaryButtonBg)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(p.appSurface)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
            }

            // Top Needs-Reply Queue
            if topUrgentRows.isEmpty {
                VStack(spacing: 6) {
                    Text(nothingConnected ? "Nothing connected yet" : "Inbox Zero")
                        .font(DreamFont.sans(13.5, weight: .semibold))
                        .foregroundStyle(p.text)
                    Text(emptyStateDetail)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.faint)
                        .multilineTextAlignment(.center)
                }
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
            } else {
                VStack(spacing: 1) {
                    ForEach(topUrgentRows) { row in
                        HStack(spacing: 9) {
                            SourceTile(source: row.source, harness: row.agentHarness, size: 18)
                            VStack(alignment: .leading, spacing: 1.5) {
                                Text(popoverRowTitle(row))
                                    .font(DreamFont.sans(12, weight: .medium))
                                    .foregroundStyle(p.text)
                                    .lineLimit(1)
                                Text(row.preview.isEmpty ? row.title : row.preview)
                                    .font(DreamFont.sans(11))
                                    .foregroundStyle(p.faint)
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            Button {
                                // Keep Menu Bar popover Done local-only (no visible 5s Undo banner inside the popover).
                                Task { await controller.markDone(threadId: row.id, allowRemoteArchive: false) }
                            } label: {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(p.dim)
                                    .frame(width: 22, height: 22)
                                    .background(p.wash)
                                    .clipShape(Circle())
                            }
                            .buttonStyle(DreamPressButtonStyle())
                            .help("Mark done")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            openMainWindowAndSelect(row)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            // Footer
            HStack(spacing: 8) {
                Button("Open Copycat") {
                    activateMainWindow()
                }
                .font(DreamFont.sans(12, weight: .medium))
                .foregroundStyle(p.text)
                .buttonStyle(DreamPressButtonStyle())

                Spacer()

                Button("New ⌘N") {
                    activateMainWindow()
                    guard !controller.isOAuthModalVisible else { return }
                    controller.openCompose()
                }
                .font(DreamFont.sans(11.5))
                .foregroundStyle(p.dim)
                .buttonStyle(DreamPressButtonStyle())

                Text("·").foregroundStyle(p.faint)

                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .font(DreamFont.sans(11.5))
                .foregroundStyle(p.faint)
                .buttonStyle(DreamPressButtonStyle())
            }
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(p.appSurface)
            .overlay(alignment: .top) { Rectangle().fill(p.line).frame(height: 1) }
        }
        .frame(width: 336)
        .background(p.appBg)
        .environment(\.dream, p)
        .preferredColorScheme(p.isDark ? .dark : .light)
    }

    private func activateMainWindow() {
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            NSApp.windows.first(where: { $0.canBecomeMain })?.makeKeyAndOrderFront(nil)
        }
    }

    private func popoverRowTitle(_ row: InboxRowSummary) -> String {
        if row.source == .orca {
            return row.projectName ?? row.senderName
        }
        if row.recipientType == "channel" {
            let channelLabel = row.channelOrWorkspace ?? row.title
            if let team = row.projectName, !team.isEmpty, !channelLabel.contains(team) {
                return "\(channelLabel) · \(team)"
            }
            return channelLabel
        }
        return row.channelOrWorkspace ?? row.senderName
    }

    private func openMainWindowAndSelect(_ row: InboxRowSummary) {
        activateMainWindow()
        guard !controller.isOAuthModalVisible else { return }
        controller.jumpToThread(id: row.id)
    }
}
