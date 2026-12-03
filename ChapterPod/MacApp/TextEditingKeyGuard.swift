#if os(macOS)
import AppKit

/// Arrow keys belong to the text while you are typing.
///
/// AppKit offers every key press to the menu bar before the focused view
/// sees it, so the Chapter menu's Option+arrow nudges (and Command+Option+
/// arrow chapter jumps) fired in the middle of editing a title, moving the
/// chapter and the playhead instead of the caret. This hands any arrow key,
/// with any modifiers, straight to the text being edited, in every window
/// and sheet.
enum TextEditingKeyGuard {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard isArrowKey(event),
                  let window = event.window ?? NSApp.keyWindow,
                  let text = window.firstResponder as? NSText,
                  text.isEditable else { return event }
            text.keyDown(with: event)
            return nil
        }
    }

    /// Left, right, down, up.
    static func isArrowKey(_ event: NSEvent) -> Bool {
        (123...126).contains(Int(event.keyCode))
    }
}
#endif
