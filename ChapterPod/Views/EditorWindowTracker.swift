//
//  EditorWindowTracker.swift
//  ChapterPod
//

#if os(macOS)
import SwiftUI
import AppKit
import Combine

/// Knows which windows are editor windows, so the menu commands can tell whether
/// the user is looking at an episode or at Settings.
///
/// AppKit dispatches a keyboard shortcut to the matching menu item, not to the
/// key window, so a global Command+W bound to "Remove Document" fires no matter
/// what is in front: pressing it with Settings open used to close Settings *and*
/// remove the episode behind it. Knowing which windows belong to the editor lets
/// that one command mean "close this window" everywhere else, which is what
/// Command+W means on a Mac.
@MainActor
final class EditorWindowTracker: ObservableObject {

    /// True when the frontmost window is an editor window, or when the app has
    /// no key window at all (nothing focused should not disable the menu).
    @Published private(set) var isEditorWindowFront = true

    private var editorWindows: Set<ObjectIdentifier> = []
    private var observers: [NSObjectProtocol] = []

    init() {
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.willCloseNotification
        ]
        observers = names.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Called by `EditorWindowMarker` once the editor's view is in a window.
    func register(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard !editorWindows.contains(id) else { return }
        editorWindows.insert(id)
        refresh()
    }

    private func refresh() {
        // Windows are held by identity only, so drop any that have gone away
        // rather than keeping a strong reference to a closed window.
        let live = Set(NSApp.windows.map(ObjectIdentifier.init))
        editorWindows.formIntersection(live)

        let front: Bool
        if let key = NSApp.keyWindow {
            front = editorWindows.contains(ObjectIdentifier(key))
        } else {
            front = true
        }
        // Assign only on a real change: @Published fires on every write, and the
        // marker below re-registers on each view update.
        if front != isEditorWindowFront {
            isEditorWindowFront = front
        }
    }
}

/// Zero-size view that reports the window its host ended up in.
struct EditorWindowMarker: NSViewRepresentable {
    let tracker: EditorWindowTracker

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        // The view has no window until it is in the hierarchy.
        DispatchQueue.main.async {
            if let window = view.window {
                tracker.register(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            tracker.register(window)
        }
    }
}
#endif
