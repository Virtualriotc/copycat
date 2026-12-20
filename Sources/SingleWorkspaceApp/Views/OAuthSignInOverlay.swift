import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Anthropic-style calm OAuth 2.1 Sign-In Panel.
/// Always exposes the exact sign-in link (Copy + Open in browser again) and an instant Cancel button
/// so users whose SSO session lives in another browser/profile are never stuck waiting.
struct OAuthSignInOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @State private var copied = false

    var body: some View {
        ZStack {
            Color.black.opacity(p.isDark ? 0.48 : 0.18)
                .ignoresSafeArea()
                .onTapGesture {
                    // Don't accidentally dismiss on stray outside click; require explicit Cancel or Esc
                }

            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    CopycatMark(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Sign in with \(controller.m365Auth.serverName)")
                            .font(DreamFont.sans(15, weight: .semibold))
                            .foregroundStyle(p.text)
                        HStack(spacing: 6) {
                            CopycatSpinner(size: 11)
                            Text(controller.pendingOAuthURL == nil
                                 ? "Discovering OAuth 2.1 endpoints…"
                                 : "Waiting for browser authorization…")
                                .font(DreamFont.sans(12))
                                .foregroundStyle(p.dim)
                        }
                    }
                    Spacer()
                }

                Text("Your browser should open automatically. If your account is signed in on a different browser or profile, copy the link below and open it there — Copycat will finish connecting automatically.")
                    .font(DreamFont.sans(12.5))
                    .lineSpacing(3)
                    .foregroundStyle(p.dim)

                if let authURL = controller.pendingOAuthURL {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SIGN-IN LINK")
                            .font(DreamFont.mono(9.5, weight: .medium))
                            .tracking(0.8)
                            .foregroundStyle(p.faint)

                        HStack(spacing: 8) {
                            Text(authURL.absoluteString)
                                .font(DreamFont.mono(11))
                                .foregroundStyle(p.dim)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)

                            Button {
                                controller.copyPendingOAuthURL()
                                copied = true
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_800_000_000)
                                    await MainActor.run { copied = false }
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                        .font(.system(size: 10.5))
                                    Text(copied ? "Copied" : "Copy link")
                                        .font(DreamFont.sans(11.5, weight: .medium))
                                }
                                .foregroundStyle(copied ? p.success : p.text)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(p.appRaised)
                                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(p.lineStrong, lineWidth: 1))
                            }
                            .buttonStyle(.plain)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                        .padding(10)
                        .background(p.appSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))
                    }
                }

                HStack(spacing: 8) {
                    Button("Cancel") {
                        controller.cancelSignInM365()
                    }
                    .font(DreamFont.sans(12.5))
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .buttonStyle(.plain)

                    Spacer()

                    if controller.pendingOAuthURL != nil {
                        Button {
                            controller.reopenPendingOAuthURL()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 10.5))
                                Text("Open in browser")
                                    .font(DreamFont.sans(12.5, weight: .medium))
                            }
                            .foregroundStyle(p.primaryButtonFg)
                            .padding(.horizontal, 13)
                            .frame(height: 30)
                            .background(p.primaryButtonBg)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 2)
            }
            .padding(20)
            .frame(width: 490)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.lineStrong, lineWidth: 1))
            .shadow(color: p.paletteShadow.opacity(0.65), radius: 24, x: 0, y: 12)
        }
    }
}

/// Crisp keyboard shortcut reference overlay (toggled via `?`).
struct ShortcutsHelpOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    private let leftItems: [(String, String)] = [
        ("⌘K", "Search & commands"),
        ("C / ⌘N", "New message (Email / Teams)"),
        ("⌘⇧T", "New Orca worktree agent"),
        ("⌘⇧U", "Fluid UI & Maintainer Agent"),
        ("⌘1 – ⌘4", "Inbox · Teams · Outlook · Agents"),
        ("⌘5 / ⌘,", "Connections · Settings"),
        ("J / K / ↑↓", "Next / previous item"),
        ("/", "Filter current view"),
        ("↵ / Esc", "Open · Back / close"),
        ("⌘⇧N / ⌘⇧R", "New label · Sync workspace"),
        ("⌘⇧O / ⌘⇧D", "Agent layout · Light / Dark"),
        ("?", "Toggle keyboard shortcuts")
    ]

    private let rightItems: [(String, String)] = [
        ("A / ⌘⇧A", "Hand off to Orca agent"),
        ("D / T", "Agent Git Diff · Terminal"),
        ("⇧E / ⌘⌫", "Archive · Delete in Outlook"),
        ("⌘⇧F", "Forward Outlook email"),
        ("H", "Snooze until later"),
        ("F", "Quick label & auto-label"),
        ("U", "Toggle read / unread"),
        ("S", "Star / unstar"),
        ("R / ⌘↵", "Reply · Send (5s Undo)"),
        ("⌘⇧↵", "Send later"),
        ("E / L", "Mark done · Mute"),
        ("Z / ⌘Z", "Undo (5s outbox / triage)")
    ]

    var body: some View {
        ZStack {
            Color.black.opacity(p.isDark ? 0.45 : 0.16)
                .ignoresSafeArea()
                .onTapGesture { controller.showShortcutsOverlay = false }

            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Keyboard Shortcuts")
                        .font(DreamFont.sans(15, weight: .semibold))
                        .foregroundStyle(p.text)
                    Spacer()
                    Button {
                        controller.showShortcutsOverlay = false
                    } label: {
                        KeycapBadge(key: "ESC")
                    }
                    .buttonStyle(.plain)
                }

                HStack(alignment: .top, spacing: 26) {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(leftItems, id: \.0) { key, desc in
                            shortcutRow(key, desc)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(rightItems, id: \.0) { key, desc in
                            shortcutRow(key, desc)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(22)
            .frame(width: 684)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.lineStrong, lineWidth: 1))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 22, x: 0, y: 10)
        }
    }

    private func shortcutRow(_ key: String, _ desc: String) -> some View {
        HStack(spacing: 10) {
            KeycapBadge(key: key)
                .frame(minWidth: 74, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
            Text(desc)
                .font(DreamFont.sans(12.5))
                .foregroundStyle(p.dim)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
    }
}

/// Maps persisted folder color names (`slate`, `orange`, `blue`, `green`, `purple`, `amber`) to restrained Dream-compatible hues.
extension InboxFolder {
    func swatchColor(in palette: DreamPalette) -> Color {
        switch colorName {
        case "orange": palette.accent
        case "blue": Color(hex: 0x3B82F6)
        case "green": palette.success
        case "purple": Color(hex: 0x7C6CE6)
        case "amber": Color(hex: 0xD99018)
        default: palette.faint
        }
    }
}
