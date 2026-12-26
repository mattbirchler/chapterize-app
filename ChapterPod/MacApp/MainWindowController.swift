//
//  MainWindowController.swift
//  ChapterPod
//
//  The one Chapterize window: episodes and Shows in the sidebar, the
//  selected episode's editor or the selected show on the right. The toolbar
//  and the menu bar act on whichever episode is selected.
//

#if os(macOS)
import AppKit
import Combine
import SwiftUI

enum SidebarItem: Hashable {
    case episode(UUID)
    case show(UUID)

    /// "episode:<uuid>" or "show:<uuid>", for remembering the selection.
    var storageValue: String {
        switch self {
        case .episode(let id): "episode:\(id.uuidString)"
        case .show(let id): "show:\(id.uuidString)"
        }
    }

    init?(storageValue: String) {
        let parts = storageValue.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, let id = UUID(uuidString: parts[1]) else { return nil }
        switch parts[0] {
        case "episode": self = .episode(id)
        case "show": self = .show(id)
        default: return nil
        }
    }
}

@MainActor
final class SidebarModel: ObservableObject {
    /// The item shown on the right of the window.
    @Published var selection: SidebarItem? {
        didSet {
            // Several rows stay highlighted only while the shown item is
            // one of them; anything else collapses to the one row.
            if selectedItems.count > 1, let selection, selectedItems.contains(selection) { return }
            let single: Set<SidebarItem> = selection.map { [$0] } ?? []
            if selectedItems != single { selectedItems = single }
        }
    }
    /// Every highlighted row. More than one when the user Command- or
    /// Shift-clicks, to remove several episodes at once.
    @Published var selectedItems: Set<SidebarItem> = []
}

/// Bare keys (Space, M, J, K, L) belong to playback and chapters unless the
/// user is typing. Routing them here, before AppKit looks at the menus,
/// means a text field always gets its letters.
final class MainWindow: NSWindow {
    var bareKeyHandler: ((NSEvent) -> Bool)?
    /// The selected episode, which answers menu and toolbar actions even
    /// while the sidebar has focus.
    var actionTarget: (() -> NSResponder?)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown,
           event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           !(firstResponder is NSText),
           attachedSheet == nil,
           bareKeyHandler?(event) == true {
            return
        }
        super.sendEvent(event)
    }

    /// The selected episode's undo history.
    var episodeUndoManager: (() -> UndoManager?)?

    /// Typing in a field undoes typing; everything else undoes episode
    /// edits, even while the sidebar (which keeps its own empty undo
    /// stack) has focus.
    private var activeUndoManager: UndoManager? {
        if let text = firstResponder as? NSText { return text.undoManager }
        return episodeUndoManager?() ?? undoManager
    }

    /// True while the selected episode refuses edits (AI chapters are
    /// being generated). An undo it refused would be lost from the history.
    var isEpisodeLocked: (() -> Bool)?

    private func isLocked(_ manager: UndoManager?) -> Bool {
        guard let manager, manager === episodeUndoManager?() else { return false }
        return isEpisodeLocked?() == true
    }

    @objc func undoEdit(_ sender: Any?) {
        let manager = activeUndoManager
        guard !isLocked(manager) else { return NSSound.beep() }
        manager?.undo()
    }

    @objc func redoEdit(_ sender: Any?) {
        let manager = activeUndoManager
        guard !isLocked(manager) else { return NSSound.beep() }
        manager?.redo()
    }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoEdit(_:)):
            let manager = activeUndoManager
            item.title = manager?.undoMenuItemTitle ?? "Undo"
            return (manager?.canUndo ?? false) && !isLocked(manager)
        case #selector(redoEdit(_:)):
            let manager = activeUndoManager
            item.title = manager?.redoMenuItemTitle ?? "Redo"
            return (manager?.canRedo ?? false) && !isLocked(manager)
        default:
            return super.validateMenuItem(item)
        }
    }

    override func supplementalTarget(forAction action: Selector, sender: Any?) -> Any? {
        if let target = actionTarget?(), target.responds(to: action) { return target }
        return super.supplementalTarget(forAction: action, sender: sender)
    }
}

