import AppKit
import SingleWorkspaceCore
import SwiftUI

/// Calm, native in-app Feedback sheet (`⌘⇧B`) that sends bugs, ideas, or UX polish notes
/// straight to Copycat's GitHub Issues (via optional relay, local `gh` CLI, or pre-filled browser fallback).
struct FeedbackOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @FocusState private var bodyFocused: Bool

    private var canSubmit: Bool {
        (!controller.feedbackBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
         || !controller.feedbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        && !controller.isSubmittingFeedback
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.48 : 0.18)
                .ignoresSafeArea()
                .onTapGesture {
                    if !controller.isSubmittingFeedback {
                        controller.closeFeedbackModal()
                    }
                }

            VStack(alignment: .leading, spacing: 0) {
                // Header
                HStack(spacing: 10) {
                    CopycatMark(size: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Send Feedback")
                            .font(DreamFont.sans(14.5, weight: .semibold))
                            .foregroundStyle(p.text)
                        Text(controller.feedbackRoute.headerSubtitle)
                            .font(DreamFont.sans(11.5))
                            .foregroundStyle(controller.feedbackRoute.isPrivate ? p.dim : p.accentText)
                    }
                    Spacer()
                    KeycapBadge(key: "ESC")
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                VStack(alignment: .leading, spacing: 13) {
                    // Category segmented pills
                    HStack(spacing: 6) {
                        ForEach(FeedbackCategory.allCases) { cat in
                            let active = controller.feedbackCategory == cat
                            Button {
                                controller.feedbackCategory = cat
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: cat.iconName)
                                        .font(.system(size: 11, weight: .medium))
                                    Text(cat.label)
                                        .font(DreamFont.sans(12, weight: active ? .semibold : .medium))
                                }
                                .foregroundStyle(active ? p.accentText : p.dim)
                                .padding(.horizontal, 11)
                                .frame(height: 27)
                                .background(active ? p.accentSoft : p.wash)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .strokeBorder(active ? p.accent.opacity(0.35) : Color.clear, lineWidth: 1)
                                )
                            }
                            .buttonStyle(DreamPressButtonStyle(scale: 0.97))
                        }

                        Spacer()

                        // Explicit Private vs Public visibility pill so nobody ever posts private info publicly by mistake
                        HStack(spacing: 5) {
                            Image(systemName: controller.feedbackRoute.isPrivate ? "lock.fill" : "globe")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(controller.feedbackRoute.isPrivate ? p.success : p.accentText)
                            Text(controller.feedbackRoute.badgeLabel)
                                .font(DreamFont.mono(10))
                                .foregroundStyle(controller.feedbackRoute.isPrivate ? p.text : p.accentText)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(controller.feedbackRoute.isPrivate ? p.appSurface : p.accentSoft)
                        .clipShape(Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(controller.feedbackRoute.isPrivate ? p.lineSubtle : p.accent.opacity(0.35), lineWidth: 1)
                        )
                    }

                    // Optional short title
                    TextField("Short summary (optional — auto-filled from your note)", text: $controller.feedbackTitle)
                        .textFieldStyle(.plain)
                        .font(DreamFont.sans(13))
                        .foregroundStyle(p.text)
                        .padding(.horizontal, 11)
                        .frame(height: 33)
                        .background(p.appSurface)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))

                    // Main free-text message box
                    ZStack(alignment: .topLeading) {
                        TextEditor(text: $controller.feedbackBody)
                            .font(DreamFont.sans(13))
                            .foregroundStyle(p.text)
                            .scrollContentBackground(.hidden)
                            .focused($bodyFocused)
                            .frame(height: 112)
                            .padding(8)

                        if controller.feedbackBody.isEmpty {
                            Text(controller.feedbackCategory.placeholder)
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
                            .strokeBorder(bodyFocused ? p.accent.opacity(0.55) : p.line, lineWidth: 1)
                    )

                    // Transparent, opt-in privacy-safe diagnostics
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $controller.feedbackIncludeDiagnostics) {
                            HStack(spacing: 6) {
                                Text("Attach safe diagnostics")
                                    .font(DreamFont.sans(12, weight: .medium))
                                    .foregroundStyle(p.text)
                                Text("· zero emails, chats, or names")
                                    .font(DreamFont.sans(11.5))
                                    .foregroundStyle(p.faint)
                            }
                        }
                        .toggleStyle(.checkbox)

                        if controller.feedbackIncludeDiagnostics {
                            Text(controller.currentFeedbackDiagnostics().compactSummary)
                                .font(DreamFont.mono(10.5))
                                .foregroundStyle(p.dim)
                                .lineLimit(1)
                                .padding(.leading, 20)
                        }
                    }

                    if let err = controller.feedbackErrorMessage {
                        HStack(spacing: 8) {
                            Text(err)
                                .font(DreamFont.sans(11.5))
                                .foregroundStyle(p.danger)
                                .lineLimit(2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            if controller.feedbackRoute.isPrivate {
                                Button("Retry") {
                                    Task { await controller.submitFeedback() }
                                }
                                .font(DreamFont.sans(11.5, weight: .medium))
                                .foregroundStyle(p.accentText)
                                .buttonStyle(DreamPressButtonStyle())
                            } else {
                                Button("Open Public Issue ↗") {
                                    controller.openFeedbackInBrowserFallback()
                                }
                                .font(DreamFont.sans(11.5, weight: .medium))
                                .foregroundStyle(p.accentText)
                                .buttonStyle(DreamPressButtonStyle())
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(p.dangerSoft)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }

                    // Footer Actions
                    HStack(spacing: 8) {
                        if let submitted = controller.lastSubmittedFeedbackURL {
                            Button {
                                NSWorkspace.shared.open(submitted)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(p.success)
                                    Text(controller.lastSubmittedFeedbackLabel)
                                        .font(DreamFont.sans(12, weight: .medium))
                                        .foregroundStyle(p.text)
                                }
                            }
                            .buttonStyle(DreamPressButtonStyle())
                        } else if !controller.lastSubmittedFeedbackLabel.isEmpty {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(p.success)
                                Text(controller.lastSubmittedFeedbackLabel)
                                    .font(DreamFont.sans(12, weight: .medium))
                                    .foregroundStyle(p.dim)
                            }
                        } else if controller.feedbackRoute.isPrivate {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.shield")
                                    .font(.system(size: 11))
                                    .foregroundStyle(p.faint)
                                Text("No GitHub account needed")
                                    .font(DreamFont.sans(11.5))
                                    .foregroundStyle(p.faint)
                            }
                        } else {
                            Button("Open Public Issue ↗") {
                                controller.openFeedbackInBrowserFallback()
                            }
                            .font(DreamFont.sans(12))
                            .foregroundStyle(p.dim)
                            .buttonStyle(DreamPressButtonStyle())
                            .help("Open as a pre-filled public GitHub Issue in your browser")
                        }

                        Spacer()

                        Button("Cancel") {
                            controller.closeFeedbackModal()
                        }
                        .font(DreamFont.sans(12, weight: .medium))
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 10)
                        .frame(height: 29)
                        .background(p.wash)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .buttonStyle(DreamPressButtonStyle())
                        .disabled(controller.isSubmittingFeedback)

                        Button {
                            Task { await controller.submitFeedback() }
                        } label: {
                            HStack(spacing: 6) {
                                if controller.isSubmittingFeedback {
                                    CopycatSpinner(size: 11)
                                }
                                Text(controller.isSubmittingFeedback
                                     ? "Sending…"
                                     : "\(controller.feedbackRoute.submitButtonLabel) ⌘↵")
                                    .font(DreamFont.sans(12, weight: .semibold))
                            }
                            .foregroundStyle(canSubmit ? p.primaryButtonFg : p.faint)
                            .padding(.horizontal, 13)
                            .frame(height: 29)
                            .background(canSubmit ? p.primaryButtonBg : p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(DreamPressButtonStyle())
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canSubmit)
                    }
                }
                .padding(18)
            }
            .frame(width: 500)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: p.modalRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: p.modalRadius, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.6), radius: 26, x: 0, y: 14)
            .padding(.top, 54)
        }
        .onAppear {
            bodyFocused = true
            Task { await controller.refreshFeedbackRoute() }
        }
    }
}
