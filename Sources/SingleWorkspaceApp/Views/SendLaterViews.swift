import SingleWorkspaceCore
import SwiftUI

/// The frame shared by the Send later picker and the list of scheduled messages.
private struct SendLaterCard<Content: View>: View {
    let title: String
    var width: CGFloat = 360
    let close: () -> Void
    @ViewBuilder let content: Content
    @Environment(\.dream) private var p

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(p.isDark ? 0.44 : 0.14)
                .ignoresSafeArea()
                .onTapGesture(perform: close)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 9) {
                    Image(systemName: "paperplane")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(p.accent)
                    Text(title)
                        .font(DreamFont.sans(14, weight: .semibold))
                        .foregroundStyle(p.text)
                    Spacer()
                    Button(action: close) { KeycapBadge(key: "ESC") }
                        .buttonStyle(DreamPressButtonStyle())
                        .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
                .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }

                content

                Text("Copycat has to be running. If it isn't, the message still goes out up to an hour late. After that it comes back as a draft.")
                    .font(DreamFont.sans(11.5))
                    .foregroundStyle(p.dim)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .top) { Rectangle().fill(p.lineSubtle).frame(height: 1) }
            }
            .frame(width: width)
            .background(p.appRaised)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(p.line, lineWidth: 0.75))
            .shadow(color: p.paletteShadow.opacity(0.55), radius: 22, x: 0, y: 12)
            .padding(.top, 84)
        }
    }
}

struct SendLaterOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p
    @State private var hovered: SendLaterPreset?
    @State private var customDate = SendLaterPreset.tomorrowMorning.date()

    var body: some View {
        SendLaterCard(title: "Send later", close: controller.closeSendLater) {
            VStack(spacing: 2) {
                ForEach(Array(SendLaterPreset.offered().enumerated()), id: \.element) { index, preset in
                    let date = preset.date()
                    Button {
                        Task { await controller.scheduleMessage(at: date) }
                    } label: {
                        HStack(spacing: 10) {
                            KeycapBadge(key: "\(index + 1)")
                            Text(preset.label)
                                .font(DreamFont.sans(13, weight: .medium))
                                .foregroundStyle(p.text)
                            Spacer()
                            Text(date.formatted(date: .abbreviated, time: .shortened))
                                .font(DreamFont.sans(11.5))
                                .monospacedDigit()
                                .foregroundStyle(p.dim)
                        }
                        .padding(.horizontal, 12)
                        .frame(height: 36)
                        .background(hovered == preset ? p.wash : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(DreamPressButtonStyle(scale: 0.985))
                    .onHover { hovered = $0 ? preset : (hovered == preset ? nil : hovered) }
                }

                HStack(spacing: 8) {
                    DatePicker("Another time", selection: $customDate, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden()
                        .datePickerStyle(.stepperField)
                    Spacer()
                    let canSchedule = customDate > Date()
                    Button {
                        Task { await controller.scheduleMessage(at: customDate) }
                    } label: {
                        Text("Schedule")
                            .font(DreamFont.sans(12, weight: .medium))
                            .foregroundStyle(canSchedule ? p.primaryButtonFg : p.faint)
                            .padding(.horizontal, 11)
                            .frame(height: 28)
                            .background(canSchedule ? p.primaryButtonBg : p.wash)
                            .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    }
                    .buttonStyle(DreamPressButtonStyle())
                    .disabled(!canSchedule)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .padding(8)
        }
    }
}

struct ScheduledMessagesOverlay: View {
    @Bindable var controller: WorkspaceController
    @Environment(\.dream) private var p

    var body: some View {
        SendLaterCard(title: "Scheduled", width: 460, close: { controller.isScheduledListOpen = false }) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(controller.scheduledMessages) { message in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(message.recipient)
                                    .font(DreamFont.sans(13, weight: .medium))
                                    .foregroundStyle(p.text)
                                    .lineLimit(1)
                                Spacer()
                                Text(SendLater.label(for: message.sendAt))
                                    .font(DreamFont.sans(11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(p.dim)
                            }
                            HStack(alignment: .top, spacing: 12) {
                                Text(message.text)
                                    .font(DreamFont.sans(12.5))
                                    .foregroundStyle(p.dim)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                ScheduledMessageButtons(controller: controller, message: message)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .overlay(alignment: .bottom) { Rectangle().fill(p.lineSubtle).frame(height: 1) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 320)
            .fixedSize(horizontal: false, vertical: true)
        }
        .onChange(of: controller.scheduledMessages.isEmpty) { _, isEmpty in
            if isEmpty { controller.isScheduledListOpen = false }
        }
    }
}

/// Sits above the reply box of a conversation that has a message waiting.
struct ScheduledMessageBanner: View {
    @Bindable var controller: WorkspaceController
    let message: ScheduledMessage
    @Environment(\.dream) private var p

    private var scheduleLeadLabel: String {
        let time = SendLater.label(for: message.sendAt)
        switch message.content {
        case .compose(let draft) where draft.isForward:
            return "Forwards to \(message.recipient) \(time)"
        case .forward:
            return "Forwards to \(message.recipient) \(time)"
        default:
            return "Sends \(time)"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "clock")
                .font(.system(size: 11))
                .foregroundStyle(p.accentText)
            Text(scheduleLeadLabel)
                .font(DreamFont.sans(12, weight: .medium))
                .foregroundStyle(p.text)
                .lineLimit(1)
            Text(message.text)
                .font(DreamFont.sans(12))
                .foregroundStyle(p.dim)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            ScheduledMessageButtons(controller: controller, message: message)
        }
        .padding(.horizontal, 12)
        .frame(height: 34)
        .background(p.appSurface)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(p.line, lineWidth: 1))
    }
}

private struct ScheduledMessageButtons: View {
    let controller: WorkspaceController
    let message: ScheduledMessage
    @Environment(\.dream) private var p

    var body: some View {
        HStack(spacing: 12) {
            Button("Edit") { Task { await controller.editScheduledMessage(id: message.id) } }
                .foregroundStyle(p.dim)
                .help("Take it off the schedule and edit it")
            Button("Send now") { Task { await controller.sendScheduledMessageNow(id: message.id) } }
                .foregroundStyle(p.accentText)
            Button("Cancel") { Task { await controller.cancelScheduledMessage(id: message.id) } }
                .foregroundStyle(p.faint)
                .help("Cancel this scheduled message")
        }
        .font(DreamFont.sans(12, weight: .medium))
        .buttonStyle(DreamPressButtonStyle())
        .disabled(controller.sendingScheduledIds.contains(message.id))
    }
}

/// The clock next to Send.
struct SendLaterButton: View {
    let enabled: Bool
    let action: () -> Void
    @Environment(\.dream) private var p

    var body: some View {
        Button(action: action) {
            Image(systemName: "clock")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(enabled ? p.dim : p.faint)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle())
        .disabled(!enabled)
        .help("Send later (⌘⇧↵)")
        .accessibilityLabel("Send later")
    }
}
