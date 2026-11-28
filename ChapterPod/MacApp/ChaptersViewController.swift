//
//  ChaptersViewController.swift
//  ChapterPod
//
//  The chapter list: a real table with selection. Each row shows the art,
//  start, title and, on a second line, the chapter's link, all editable in
//  place. Time, title and link edit on the first click (the row selects
//  first), Return renames, and Tab moves title, link, next title. Delete
//  removes the selection, arrows move it, and copy and paste work with
//  "TIME - Title" lines. Drop an image on a chapter's art to set it.
//

#if os(macOS)
import AppKit
import os
import Combine
import UniformTypeIdentifiers

@MainActor
protocol ChaptersViewControllerDelegate: AnyObject {
    func chaptersPlay(from time: TimeInterval)
    func chaptersSetStartToPlayhead()
    var chaptersPlayheadTime: TimeInterval { get }
}

/// Handles the keys a chapter list needs, and passes everything else on so
/// Space, M, J, K and L reach the Playback and Chapter menus.
final class ChapterTableView: NSTableView {
    var onReturn: (() -> Void)?
    /// True while a clicked field is being given focus.
    private var isFocusingClickedField = false
    private static let editableFields: Set<NSUserInterfaceItemIdentifier> = [
        ChapterStartCell.fieldID, ChapterTitleCell.titleFieldID, ChapterTitleCell.linkFieldID,
    ]
    var onDelete: (() -> Void)?

    /// The table always handles the click itself (selection, drags, double
    /// clicks). Fields only take focus through mouseDown below.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let id = (responder as? NSView)?.identifier, Self.editableFields.contains(id) {
            // Tab, Edit Link and Rename focus fields from code: always fine.
            return isFocusingClickedField || event?.type != .leftMouseDown
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    /// A click on a field that is not being edited comes to the table, so
    /// the row selects as usual before the field takes the caret.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        if let field = hit as? NSTextField, field.currentEditor() == nil,
           let id = field.identifier, Self.editableFields.contains(id) {
            return self
        }
        return hit
    }

    /// Time, title and link edit on the first click, like form fields: the
    /// row is selected as usual, then the field under the pointer gets the
    /// caret where you clicked. Command- and Shift-clicks only select.
    override func mouseDown(with event: NSEvent) {
        let location = event.locationInWindow
        let point = convert(location, from: nil)
        let row = row(at: point)
        let column = column(at: point)
        super.mouseDown(with: event)
        guard event.clickCount == 1, row >= 0, column >= 0,
              event.modifierFlags.intersection([.command, .shift, .control]).isEmpty else { return }
        // On the next turn, once the selection has settled.
        DispatchQueue.main.async { [weak self] in
            guard let self, row < self.numberOfRows,
                  let cell = self.view(atColumn: column, row: row, makeIfNecessary: false) else { return }
            let inCell = cell.convert(location, from: nil)
            guard let field = cell.subviews.compactMap({ $0 as? NSTextField }).first(where: {
                $0.identifier.map(Self.editableFields.contains) == true && $0.frame.contains(inCell)
            }) else { return }
            self.isFocusingClickedField = true
            let focused = self.window?.makeFirstResponder(field) == true
            self.isFocusingClickedField = false
            guard focused, let editor = field.currentEditor() as? NSTextView else { return }
            let index = editor.characterIndexForInsertion(at: editor.convert(location, from: nil))
            editor.setSelectedRange(NSRange(location: min(index, (editor.string as NSString).length), length: 0))
        }
    }

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else if plain, event.keyCode == 51 || event.keyCode == 117 {
            onDelete?()
        } else {
            super.keyDown(with: event)
        }
    }
}

