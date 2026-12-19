import SingleWorkspaceCore
import SwiftUI

/// One quiet line above the reply box: pick an answer, then see that the text was drafted.
struct ReplyDraftRow: View {
    @Bindable var controller: WorkspaceController
    let thread: ThreadDetail
    @Environment(\.dream) private var p

    private var drafter: ReplyDrafter { controller.replyDrafter }

    var body: some View {
        Group {
            if drafter.writingThreadId == thread.id {
                row {
                    CopycatSpinner(size: 10)
                    note("Drafting on this Mac…")
                    Spacer()
                    textButton("Cancel") { drafter.cancel() }
                }
            } else if controller.draftText.isEmpty {
                if controller.canDraftReply(in: thread) {
                    row {
                        note("Draft a reply")
                        ForEach(ReplyAnswer.allCases) { answer in
                            Button(answer.label) { controller.draftReply(answer) }
                                .font(DreamFont.sans(11.5, weight: .medium))
                                .foregroundStyle(p.text)
                                .padding(.horizontal, 10)
                                .frame(height: 23)
                                .background(p.wash)
                                .clipShape(Capsule())
                                .buttonStyle(DreamPressButtonStyle())
                                .accessibilityLabel("Draft a reply: \(answer.label)")
                        }
                        Spacer()
                    }
                }
            } else if drafter.draftedThreadIds.contains(thread.id) {
                row {
                    note(reminder)
                    Spacer()
                    textButton("Discard") { controller.discardReplyDraft(in: thread.id) }
                }
            }
        }
        .onAppear {
            if !controller.inMemoryMode {
                drafter.isAvailable = LocalWriter.isAvailable
            }
        }
        .onChange(of: thread.id) { _, _ in drafter.cancel() }
        .onDisappear { drafter.cancel() }
    }

    private var reminder: String {
        if controller.draftText.contains(LocalWriter.gap) {
            return "Drafted on this Mac. Fill in \(LocalWriter.gap) before you send."
        }
        if drafter.openQuestionThreadIds.contains(thread.id) {
            return "Drafted on this Mac. The message also asks for details, so check the answer."
        }
        return "Drafted on this Mac. Check it before you send."
    }

    private func row(@ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 7, content: content)
            .padding(.horizontal, 4)
            .frame(height: 24)
            .padding(.bottom, 7)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(DreamFont.sans(11.5))
            .foregroundStyle(p.dim)
    }

    private func textButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(DreamFont.sans(11.5, weight: .medium))
            .foregroundStyle(p.accentText)
            .buttonStyle(DreamPressButtonStyle())
    }
}