@MainActor
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let sidebar = SidebarModel()
    private unowned let app: MacApp
    private let split = NSSplitViewController()
    private let contentHost = NSViewController()
    private var currentChild: NSViewController?
    private(set) var currentEpisode: EpisodeViewController?
    private let activity = ActivityToolbarView()
    private var cancellables = Set<AnyCancellable>()

    private static let frameName = "ChapterizeMainWindow"

    init(app: MacApp) {
        self.app = app
        let window = MainWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1480, height: 860),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.tabbingMode = .disallowed
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 1040, height: 560)
        window.isReleasedWhenClosed = false
        window.title = "Chapterize"
        super.init(window: window)
        window.delegate = self
        window.bareKeyHandler = { [weak self] event in self?.currentEpisode?.handleBareKey(event) ?? false }
        window.actionTarget = { [weak self] in self?.currentEpisode }
        window.episodeUndoManager = { [weak self] in self?.currentEpisode?.editor.undoManager }
        window.isEpisodeLocked = { [weak self] in self?.currentEpisode?.editor.isLocked ?? false }
        activity.onCancel = { [weak self] in self?.currentEpisode?.cancelCurrentJob() }

        buildContent()
        buildToolbar()
        if !window.setFrameUsingName(Self.frameName) || window.frame.width < 1040 {
            window.setContentSize(NSSize(width: 1480, height: 860))
            window.center()
        }
        window.setFrameAutosaveName(Self.frameName)

        sidebar.$selection
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] item in self?.show(item) }
            .store(in: &cancellables)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func buildContent() {
        let sidebarHost = NSHostingController(rootView: SidebarView(app: app, model: sidebar)
            .environmentObject(app.appState)
            .environmentObject(app.appState.showStore)
            .environmentObject(app.appState.syncService))
        sidebarHost.sizingOptions = []
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarHost)
        sidebarItem.minimumThickness = 240
        sidebarItem.maximumThickness = 400
        sidebarItem.preferredThicknessFraction = 0.2
        sidebarItem.canCollapse = true

        contentHost.view = NSView(frame: NSRect(x: 0, y: 0, width: 1200, height: 800))
        let contentItem = NSSplitViewItem(viewController: contentHost)
        contentItem.minimumThickness = 800

        split.splitView.autosaveName = "ChapterizeMainSplit"
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(contentItem)
        window?.contentViewController = split
    }

    // MARK: - Showing an item

    private func show(_ item: SidebarItem?) {
        if let previous = currentEpisode {
            previous.commitPendingEdits()
            previous.isCurrent = false
            previous.activity = nil
        }
        currentEpisode = nil
        activity.hide()

        // The feed player lives on the show page. Away from it a streamed
        // episode would play on with nothing on screen to pause it, so it
        // stops, as it did when leaving Shows in earlier versions.
        if case .show = item {} else if app.feedPlayback.episode != nil {
            app.feedPlayback.stop(using: app.player)
        }

        switch item {
        case .episode(let id):
            if let doc = app.libraryDocuments.first(where: { $0.id == id }) {
                let controller = app.episodeController(for: doc)
                install(controller)
                currentEpisode = controller
                controller.isCurrent = true
                controller.activity = activity
                controller.becameCurrent()
            } else {
                showPlaceholder()
            }
        case .show(let id):
            if let show = app.appState.showStore.show(id: id) {
                install(NSHostingController(rootView: ShowPage(app: app, showID: id)
                    .environmentObject(app.appState)
                    .environmentObject(app.appState.showStore)
                    .environmentObject(app.appState.syncService)
                    .environmentObject(app.player)
                    .environmentObject(app.feedPlayback)
                    .environment(\.audioPlayerService, app.player)))
                setChrome(title: show.title, subtitle: "")
            } else {
                showPlaceholder()
            }
        case nil:
            showPlaceholder()
        }
        // Episode tools only make sense with an episode on screen.
        let episodeTools: Set<NSToolbarItem.Identifier> = [ToolbarID.transcript, ToolbarID.chapters, ToolbarID.audio,
                                                           ToolbarID.export, ToolbarID.inspector]
        for toolbarItem in window?.toolbar?.items ?? [] where episodeTools.contains(toolbarItem.itemIdentifier) {
            toolbarItem.isHidden = currentEpisode == nil
        }
        window?.toolbar?.validateVisibleItems()
        app.saveSelection(item)
    }

    private func showPlaceholder() {
        install(NSHostingController(rootView: EmptyLibraryView(app: app)))
        setChrome(title: "Chapterize", subtitle: "")
    }

    private func setChrome(title: String, subtitle: String) {
        window?.title = title
        window?.subtitle = subtitle
        window?.isDocumentEdited = false
    }

    private func install(_ child: NSViewController) {
        if let currentChild {
            currentChild.view.removeFromSuperview()
            currentChild.removeFromParent()
        }
        contentHost.addChild(child)
        child.view.frame = contentHost.view.bounds
        child.view.autoresizingMask = [.width, .height]
        contentHost.view.addSubview(child.view)
        currentChild = child
    }

    /// Selects an episode or show and brings the window forward.
    func select(_ item: SidebarItem?) {
        sidebar.selection = item
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: - Window

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? {
        currentEpisode?.editor.undoManager
    }

    func windowWillClose(_ notification: Notification) {
        currentEpisode?.commitPendingEdits()
        currentEpisode?.suspend()
        // Nothing may keep playing with no window to pause it from.
        app.player.pause()
    }

    // MARK: - Toolbar

    private enum ToolbarID {
        static let activity = NSToolbarItem.Identifier("activity")
        static let transcript = NSToolbarItem.Identifier("transcript")
        static let chapters = NSToolbarItem.Identifier("chapters")
        static let audio = NSToolbarItem.Identifier("audio")
        static let export = NSToolbarItem.Identifier("export")
        static let inspector = NSToolbarItem.Identifier("inspector")
    }

    private func buildToolbar() {
        let toolbar = NSToolbar(identifier: "ChapterizeMainToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true
        toolbar.autosavesConfiguration = true
        window?.toolbar = toolbar
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace,
         ToolbarID.activity, ToolbarID.transcript, ToolbarID.chapters, ToolbarID.audio, ToolbarID.export,
         .space, ToolbarID.inspector]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.flexibleSpace]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case ToolbarID.activity:
            let item = NSToolbarItem(itemIdentifier: id)
            item.view = activity
            item.label = "Activity"
            item.visibilityPriority = .high
            activity.toolbarItem = item
            return item
        case ToolbarID.transcript:
            return menuItem(id, "Transcript", "captions.bubble", [
                ("Generate Transcript", #selector(EpisodeViewController.generateTranscript(_:))),
                ("Cancel Transcription", #selector(EpisodeViewController.cancelTranscription(_:))),
                nil,
                ("Import SRT or VTT\u{2026}", #selector(EpisodeViewController.importTranscript(_:))),
                ("Save as SRT\u{2026}", #selector(EpisodeViewController.saveTranscriptSRT(_:))),
                ("Save as VTT\u{2026}", #selector(EpisodeViewController.saveTranscriptVTT(_:))),
            ])
        case ToolbarID.chapters:
            return menuItem(id, "Chapters", "list.bullet.rectangle", [
                ("Add Chapter at Playhead", #selector(EpisodeViewController.addChapterAtPlayhead(_:))),
                ("Generate Chapters with AI\u{2026}", #selector(EpisodeViewController.generateChaptersWithAI(_:))),
                ("Import Chapters from Text\u{2026}", #selector(EpisodeViewController.importChaptersFromText(_:))),
                nil,
                ("Copy Chapters as Text", #selector(EpisodeViewController.copyChaptersAsText(_:))),
            ])
        case ToolbarID.audio:
            return menuItem(id, "Audio", "waveform", [
                ("Enhance Audio\u{2026}", #selector(EpisodeViewController.enhanceAudio(_:))),
                ("Cancel Enhancement", #selector(EpisodeViewController.cancelEnhancement(_:))),
                nil,
                ("Convert Audio\u{2026}", #selector(EpisodeViewController.convertAudio(_:))),
                ("Cancel Conversion", #selector(EpisodeViewController.cancelConversion(_:))),
                nil,
                ("Revert to Original Audio\u{2026}", #selector(EpisodeViewController.revertAudio(_:))),
            ])
        case ToolbarID.export:
            return button(id, "Export", palette: "Export MP3", symbol: "square.and.arrow.up",
                          tip: "Export an MP3 with these chapters (\u{2318}E)",
                          action: #selector(EpisodeViewController.exportMP3(_:)))
        case ToolbarID.inspector:
            return button(id, "Inspector", palette: "Inspector", symbol: "sidebar.right",
                          tip: "Show or hide the inspector (\u{2325}\u{2318}I)",
                          action: #selector(EpisodeViewController.toggleInspectorPane(_:)))
        default:
            return nil
        }
    }

    /// Target nil: the selected episode answers through the responder chain
    /// (MainWindow.supplementalTarget), so items disable themselves when a
    /// show is selected.
    private func button(_ id: NSToolbarItem.Identifier, _ label: String, palette: String, symbol: String,
                        tip: String, action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.paletteLabel = palette
        item.toolTip = tip
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: palette)
        item.isBordered = true
        item.action = action
        return item
    }

    private func menuItem(_ id: NSToolbarItem.Identifier, _ label: String, _ symbol: String,
                          _ entries: [(String, Selector)?]) -> NSToolbarItem {
        let item = NSMenuToolbarItem(itemIdentifier: id)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.title = label
        item.showsIndicator = true
        let menu = NSMenu(title: label)
        for entry in entries {
            if let (title, action) = entry {
                menu.addItem(NSMenuItem(title: title, action: action, keyEquivalent: ""))
            } else {
                menu.addItem(.separator())
            }
        }
        item.menu = menu
        return item
    }
}
#endif
