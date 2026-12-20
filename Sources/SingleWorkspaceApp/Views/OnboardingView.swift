import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Calm, skippable first-run onboarding guide designed for public open-source users.
/// Auto-detects local Orca runtime, lets users connect any OAuth 2.1 Microsoft 365 MCP server,
/// and clearly explains zero-auto-send and local-first privacy guarantees.
struct OnboardingView: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                // Header
                HStack(alignment: .center, spacing: 14) {
                    CopycatMark(size: 36)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Welcome to Copycat")
                            .font(DreamFont.sans(21, weight: .semibold))
                            .tracking(-0.4)
                            .foregroundStyle(p.text)
                        Text("One calm native macOS inbox for your coding agents, Microsoft Teams, and Outlook.")
                            .font(DreamFont.sans(13.5))
                            .foregroundStyle(p.dim)
                    }
                    Spacer()
                    Button("Skip") {
                        controller.completeOnboarding()
                    }
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(p.faint)
                    .buttonStyle(.plain)
                }

                // Step 1: Local Orca Agents
                stepCard(
                    number: "1",
                    title: "Orca Live Coding Agents",
                    subtitle: "Groups your live Antigravity, Claude, and Codex terminals by project."
                ) {
                    HStack(spacing: 12) {
                        SourceTile(source: .orca, harness: .antigravity, size: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 7) {
                                Circle()
                                    .fill(controller.orcaRuntimeConnected ? p.success : p.faint.opacity(0.45))
                                    .frame(width: 6, height: 6)
                                Text(controller.orcaRuntimeConnected ? "Connected locally" : "Orca not detected")
                                    .font(DreamFont.sans(13, weight: .medium))
                                    .foregroundStyle(p.text)
                            }
                            Text(controller.orcaRuntimeConnected
                                 ? controller.orcaStatusNote
                                 : "Open Orca on your Mac and click Refresh — or skip and use Teams & Outlook alone.")
                                .font(DreamFont.sans(12))
                                .foregroundStyle(p.dim)
                        }
                        Spacer()
                        Button("Refresh") {
                            Task { await controller.syncOrcaLive(silent: false) }
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.text)
                        .padding(.horizontal, 11)
                        .frame(height: 28)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(.plain)
                    }
                }

                // Step 2: Teams & Outlook via auto-detected or custom OAuth 2.1 MCP server
                stepCard(
                    number: "2",
                    title: "Teams & Outlook (Auto-Detected MCP)",
                    subtitle: "Automatically finds your existing MCP server from Claude Code, Claude Desktop, Cursor, Codex, or Antigravity — or paste any URL."
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        if !controller.discoveredMCPServers.isEmpty {
                            HStack(spacing: 6) {
                                Text("Detected:")
                                    .font(DreamFont.sans(11.5))
                                    .foregroundStyle(p.faint)
                                ForEach(controller.discoveredMCPServers.prefix(4)) { server in
                                    let active = controller.mcpServerURLInput == server.url
                                    Button {
                                        if controller.m365Auth.signedIn,
                                           server.url != controller.m365Auth.configuredURL,
                                           (!controller.scheduledMessages.isEmpty || !controller.pendingSends.isEmpty) {
                                            let alert = NSAlert()
                                            alert.messageText = "Switch MCP server and sign out?"
                                            alert.informativeText = "Switching servers signs out of your current Microsoft 365 session and clears scheduled messages and cached drafts."
                                            alert.addButton(withTitle: "Switch Server")
                                            alert.addButton(withTitle: "Cancel")
                                            guard alert.runModal() == .alertFirstButtonReturn else { return }
                                        }
                                        Task { await controller.selectDiscoveredMCPServer(server) }
                                    } label: {
                                        HStack(spacing: 5) {
                                            if active {
                                                Circle().fill(p.accent).frame(width: 5, height: 5)
                                            }
                                            Text(server.name)
                                                .font(DreamFont.mono(11, weight: active ? .medium : .regular))
                                                .foregroundStyle(active ? p.text : p.dim)
                                        }
                                        .padding(.horizontal, 8)
                                        .frame(height: 22)
                                        .background(active ? p.washStrong : p.wash)
                                        .clipShape(Capsule())
                                    }
                                    .buttonStyle(.plain)
                                    .help("\(server.url) (\(server.detectedFrom))")
                                }
                                Spacer()
                            }
                        }

                        HStack(spacing: 8) {
                            TextField("https://your-mcp-server.example.com/mcp", text: $controller.mcpServerURLInput)
                                .textFieldStyle(.plain)
                                .font(DreamFont.mono(12))
                                .foregroundStyle(p.text)
                                .padding(.horizontal, 11)
                                .frame(height: 32)
                                .background(p.appSurface)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(p.line, lineWidth: 1))

                            if controller.m365Auth.signedIn {
                                HStack(spacing: 6) {
                                    Circle().fill(p.success).frame(width: 6, height: 6)
                                    Text("Connected")
                                        .font(DreamFont.sans(12, weight: .medium))
                                        .foregroundStyle(p.success)
                                }
                                .padding(.horizontal, 10)
                                .frame(height: 32)
                                .background(p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            } else {
                                Button {
                                    Task { await controller.signInM365() }
                                } label: {
                                    Text(controller.isSigningInM365
                                         ? "Opening browser…"
                                         : (controller.m365Auth.configuredURL.isEmpty ? "Sign in" : "Sign in with \(controller.m365Auth.serverName)"))
                                        .font(DreamFont.sans(12.5, weight: .medium))
                                        .foregroundStyle(p.primaryButtonFg)
                                        .padding(.horizontal, 14)
                                        .frame(height: 32)
                                        .background(p.primaryButtonBg)
                                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                                .buttonStyle(.plain)
                                .fixedSize(horizontal: true, vertical: false)
                                .disabled(controller.isSigningInM365)
                            }
                        }

                        Text("Tokens stay in your macOS Keychain. You can change or disconnect your server anytime in Connections.")
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(p.faint)
                    }
                }

                // Step 3: Trust & Keyboard Guarantees
                stepCard(
                    number: "3",
                    title: "Built for Calm Speed & Privacy",
                    subtitle: "Zero Electron, zero cloud proxy, and strict human-in-the-loop safety."
                ) {
                    VStack(alignment: .leading, spacing: 8) {
                        guaranteeRow("lock.shield", "Zero auto-send: every Teams, Outlook, or agent reply requires your click or ⌘↵ (with a 5s Undo grace window on Teams & Outlook).")
                        guaranteeRow("internaldrive", "Local-first SQLite WAL + FTS5 index stored strictly on your Mac for instant ⌘K search.")
                        guaranteeRow("keyboard", "Navigate anywhere with J / K, ⌘K search, ⌘⇧O agent view, E done, L mute, and Z undo.")
                    }
                }

                // Primary CTA
                HStack {
                    Spacer()
                    Button {
                        controller.completeOnboarding()
                    } label: {
                        Text("Open Copycat")
                            .font(DreamFont.sans(13, weight: .medium))
                            .foregroundStyle(p.primaryButtonFg)
                            .padding(.horizontal, 18)
                            .frame(height: 34)
                            .background(p.primaryButtonBg)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: 660, alignment: .leading)
            .padding(.horizontal, 36)
            .padding(.vertical, 32)
            .frame(maxWidth: .infinity)
        }
        .background(p.appBg)
    }

    private func stepCard<Content: View>(
        number: String,
        title: String,
        subtitle: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(number)
                    .font(DreamFont.mono(11, weight: .medium))
                    .foregroundStyle(p.accentText)
                    .frame(width: 20, height: 20)
                    .background(p.accentSoft)
                    .clipShape(Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DreamFont.sans(14, weight: .medium))
                        .foregroundStyle(p.text)
                    Text(subtitle)
                        .font(DreamFont.sans(12.5))
                        .foregroundStyle(p.dim)
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(p.appBg)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }

    private func guaranteeRow(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundStyle(p.faint)
                .frame(width: 16, height: 18)
            Text(text)
                .font(DreamFont.sans(12.5))
                .foregroundStyle(p.dim)
        }
    }
}
