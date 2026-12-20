import SingleWorkspaceCore
import SwiftUI

/// Sits on top of All Inbox after a long break. One line until it is opened.
struct CatchUpPanel: View {
    @Bindable var controller: WorkspaceController
    let catchUp: CatchUp
    @Environment(\.dream) private var p

    private var state: CatchUpState { controller.catchUp }
    private var shown: ArraySlice<InboxRowSummary> { catchUp.needsYou.prefix(CatchUpState.mostShown) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if state.isOpen {
                ForEach(shown) { row in
                    CatchUpRow(row: row, sentence: state.sentence(for: row)) { controller.jumpToThread(id: row.id) }
                }
                if let footnote {
                    Text(footnote)
                        .font(DreamFont.sans(11.5))
                        .foregroundStyle(p.dim)
                        .padding(.horizontal, 20)
                        .padding(.top, 4)
                        .padding(.bottom, 10)
                }
            }
        }
        .background(p.appSurface)
        .overlay(alignment: .bottom) { Rectangle().fill(p.line).frame(height: 1) }
        .task(id: loadKey) {
            if state.isOpen { await controller.loadCatchUpSentences() }
        }
    }

    private var loadKey: [String] {
        state.isOpen ? shown.map { "\($0.id)@\($0.updatedAt.timeIntervalSince1970)" } : []
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(state.isManualLastDay ? "Last 24 hours" : "While you were away")
                .font(DreamFont.sans(12.5, weight: .semibold))
                .foregroundStyle(p.text)
            Text(headline)
                .font(DreamFont.sans(12.5))
                .foregroundStyle(p.dim)
                .lineLimit(1)
            Spacer()
            if !state.isOpen {
                Button("Catch up") { state.isOpen = true }
                    .foregroundStyle(p.accentText)
            }
            Button(state.isOpen ? "Close" : "Dismiss") { state.close() }
                .foregroundStyle(p.dim)
        }
        .font(DreamFont.sans(12, weight: .medium))
        .buttonStyle(DreamPressButtonStyle())
        .padding(.horizontal, 20)
        .frame(height: 40)
    }

    private var headline: String {
        guard let first = catchUp.needsYou.first else { return "Nobody is waiting for you" }
        let count = catchUp.needsYou.count
        let name = first.channelOrWorkspace ?? first.senderName
        return count == 1 ? "\(name) is waiting for you" : "\(count) are waiting for you, \(name) first"
    }

    private var footnote: String? {
        let more = catchUp.needsYou.count - shown.count
        let parts = [
            more > 0 ? "\(more) more waiting in Needs reply" : nil,
            catchUp.otherCount > 0 ? "\(catchUp.otherCount) other update\(catchUp.otherCount == 1 ? "" : "s") that can wait" : nil
        ].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct CatchUpRow: View {
    let row: InboxRowSummary
    let sentence: String?
    let open: () -> Void
    @Environment(\.dream) private var p
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(row.channelOrWorkspace ?? row.senderName)
                    .font(DreamFont.sans(13, weight: .medium))
                    .foregroundStyle(p.text)
                    .lineLimit(1)
                    .frame(width: 150, alignment: .leading)
                Text(sentence ?? row.preview)
                    .font(DreamFont.sans(13))
                    .foregroundStyle(p.text)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(row.updatedAt, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                    .font(DreamFont.sans(11.5))
                    .monospacedDigit()
                    .foregroundStyle(p.dim)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .background(hovered ? p.wash : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(DreamPressButtonStyle(scale: 0.995))
        .onHover { hovered = $0 }
    }
}
