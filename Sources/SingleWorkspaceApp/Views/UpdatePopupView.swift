import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Calm, non-blocking floating update popup anchored cleanly at the bottom-right corner.
/// Never steals keyboard focus from an active composer and supports 1-click Update & Relaunch.
struct UpdatePopupView: View {
    @Bindable var controller: WorkspaceController
    let update: AppUpdateInfo
    @Environment(\.dream) private var p

    private var isInstalling: Bool {
        controller.updateProgress != nil && controller.updateProgress != .checking
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                CopycatMark(size: 24)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(update.title)
                            .font(DreamFont.sans(13.5, weight: .semibold))
                            .foregroundStyle(p.text)
                            .lineLimit(1)
                    }
                    Text(update.badgeLabel)
                        .font(DreamFont.mono(10.5, weight: .medium))
                        .foregroundStyle(p.accentText)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if !isInstalling {
                    Button {
                        controller.dismissUpdatePopupForLater()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(p.faint)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .help("Dismiss for now")
                    .accessibilityLabel("Dismiss update popup")
                }
            }

            if !update.headlines.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(Array(update.headlines.prefix(3).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 7) {
                            Circle()
                                .fill(p.faint.opacity(0.65))
                                .frame(width: 4, height: 4)
                                .padding(.top, 6)
                            Text(line)
                                .font(DreamFont.sans(12))
                                .foregroundStyle(p.dim)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(p.appSurface)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(p.lineSubtle, lineWidth: 1)
                )
            }

            if let progress = controller.updateProgress, progress != .checking {
                HStack(spacing: 8) {
                    CopycatSpinner(size: 13)
                    Text(progress.label)
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.text)
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(p.accentSoft)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let err = controller.updateErrorMessage {
                Text(err)
                    .font(DreamFont.sans(11.5))
                    .foregroundStyle(p.danger)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(p.dangerSoft)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            HStack(spacing: 8) {
                Button {
                    if update.strategy.isOneClickInstallable {
                        Task { await controller.installAvailableUpdate() }
                    } else if let safe = SafeURL.httpURL(from: update.htmlURL.absoluteString) {
                        NSWorkspace.shared.open(safe)
                        controller.dismissUpdatePopupForLater()
                    }
                } label: {
                    HStack(spacing: 5) {
                        if update.strategy.isOneClickInstallable {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 11.5))
                        }
                        Text(isInstalling ? "Updating…" : update.strategy.primaryActionLabel)
                            .font(DreamFont.sans(12, weight: .semibold))
                    }
                    .foregroundStyle(p.primaryButtonFg)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(isInstalling ? p.washStrong : p.primaryButtonBg)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .buttonStyle(DreamPressButtonStyle())
                .disabled(isInstalling)

                if !isInstalling {
                    Button("Later") {
                        controller.dismissUpdatePopupForLater()
                    }
                    .font(DreamFont.sans(12, weight: .medium))
                    .foregroundStyle(p.dim)
                    .padding(.horizontal, 9)
                    .frame(height: 28)
                    .background(p.wash)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .buttonStyle(DreamPressButtonStyle())

                    Spacer()

                    Button("Skip") {
                        controller.skipAvailableUpdate()
                    }
                    .font(DreamFont.sans(11.5))
                    .foregroundStyle(p.faint)
                    .buttonStyle(DreamPressButtonStyle())
                    .help("Ignore this update until a newer one is published")

                    if let safe = SafeURL.httpURL(from: update.htmlURL.absoluteString) {
                        Button {
                            NSWorkspace.shared.open(safe)
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11.5))
                                .foregroundStyle(p.faint)
                                .frame(width: 24, height: 24)
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .help("View changelog on GitHub")
                        .accessibilityLabel("View update on GitHub")
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 356)
        .background(p.appRaised)
        .clipShape(RoundedRectangle(cornerRadius: p.modalRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: p.modalRadius, style: .continuous)
                .strokeBorder(p.lineStrong, lineWidth: 0.75)
        )
        .shadow(color: p.paletteShadow.opacity(0.55), radius: 20, x: 0, y: 10)
    }
}
