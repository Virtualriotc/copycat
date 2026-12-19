import AppKit
import SwiftUI

extension View {
    /// Runs `action` after a click anywhere else in the app. Clicking a button or an empty area
    /// doesn't take the focus away from a text field on macOS, so focus alone can't tell.
    func onClickOutside(_ action: @escaping @MainActor () -> Void) -> some View {
        background(ClickOutsideDetector(action: action))
    }
}

private struct ClickOutsideDetector: NSViewRepresentable {
    let action: @MainActor () -> Void

    func makeNSView(context: Context) -> ClickOutsideView { ClickOutsideView() }
    func updateNSView(_ view: ClickOutsideView, context: Context) { view.action = action }

    static func dismantleNSView(_ view: ClickOutsideView, coordinator: ()) {
        view.teardown()
    }
}

private final class ClickOutsideView: NSView {
    var action: (@MainActor () -> Void)?
    private var monitor: Any?
    private var clickedOutside = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        teardown()
        guard window != nil else { return }
        // A text view or a menu keeps the mouse-up to itself. The next event after it ends the click then.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [
            .leftMouseDown, .rightMouseDown, .leftMouseUp, .rightMouseUp, .mouseMoved, .keyDown
        ]) { [weak self] event in
            self?.handle(event)
            return event
        }
    }

    func teardown() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
        clickedOutside = false
    }

    private func handle(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown {
            clickedOutside = event.window !== window || !bounds.contains(convert(event.locationInWindow, from: nil))
        } else if clickedOutside {
            clickedOutside = false
            // Only once the click has landed: closing the field moves the rows below it.
            Task { @MainActor [weak self] in
                self?.action?()
            }
        }
    }
}