@MainActor
final class ChaptersViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSMenuItemValidation,
    NSTextFieldDelegate {
    private let editor: EpisodeEditor
    weak var delegate: ChaptersViewControllerDelegate?
    /// Audio or subtitle files dropped on the list (the episode handles them).
    var onFileDrop: (([URL]) -> Bool)?
    /// Chapters were copied to the clipboard; the episode shows a confirmation.
    var onCopied: ((Int) -> Void)?

    private let tableView = ChapterTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(wrappingLabelWithString: "")
    private var rows: [Chapter] = []
    private var playingChapterID: UUID?
    private var isApplyingSelection = false
    private var cancellables = Set<AnyCancellable>()
    private var thumbnails: [UUID: (Int, NSImage)] = [:]
    /// Where Tab is taking the keyboard once the field being left commits.
    private var pendingFocus: (id: UUID, link: Bool)?
    /// The chapter whose field is being typed in. A field commits to this
    /// chapter, not to whichever chapter sits in its row by then: the list
    /// can change under an open field (a chapter added, a marker dragged
    /// past a neighbour, one arriving from another device).
    private var editingChapterID: UUID?

    private enum Column {
        static let playing = NSUserInterfaceItemIdentifier("playing")
        static let art = NSUserInterfaceItemIdentifier("art")
        static let start = NSUserInterfaceItemIdentifier("start")
        static let title = NSUserInterfaceItemIdentifier("title")
        static let link = NSUserInterfaceItemIdentifier("link")
    }

    init(editor: EpisodeEditor) {
        self.editor = editor
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let container = NSView()

        let header = PaneHeader(title: "Chapters")
        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)

        tableView.style = .fullWidth
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.allowsMultipleSelection = true
        tableView.allowsTypeSelect = false
        tableView.rowHeight = 44
        tableView.intercellSpacing = NSSize(width: 6, height: 2)
        tableView.headerView = nil
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.onReturn = { [weak self] in self?.renameSelected() }
        tableView.onDelete = { [weak self] in self?.deleteSelected() }
        tableView.setAccessibilityLabel("Chapters")
        // Images dropped on a row become that chapter's art; audio and
        // subtitle files pass through to the episode.
        tableView.registerForDraggedTypes([.fileURL, .png, .tiff])
        tableView.setDraggingSourceOperationMask(.copy, forLocal: false)

        addColumn(Column.playing, width: 14)
        addColumn(Column.art, width: 34)
        addColumn(Column.start, width: 62)
        let title = addColumn(Column.title, width: 200)
        title.resizingMask = .autoresizingMask
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.sizeLastColumnToFit()

        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        emptyLabel.stringValue = "No chapters yet.\nPress M while the episode plays to add one at the playhead, or choose a line in the transcript and press M."
        emptyLabel.alignment = .center
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyLabel)

        let hint = NSTextField(labelWithString: "M add at playhead   \u{21A9} rename   \u{21E5} link   \u{2325}\u{2190} \u{2325}\u{2192} nudge   \u{232B} delete")
        hint.font = .systemFont(ofSize: 10.5)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(hint)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: hint.topAnchor, constant: -6),
            hint.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -12),
            hint.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -6),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            emptyLabel.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            container.widthAnchor.constraint(greaterThanOrEqualToConstant: 260),
        ])
        view = container
    }

    @discardableResult
    private func addColumn(_ id: NSUserInterfaceItemIdentifier, width: CGFloat) -> NSTableColumn {
        let column = NSTableColumn(identifier: id)
        column.width = width
        column.minWidth = width
        if id != Column.title { column.maxWidth = width; column.resizingMask = [] }
        tableView.addTableColumn(column)
        return column
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        editor.document.$episode
            .map { $0?.chapters ?? [] }
            .removeDuplicates()
            .sink { [weak self] chapters in self?.apply(chapters) }
            .store(in: &cancellables)
        editor.$selectedChapterIDs
            .removeDuplicates()
            .sink { [weak self] ids in self?.applySelection(ids) }
            .store(in: &cancellables)
        editor.renameRequests
            .sink { [weak self] id in self?.beginRename(id) }
            .store(in: &cancellables)
    }

    func focus() {
        view.window?.makeFirstResponder(tableView)
    }

    var isFocused: Bool {
        view.window?.firstResponder === tableView
    }

    // MARK: - Data

    private func apply(_ chapters: [Chapter]) {
        let oldIDs = rows.map(\.id)
        let old = rows
        rows = chapters
        emptyLabel.isHidden = !chapters.isEmpty
        if oldIDs == chapters.map(\.id) {
            // Same rows in the same order: refresh only the ones that changed,
            // so a field being edited elsewhere in the list keeps its editor.
            let changed = IndexSet(chapters.indices.filter { old[$0] != chapters[$0] })
            if !changed.isEmpty {
                tableView.reloadData(forRowIndexes: changed, columnIndexes: IndexSet(0..<tableView.numberOfColumns))
            }
        } else {
            // Rows moved. A field still being typed in would lose its text
            // in the reload, so take the text out first and save it after.
            let pending = takePendingFieldEdit(rows: old)
            tableView.reloadData()
            applySelection(editor.selectedChapterIDs)
            if let pending { DispatchQueue.main.async(execute: pending) }
        }
    }

    /// The table field being typed in, if any.
    private var fieldBeingEdited: NSTextField? {
        guard let textView = view.window?.firstResponder as? NSTextView,
              let field = textView.delegate as? NSTextField,
              field.isDescendant(of: tableView) else { return nil }
        return field
    }

    /// Ends the edit in progress without sending its action, and returns the
    /// work that saves what was typed to the chapter it was typed for.
    private func takePendingFieldEdit(rows: [Chapter]) -> (() -> Void)? {
        guard let field = fieldBeingEdited else { return nil }
        let row = tableView.row(for: field)
        guard let id = editingChapterID ?? (rows.indices.contains(row) ? rows[row].id : nil) else { return nil }
        let text = field.stringValue
        let kind = field.identifier
        field.abortEditing()
        editingChapterID = nil
        view.window?.makeFirstResponder(tableView)
        return { [weak self] in
            guard let self, let chapter = self.editor.chapters.first(where: { $0.id == id }) else { return }
            switch kind {
            case ChapterStartCell.fieldID:
                if let time = MacTime.parse(text), abs(time - chapter.startTime) > 0.001 { self.editor.setStart(id, time) }
            case ChapterTitleCell.linkFieldID:
                let url = MacLink.url(from: text)
                if url != chapter.linkURL { self.editor.setLink(id, url) }
            default:
                let title = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if title != chapter.title { self.editor.setTitle(id, title) }
            }
        }
    }

    /// Saves whatever is being typed in a chapter field. Called before
    /// anything that reads or rearranges the chapters: export, adding a
    /// chapter, switching episodes, quitting.
    func commitPendingEdit() {
        guard fieldBeingEdited != nil else { return }
        // Ending the edit sends the field's action, which saves it.
        view.window?.makeFirstResponder(tableView)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard let field = obj.object as? NSTextField else { return }
        let row = tableView.row(for: field)
        editingChapterID = rows.indices.contains(row) ? rows[row].id : nil
    }

    /// The chapter a committing field belongs to: the one it was typed for
    /// when that is known, otherwise the one in its row.
    private func chapter(for sender: NSTextField) -> Chapter? {
        defer { editingChapterID = nil }
        if let id = editingChapterID, let chapter = editor.chapters.first(where: { $0.id == id }) {
            return chapter
        }
        let row = tableView.row(for: sender)
        return rows.indices.contains(row) ? rows[row] : nil
    }

    func setPlayingChapter(_ id: UUID?) {
        guard id != playingChapterID else { return }
        let previous = playingChapterID
        playingChapterID = id
        let indexes = IndexSet([previous, id].compactMap { pid in rows.firstIndex { $0.id == pid } })
        guard !indexes.isEmpty else { return }
        tableView.reloadData(forRowIndexes: indexes, columnIndexes: IndexSet(integer: 0))
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
        let chapter = rows[row]
        switch column {
        case Column.playing:
            let view = reuse(column) { NSImageView() }
            view.image = chapter.id == playingChapterID
                ? NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Playing") : nil
            view.contentTintColor = .controlAccentColor
            view.symbolConfiguration = .init(pointSize: 9, weight: .semibold)
            return view
        case Column.art:
            let cell = reuse(column) { ChapterArtCell() }
            cell.art.image = thumbnail(for: chapter)
            cell.art.toolTip = chapter.imageData == nil
                ? "Drop an image here, or click to choose one" : "Drop an image to replace it, or click to choose one"
            cell.art.onClick = { [weak self] in self?.chooseImage(for: chapter.id) }
            return cell
        case Column.start:
            let cell = reuse(column) { ChapterStartCell() }
            let field = cell.field
            field.target = self
            field.stringValue = MacTime.format(chapter.startTime)
            field.action = #selector(startEdited(_:))
            field.delegate = self
            return cell
        case Column.title:
            let cell = reuse(column) { ChapterTitleCell() }
            cell.titleField.stringValue = chapter.title
            cell.titleField.target = self
            cell.titleField.action = #selector(titleEdited(_:))
            cell.titleField.delegate = self
            cell.linkField.stringValue = chapter.linkURL?.absoluteString ?? ""
            cell.linkField.target = self
            cell.linkField.action = #selector(linkEdited(_:))
            cell.linkField.delegate = self
            return cell
        default:
            return nil
        }
    }

    private func reuse<V: NSView>(_ id: NSUserInterfaceItemIdentifier, make: () -> V) -> V {
        if let view = tableView.makeView(withIdentifier: id, owner: self) as? V { return view }
        let view = make()
        view.identifier = id
        return view
    }

    private func thumbnail(for chapter: Chapter) -> NSImage? {
        guard let data = chapter.imageData else { return nil }
        if let cached = thumbnails[chapter.id], cached.0 == data.count { return cached.1 }
        guard let image = ArtworkThumbnailStore.cachedThumbnail(for: data)
                ?? ArtworkThumbnailStore.decodeThumbnail(from: data, maxPixelSize: 64) else { return nil }
        thumbnails[chapter.id] = (data.count, image)
        return image
    }

    // MARK: - Editing

    @objc private func titleEdited(_ sender: NSTextField) {
        guard let chapter = chapter(for: sender) else { return }
        guard !refuseWhileLocked(chapter) else { return }
        let title = sender.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if title != chapter.title { editor.setTitle(chapter.id, title) }
        endFieldEditing()
    }

    @objc private func linkEdited(_ sender: NSTextField) {
        guard let chapter = chapter(for: sender) else { return }
        guard !refuseWhileLocked(chapter) else { return }
        let url = MacLink.url(from: sender.stringValue)
        if url != chapter.linkURL { editor.setLink(chapter.id, url) }
        sender.stringValue = url?.absoluteString ?? ""
        endFieldEditing()
    }

    /// While AI chapters generate, the editor refuses edits. The field goes
    /// back to showing the chapter as it is, so it never looks saved.
    private func refuseWhileLocked(_ chapter: Chapter) -> Bool {
        guard editor.isLocked else { return false }
        NSSound.beep()
        pendingFocus = nil
        if let row = rows.firstIndex(where: { $0.id == chapter.id }) {
            tableView.reloadData(forRowIndexes: IndexSet(integer: row),
                                 columnIndexes: IndexSet(0..<tableView.numberOfColumns))
        }
        view.window?.makeFirstResponder(tableView)
        return true
    }

    /// After a field commits: follow a pending Tab, or hand keys back to the
    /// table so Space and M work again.
    private func endFieldEditing() {
        guard let target = pendingFocus else {
            view.window?.makeFirstResponder(tableView)
            return
        }
        pendingFocus = nil
        // The commit may have reloaded the row; focus the fresh cell.
        DispatchQueue.main.async { [weak self] in self?.focusField(of: target.id, link: target.link) }
    }

    private func focusField(of id: UUID, link: Bool) {
        guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
        tableView.scrollRowToVisible(row)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let column = tableView.column(withIdentifier: Column.title)
        guard let cell = tableView.view(atColumn: column, row: row, makeIfNecessary: true) as? ChapterTitleCell else { return }
        let field = link ? cell.linkField : cell.titleField
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    /// Edit Link (\u{2318}L): straight to the selected chapter's link.
    func editLinkOfSelected() {
        guard let chapter = editor.singleSelectedChapter else { NSSound.beep(); return }
        focusField(of: chapter.id, link: true)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control.identifier == ChapterStartCell.fieldID {
            let up = selector == #selector(NSResponder.moveUp(_:))
            if up || selector == #selector(NSResponder.moveDown(_:)) {
                nudgeTyped(in: textView, control: control, by: up ? 1 : -1)
                return true
            }
            return false
        }
        let forward = selector == #selector(NSResponder.insertTab(_:))
        guard forward || selector == #selector(NSResponder.insertBacktab(_:)) else { return false }
        let row = tableView.row(for: control)
        guard rows.indices.contains(row) else { return false }
        let isLink = control.identifier == ChapterTitleCell.linkFieldID
        switch (isLink, forward) {
        case (false, true): pendingFocus = (rows[row].id, true)                     // title -> its link
        case (true, false): pendingFocus = (rows[row].id, false)                    // link -> its title
        case (true, true):                                                          // link -> next title
            guard rows.indices.contains(row + 1) else { return false }
            pendingFocus = (rows[row + 1].id, false)
        case (false, false):                                                        // title -> previous link
            guard row > 0 else { return false }
            pendingFocus = (rows[row - 1].id, true)
        }
        // Ending the edit sends the field's action, which commits and then
        // follows pendingFocus.
        view.window?.makeFirstResponder(tableView)
        return true
    }

    // MARK: - Drops

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        let pasteboard = info.draggingPasteboard
        if Self.imageData(from: pasteboard, load: false) != nil {
            // Highlight the chapter under the pointer, whichever half of the row it is in.
            let target = dropOperation == .above ? min(row, rows.count - 1) : row
            guard rows.indices.contains(target) else { return [] }
            tableView.setDropRow(target, dropOperation: .on)
            return .copy
        }
        guard Self.fileURLs(from: pasteboard).isEmpty == false, onFileDrop != nil else { return [] }
        tableView.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        let pasteboard = info.draggingPasteboard
        if rows.indices.contains(row), let data = Self.imageData(from: pasteboard, load: true) {
            editor.setImage(rows[row].id, data)
            editor.selectedChapterIDs = [rows[row].id]
            return true
        }
        return onFileDrop?(Self.fileURLs(from: pasteboard)) ?? false
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]) ?? []
    }

    /// The image file's own bytes when a file is dropped, so nothing is
    /// re-encoded on the way in; PNG for an image dragged from an app.
    private static func imageData(from pasteboard: NSPasteboard, load: Bool) -> Data? {
        if let url = fileURLs(from: pasteboard).first {
            guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else { return nil }
            guard load else { return Data() }
            guard let data = try? Data(contentsOf: url), NSImage(data: data) != nil else { return nil }
            return data
        }
        if let png = pasteboard.data(forType: .png) { return load ? png : Data() }
        if let tiff = pasteboard.data(forType: .tiff) {
            guard load else { return Data() }
            return NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        return nil
    }

    // MARK: - Images

    private func chooseImage(for id: UUID) {
        editor.selectedChapterIDs = [id]
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose an image for this chapter. Podcast apps show it while the chapter plays."
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url, let data = try? Data(contentsOf: url),
                  NSImage(data: data) != nil else { return }
            self?.editor.setImage(id, data)
        }
    }

    @objc private func contextChooseImage(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { chooseImage(for: id) }
    }

    @objc private func contextRemoveImage(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { editor.setImage(id, nil) }
    }

    @objc private func contextEditLink(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { focusField(of: id, link: true) }
    }

    @objc private func startEdited(_ sender: NSTextField) {
        guard let chapter = chapter(for: sender) else { return }
        guard !refuseWhileLocked(chapter) else { return }
        guard let time = MacTime.parse(sender.stringValue) else {
            NSSound.beep()
            sender.stringValue = MacTime.format(chapter.startTime)
            return
        }
        if abs(time - chapter.startTime) > 0.001 { editor.setStart(chapter.id, time) }
        sender.stringValue = MacTime.format(editor.chapters.first { $0.id == chapter.id }?.startTime ?? time)
        endFieldEditing()
    }

    /// Up and down arrows in a time field step it a second. The new time
    /// commits with the field (Return or clicking away), as one undo step.
    private func nudgeTyped(in textView: NSTextView, control: NSControl, by delta: TimeInterval) {
        let row = tableView.row(for: control)
        guard rows.indices.contains(row) else { return }
        let current = MacTime.parse(textView.string) ?? rows[row].startTime
        let next = max(0, current + delta)
        let duration = editor.document.episode?.duration ?? 0
        let clamped = duration > 0 ? min(next, duration) : next
        textView.string = MacTime.format(clamped)
        textView.selectAll(nil)
    }

    func renameSelected() {
        guard let chapter = editor.singleSelectedChapter else { return }
        beginRename(chapter.id)
    }

    private func beginRename(_ id: UUID) {
        guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
        let column = tableView.column(withIdentifier: Column.title)
        tableView.scrollRowToVisible(row)
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.editColumn(column, row: row, with: nil, select: true)
    }

    func deleteSelected() {
        editor.deleteChapters(editor.selectedChapterIDs)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        delegate?.chaptersPlay(from: rows[row].startTime)
    }

    // MARK: - Selection

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isApplyingSelection else { return }
        editor.selectedChapterIDs = Set(tableView.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
    }

    private func applySelection(_ ids: Set<UUID>) {
        let indexes = IndexSet(rows.indices.filter { ids.contains(rows[$0].id) })
        guard indexes != tableView.selectedRowIndexes else { return }
        isApplyingSelection = true
        tableView.selectRowIndexes(indexes, byExtendingSelection: false)
        isApplyingSelection = false
        if let first = indexes.first { tableView.scrollRowToVisible(first) }
    }

    // MARK: - Copy and paste

    @objc func copy(_ sender: Any?) {
        let chapters = editor.selectedChapters.isEmpty ? editor.chapters : editor.selectedChapters
        guard !chapters.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(EpisodeEditor.chaptersAsText(chapters), forType: .string)
        onCopied?(chapters.count)
    }

    @objc func cut(_ sender: Any?) {
        guard !editor.selectedChapterIDs.isEmpty else { return }
        copy(sender)
        deleteSelected()
    }

    @objc func paste(_ sender: Any?) {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        let parsed = TextChapterService.previewChapters(from: text)
        guard !parsed.isEmpty else { NSSound.beep(); return }
        let added = parsed.map { Chapter(startTime: $0.startTime, title: $0.title) }
        editor.commit(editor.chapters + added, action: added.count == 1 ? "Paste Chapter" : "Paste Chapters")
        editor.selectedChapterIDs = Set(added.map(\.id))
    }

    @objc func delete(_ sender: Any?) { deleteSelected() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)): return !editor.chapters.isEmpty
        case #selector(cut(_:)), #selector(delete(_:)): return !editor.selectedChapterIDs.isEmpty
        case #selector(paste(_:)): return NSPasteboard.general.string(forType: .string) != nil
        default: return true
        }
    }

    // MARK: - Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard rows.indices.contains(row) else { return }
        if !tableView.selectedRowIndexes.contains(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        let chapter = rows[row]
        menu.addItem(withTitle: "Play from Here", action: #selector(contextPlay(_:)), keyEquivalent: "").representedObject = chapter.startTime
        menu.addItem(withTitle: "Rename", action: #selector(contextRename(_:)), keyEquivalent: "").representedObject = chapter.id
        menu.addItem(withTitle: "Set Start to Playhead", action: #selector(contextSetStart(_:)), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: chapter.linkURL == nil ? "Add Link" : "Edit Link", action: #selector(contextEditLink(_:)), keyEquivalent: "").representedObject = chapter.id
        menu.addItem(withTitle: chapter.imageData == nil ? "Choose Image\u{2026}" : "Replace Image\u{2026}", action: #selector(contextChooseImage(_:)), keyEquivalent: "").representedObject = chapter.id
        if chapter.imageData != nil {
            menu.addItem(withTitle: "Remove Image", action: #selector(contextRemoveImage(_:)), keyEquivalent: "").representedObject = chapter.id
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Copy as Text", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: editor.selectedChapterIDs.count > 1 ? "Delete Chapters" : "Delete Chapter",
                     action: #selector(delete(_:)), keyEquivalent: "")
        for item in menu.items { item.target = self }
    }

    @objc private func contextPlay(_ sender: NSMenuItem) {
        if let time = sender.representedObject as? TimeInterval { delegate?.chaptersPlay(from: time) }
    }

    @objc private func contextRename(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? UUID { beginRename(id) }
    }

    @objc private func contextSetStart(_ sender: NSMenuItem) {
        delegate?.chaptersSetStartToPlayhead()
    }
}

// MARK: - Cells

/// Start time, aligned with the title line.
final class ChapterStartCell: NSTableCellView {
    static let fieldID = NSUserInterfaceItemIdentifier("chapterStart")
    let field = NSTextField()

    override init(frame: NSRect) {
        super.init(frame: frame)
        field.isBordered = false
        field.drawsBackground = false
        field.isEditable = true
        field.isSelectable = true
        field.cell?.sendsActionOnEndEditing = true
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        field.textColor = .secondaryLabelColor
        field.alignment = .right
        field.focusRingType = .exterior
        field.setAccessibilityLabel("Start time")
        field.identifier = Self.fieldID
        field.translatesAutoresizingMaskIntoConstraints = false
        addSubview(field)
        textField = field
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            field.leadingAnchor.constraint(equalTo: leadingAnchor),
            field.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Title on the first line, link on the second.
final class ChapterTitleCell: NSTableCellView {
    static let linkFieldID = NSUserInterfaceItemIdentifier("chapterLink")
    static let titleFieldID = NSUserInterfaceItemIdentifier("chapterTitle")
    let titleField = NSTextField()
    let linkField = NSTextField()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for field in [titleField, linkField] {
            field.isBordered = false
            field.drawsBackground = false
            field.isEditable = true
            field.isSelectable = true
            field.lineBreakMode = .byTruncatingTail
            field.cell?.sendsActionOnEndEditing = true
            field.cell?.usesSingleLineMode = true
            field.focusRingType = .exterior
            field.translatesAutoresizingMaskIntoConstraints = false
            addSubview(field)
        }
        titleField.font = .systemFont(ofSize: 13)
        titleField.placeholderString = "Untitled"
        titleField.setAccessibilityLabel("Title")
        titleField.identifier = Self.titleFieldID
        linkField.identifier = Self.linkFieldID
        linkField.font = .systemFont(ofSize: 11)
        linkField.textColor = .linkColor
        linkField.placeholderAttributedString = NSAttributedString(string: "Add link\u{2026}", attributes: [
            .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.tertiaryLabelColor])
        linkField.setAccessibilityLabel("Link")
        textField = titleField
        NSLayoutConstraint.activate([
            titleField.topAnchor.constraint(equalTo: topAnchor, constant: 5),
            titleField.leadingAnchor.constraint(equalTo: leadingAnchor),
            titleField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            linkField.topAnchor.constraint(equalTo: titleField.bottomAnchor, constant: 1),
            linkField.leadingAnchor.constraint(equalTo: leadingAnchor),
            linkField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// Chapter art. Click to choose an image; drops land on the row (the table
/// handles them, since it sits in front of its cells for drags).
final class ChapterArtCell: NSTableCellView {
    let art = ChapterArtView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        art.translatesAutoresizingMaskIntoConstraints = false
        addSubview(art)
        NSLayoutConstraint.activate([
            art.widthAnchor.constraint(equalToConstant: 30),
            art.heightAnchor.constraint(equalToConstant: 30),
            art.centerXAnchor.constraint(equalTo: centerXAnchor),
            art.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class ChapterArtView: NSView {
    var image: NSImage? { didSet { needsDisplay = true } }
    var onClick: (() -> Void)?
    private static let placeholder = NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: "Add image")

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Chapter image")
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 0.5, dy: 0.5)
        let path = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        if let image {
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            // Aspect fill.
            let size = image.size
            let scale = max(bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
            let drawn = NSSize(width: size.width * scale, height: size.height * scale)
            image.draw(in: NSRect(x: bounds.midX - drawn.width / 2, y: bounds.midY - drawn.height / 2,
                                  width: drawn.width, height: drawn.height))
            NSGraphicsContext.restoreGraphicsState()
        } else {
            NSColor.quaternaryLabelColor.withAlphaComponent(0.25).setFill()
            path.fill()
            if let symbol = Self.placeholder?.withSymbolConfiguration(.init(pointSize: 11, weight: .regular)) {
                let tinted = symbol.image(with: .tertiaryLabelColor)
                let origin = NSPoint(x: bounds.midX - tinted.size.width / 2, y: bounds.midY - tinted.size.height / 2)
                tinted.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {}
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

}

private extension NSImage {
    func image(with tint: NSColor) -> NSImage {
        let tinted = NSImage(size: size, flipped: false) { rect in
            self.draw(in: rect)
            tint.set()
            rect.fill(using: .sourceAtop)
            return true
        }
        return tinted
    }
}

/// The small title strip at the top of each pane.
final class PaneHeader: NSView {
    let label = NSTextField(labelWithString: "")
    let accessoryStack = NSStackView()

    init(title: String) {
        super.init(frame: .zero)
        label.stringValue = title.uppercased()
        label.font = .systemFont(ofSize: 10.5, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        accessoryStack.orientation = .horizontal
        accessoryStack.spacing = 6
        accessoryStack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(accessoryStack)
        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        addSubview(line)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessoryStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            accessoryStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            accessoryStack.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 8),
            line.leadingAnchor.constraint(equalTo: leadingAnchor),
            line.trailingAnchor.constraint(equalTo: trailingAnchor),
            line.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
#endif
