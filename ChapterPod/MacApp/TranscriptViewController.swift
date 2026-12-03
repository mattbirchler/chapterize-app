//
//  TranscriptViewController.swift
//  ChapterPod
//
//  The transcript as a list of lines with chapter headers between them.
//  The line under the playhead is tinted; the selected line is a keyboard
//  cursor (arrows move it, Return plays from it, M adds a chapter there).
//  Only the two rows whose tint changes are redrawn on a playback tick.
//

#if os(macOS)
import AppKit
import Combine

@MainActor
protocol TranscriptViewControllerDelegate: AnyObject {
    func transcriptPlay(from time: TimeInterval)
    func transcriptAddChapter(at time: TimeInterval)
    func transcriptMoveSelectedChapter(to time: TimeInterval)
    func transcriptMoveChapter(_ id: UUID, to time: TimeInterval)
    func transcriptGenerate()
    func transcriptImport()
    func transcriptCancel()
    var transcriptCanMoveSelectedChapter: Bool { get }
}

final class TranscriptTableView: NSTableView {
    var onReturn: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, event.keyCode == 36 || event.keyCode == 76 {
            onReturn?()
        } else {
            super.keyDown(with: event)
        }
    }
}

/// A transcript line: time on the left, wrapping text on the right.
private final class LineCellView: NSTableCellView {
    let timeField = NSTextField(labelWithString: "")
    let textLabel = NSTextField(wrappingLabelWithString: "")
    private let tint = NSView()

    var isPlayingLine = false {
        didSet { tint.isHidden = !isPlayingLine }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        tint.wantsLayer = true
        tint.layer?.cornerRadius = 4
        tint.layer?.backgroundColor = NSColor.systemYellow.withAlphaComponent(0.22).cgColor
        tint.isHidden = true
        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)
        timeField.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeField.textColor = .secondaryLabelColor
        timeField.alignment = .right
        timeField.translatesAutoresizingMaskIntoConstraints = false
        textLabel.font = .systemFont(ofSize: 13.5)
        textLabel.isSelectable = false
        textLabel.translatesAutoresizingMaskIntoConstraints = false
        textLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addSubview(timeField)
        addSubview(textLabel)
        NSLayoutConstraint.activate([
            tint.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            tint.topAnchor.constraint(equalTo: topAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            timeField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            timeField.widthAnchor.constraint(equalToConstant: 48),
            timeField.firstBaselineAnchor.constraint(equalTo: textLabel.firstBaselineAnchor),
            textLabel.leadingAnchor.constraint(equalTo: timeField.trailingAnchor, constant: 10),
            textLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            textLabel.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            textLabel.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

/// A chapter header between lines.
private final class HeaderCellView: NSTableCellView {
    let swatch = NSView()
    let titleLabel = NSTextField(labelWithString: "")
    let timeLabel = NSTextField(labelWithString: "")

    override init(frame: NSRect) {
        super.init(frame: frame)
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 3
        titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor
        let line = NSBox()
        line.boxType = .separator
        for view in [swatch, titleLabel, timeLabel, line] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toolTip = "Drag to another line to move this chapter"
        NSLayoutConstraint.activate([
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            swatch.widthAnchor.constraint(equalToConstant: 10),
            swatch.heightAnchor.constraint(equalToConstant: 10),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 3),
            titleLabel.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 8),
            titleLabel.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
            timeLabel.leadingAnchor.constraint(equalTo: titleLabel.trailingAnchor, constant: 8),
            timeLabel.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
            line.leadingAnchor.constraint(equalTo: timeLabel.trailingAnchor, constant: 8),
            line.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            line.centerYAnchor.constraint(equalTo: swatch.centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class TranscriptViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate, NSSearchFieldDelegate {
    private let document: DocumentState
    weak var delegate: TranscriptViewControllerDelegate?

    private enum Row: Equatable {
        case header(chapterIndex: Int)
        case line(Int)
    }

    private let tableView = TranscriptTableView()
    private let scrollView = NSScrollView()
    private let searchField = NSSearchField()
    private let matchLabel = NSTextField(labelWithString: "")
    private let countLabel = NSTextField(labelWithString: "")
    private let emptyStack = NSStackView()
    private let emptyTitle = NSTextField(wrappingLabelWithString: "")
    private let emptyDetail = NSTextField(wrappingLabelWithString: "")
    private let generateButton = NSButton(title: "Generate Transcript", target: nil, action: nil)
    private let importButton = NSButton(title: "Import SRT or VTT\u{2026}", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel Transcription", target: nil, action: nil)
    /// Progress and cancel in the header, once lines have started arriving.
    private let headerProgress = NSTextField(labelWithString: "")
    private let headerCancel = NSButton()
    private let progress = NSProgressIndicator()

    private var subtitles: [Subtitle] = []
    private var chapters: [Chapter] = []
    private var rows: [Row] = []
    private var rowForLine: [Int] = []
    private var playingLine: Int?
    private var matches: [Int] = []
    private var matchIndex = 0
    private var query = ""
    private var cancellables = Set<AnyCancellable>()

    init(document: DocumentState) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let container = NSView()
        let header = PaneHeader(title: "Transcript")
        header.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(header)

        countLabel.font = .systemFont(ofSize: 10.5)
        countLabel.textColor = .tertiaryLabelColor
        matchLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        matchLabel.textColor = .secondaryLabelColor
        searchField.placeholderString = "Find in transcript"
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = false
        searchField.sendsWholeSearchString = false
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchChanged(_:))
        searchField.widthAnchor.constraint(equalToConstant: 190).isActive = true
        headerProgress.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        headerProgress.textColor = .secondaryLabelColor
        headerCancel.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Cancel Transcription")
        headerCancel.contentTintColor = .secondaryLabelColor
        headerCancel.isBordered = false
        headerCancel.toolTip = "Cancel Transcription"
        headerCancel.target = self
        headerCancel.action = #selector(cancelClicked)
        header.accessoryStack.addArrangedSubview(headerProgress)
        header.accessoryStack.addArrangedSubview(headerCancel)
        header.accessoryStack.addArrangedSubview(countLabel)
        header.accessoryStack.addArrangedSubview(matchLabel)
        header.accessoryStack.addArrangedSubview(searchField)

        let column = NSTableColumn(identifier: .init("line"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .plain
        tableView.usesAutomaticRowHeights = false
        tableView.allowsTypeSelect = false
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .regular
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        tableView.onReturn = { [weak self] in self?.playSelectedLine() }
        tableView.setAccessibilityLabel("Transcript")
        // Chapter headers drag to another line to move the chapter there.
        tableView.registerForDraggedTypes([Self.chapterDragType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        tableView.setDraggingSourceOperationMask([], forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(scrollView)

        emptyTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        emptyTitle.alignment = .center
        emptyDetail.font = .systemFont(ofSize: 12)
        emptyDetail.textColor = .secondaryLabelColor
        emptyDetail.alignment = .center
        generateButton.target = self
        generateButton.action = #selector(generateClicked)
        generateButton.keyEquivalent = ""
        generateButton.bezelColor = .controlAccentColor
        importButton.target = self
        importButton.action = #selector(importClicked)
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked)
        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.widthAnchor.constraint(equalToConstant: 220).isActive = true
        emptyStack.orientation = .vertical
        emptyStack.spacing = 10
        emptyStack.alignment = .centerX
        for view in [emptyTitle, emptyDetail, progress, cancelButton, generateButton, importButton] as [NSView] {
            emptyStack.addArrangedSubview(view)
        }
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(emptyStack)

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: container.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: header.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            emptyStack.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyStack.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            emptyTitle.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            emptyDetail.widthAnchor.constraint(lessThanOrEqualToConstant: 340),
            container.widthAnchor.constraint(greaterThanOrEqualToConstant: 320),
        ])
        view = container
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        document.$generatedSubtitles
            .sink { [weak self] subtitles in self?.setSubtitles(subtitles) }
            .store(in: &cancellables)
        document.$episode
            .map { $0?.chapters ?? [] }
            .removeDuplicates { $0.map(\.id) == $1.map(\.id) && $0.map(\.startTime) == $1.map(\.startTime) && $0.map(\.title) == $1.map(\.title) }
            .sink { [weak self] chapters in self?.setChapters(chapters) }
            .store(in: &cancellables)
        Publishers.CombineLatest4(document.$transcriptionState, document.$transcriptionProgress,
                                  document.$isConverting, document.$isAwaitingRemoteAudio)
            .throttle(for: .milliseconds(250), scheduler: DispatchQueue.main, latest: true)
            .sink { [weak self] _ in self?.updateEmptyState() }
            .store(in: &cancellables)
    }

    func focus() { view.window?.makeFirstResponder(tableView) }
    var isFocused: Bool { view.window?.firstResponder === tableView }

    // MARK: - Data

    private func setSubtitles(_ new: [Subtitle]) {
        // A transcription streams lines in; keep the reader's place.
        let wasEmpty = subtitles.isEmpty
        // Keep measured heights for lines whose text did not change.
        let old = subtitles
        heightCache = heightCache.filter { index, _ in
            index < old.count && index < new.count && old[index].text == new[index].text
        }
        subtitles = new
        // The playing line is found again on the next tick.
        playingLine = nil
        countLabel.stringValue = new.isEmpty ? "" : "\(new.count) lines"
        rebuild(preserveScroll: !wasEmpty)
        if !query.isEmpty { runSearch(moveSelection: false) }
        updateEmptyState()
    }

    private func setChapters(_ new: [Chapter]) {
        chapters = new
        rebuild(preserveScroll: true)
    }

    private func rebuild(preserveScroll: Bool) {
        let selectedLine = selectedLineIndex
        let visibleOrigin = scrollView.contentView.bounds.origin
        var newRows: [Row] = []
        var lineRows = [Int](repeating: 0, count: subtitles.count)
        var chapterIndex = 0
        for (index, line) in subtitles.enumerated() {
            while chapterIndex < chapters.count, chapters[chapterIndex].startTime <= line.startTime + 0.01 {
                newRows.append(.header(chapterIndex: chapterIndex))
                chapterIndex += 1
            }
            lineRows[index] = newRows.count
            newRows.append(.line(index))
        }
        if !subtitles.isEmpty {
            while chapterIndex < chapters.count {
                newRows.append(.header(chapterIndex: chapterIndex))
                chapterIndex += 1
            }
        }
        rows = newRows
        rowForLine = lineRows
        tableView.reloadData()
        if let selectedLine, rowForLine.indices.contains(selectedLine) {
            tableView.selectRowIndexes(IndexSet(integer: rowForLine[selectedLine]), byExtendingSelection: false)
        }
        if preserveScroll { scrollView.contentView.scroll(to: visibleOrigin) }
    }

    private func updateEmptyState() {
        let hasLines = !subtitles.isEmpty
        let isTranscribing = document.transcriptionState == .transcribing
        emptyStack.isHidden = hasLines
        scrollView.isHidden = !hasLines
        let showHeaderProgress = hasLines && isTranscribing
        headerProgress.isHidden = !showHeaderProgress
        headerCancel.isHidden = !showHeaderProgress
        if showHeaderProgress {
            headerProgress.stringValue = "Transcribing \(Int(document.transcriptionProgress * 100))%"
        }
        guard !hasLines else { return }
        progress.isHidden = !isTranscribing
        cancelButton.isHidden = !isTranscribing
        progress.doubleValue = document.transcriptionProgress
        generateButton.isHidden = isTranscribing
        importButton.isHidden = isTranscribing
        let audioReady = !document.isConverting && !document.isAwaitingRemoteAudio
        generateButton.isEnabled = audioReady
        if isTranscribing {
            emptyTitle.stringValue = "Transcribing\u{2026} \(Int(document.transcriptionProgress * 100))%"
            emptyDetail.stringValue = "Lines appear here as they are ready. You can keep editing chapters while you wait."
        } else if case .failed(let message) = document.transcriptionState {
            emptyTitle.stringValue = "Transcription failed"
            emptyDetail.stringValue = message
        } else {
            emptyTitle.stringValue = "No transcript yet"
            emptyDetail.stringValue = audioReady
                ? "Transcribe on this Mac (a few minutes), or import an SRT or VTT file. With a transcript you can find topics, add chapters at any line, and generate chapters with AI."
                : "Available once the audio is ready."
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .line = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let chapterIndex):
            let view = (tableView.makeView(withIdentifier: .init("header"), owner: self) as? HeaderCellView) ?? {
                let v = HeaderCellView()
                v.identifier = .init("header")
                return v
            }()
            let chapter = chapters[chapterIndex]
            view.titleLabel.stringValue = chapter.title.isEmpty ? "Untitled" : chapter.title
            view.timeLabel.stringValue = MacTime.format(chapter.startTime)
            view.swatch.layer?.backgroundColor = EpisodeTimelineView.color(forChapterAt: chapterIndex).cgColor
            return view
        case .line(let index):
            let view = (tableView.makeView(withIdentifier: .init("line"), owner: self) as? LineCellView) ?? {
                let v = LineCellView()
                v.identifier = .init("line")
                return v
            }()
            let line = subtitles[index]
            view.timeField.stringValue = TimeFormatter.string(from: line.startTime)
            view.textLabel.attributedStringValue = highlighted(line.text)
            view.isPlayingLine = index == playingLine
            return view
        }
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 20 }
        switch rows[row] {
        case .header: return 30
        case .line(let index): return lineHeight(index)
        }
    }

    // MARK: - Dragging chapters

    private static let chapterDragType = NSPasteboard.PasteboardType("birchtree.ChapterPod.transcript-chapter")

    /// Only chapter headers drag.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard rows.indices.contains(row), case .header(let chapterIndex) = rows[row],
              chapters.indices.contains(chapterIndex) else { return nil }
        let item = NSPasteboardItem()
        item.setString(chapters[chapterIndex].id.uuidString, forType: Self.chapterDragType)
        return item
    }

    /// The line a drop at `row` lands on: that line, or the next one when
    /// the pointer is over a header or a gap.
    private func dropLine(atOrAfter row: Int) -> (row: Int, line: Int)? {
        guard row >= 0 else { return nil }
        for candidate in row..<rows.count {
            if case .line(let index) = rows[candidate] { return (candidate, index) }
        }
        return nil
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int,
                   proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView === tableView,
              info.draggingPasteboard.availableType(from: [Self.chapterDragType]) != nil,
              let target = dropLine(atOrAfter: row) else { return [] }
        // Show the gap above the line the chapter will start on.
        tableView.setDropRow(target.row, dropOperation: .above)
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int,
                   dropOperation: NSTableView.DropOperation) -> Bool {
        guard let string = info.draggingPasteboard.string(forType: Self.chapterDragType),
              let id = UUID(uuidString: string),
              let target = dropLine(atOrAfter: row) else { return false }
        delegate?.transcriptMoveChapter(id, to: subtitles[target.line].startTime)
        return true
    }

    // Measured, not auto-laid-out: a three-hour transcript stays cheap and
    // scrolling never jumps while estimated heights settle.
    private var heightCache: [Int: CGFloat] = [:]
    private var measuredWidth: CGFloat = 0
    private static let lineFont = NSFont.systemFont(ofSize: 13.5)
    /// Time column, gaps and trailing inset inside a line cell.
    private static let lineChrome: CGFloat = 6 + 48 + 10 + 10

    private func lineHeight(_ index: Int) -> CGFloat {
        if let cached = heightCache[index] { return cached }
        let width = max(80, measuredWidth - Self.lineChrome - 4)
        let rect = (subtitles[index].text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: Self.lineFont])
        let height = ceil(rect.height) + 6
        heightCache[index] = height
        return height
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = scrollView.contentView.bounds.width
        guard abs(width - measuredWidth) > 0.5 else { return }
        measuredWidth = width
        heightCache = [:]
        guard !rows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<rows.count))
        }
    }

    private func highlighted(_ text: String) -> NSAttributedString {
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13.5),
            .foregroundColor: NSColor.labelColor,
        ])
        guard !query.isEmpty else { return attributed }
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], range: searchRange) {
            attributed.addAttributes([
                .backgroundColor: NSColor.findHighlightColor.withAlphaComponent(0.55),
                .foregroundColor: NSColor.black,
            ], range: NSRange(found, in: text))
            searchRange = found.upperBound..<text.endIndex
        }
        return attributed
    }

    // MARK: - Playhead

    /// Tints the line under the playhead. Steady playback scrolls along only
    /// when the previous playing line was on screen, so reading elsewhere
    /// in the transcript is never yanked back.
    func setPlayhead(_ time: TimeInterval, isPlaying: Bool) {
        guard !subtitles.isEmpty else { return }
        let line = lineIndex(at: time)
        guard line != playingLine else { return }
        let previous = playingLine
        playingLine = line
        let wasVisible = previous.map { rowForLine.indices.contains($0) ? isRowVisible(rowForLine[$0]) : true } ?? true
        for index in [previous, line].compactMap({ $0 }) where rowForLine.indices.contains(index) {
            let row = rowForLine[index]
            (tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? LineCellView)?.isPlayingLine = index == line
        }
        guard let line, rowForLine.indices.contains(line) else { return }
        // A jump (skip, chapter jump, timeline click) always shows where the
        // playhead landed; steady playback follows only a reader who is
        // already watching it.
        let jumped = previous.map { abs(line - $0) > 2 } ?? false
        if jumped || (isPlaying && wasVisible) {
            scrollRowToComfortableSpot(rowForLine[line])
        }
    }

    private func lineIndex(at time: TimeInterval) -> Int? {
        var low = 0, high = subtitles.count - 1, found: Int?
        while low <= high {
            let mid = (low + high) / 2
            if subtitles[mid].startTime <= time + 0.05 { found = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return found
    }

    private func isRowVisible(_ row: Int) -> Bool {
        let visible = tableView.rows(in: tableView.visibleRect)
        return visible.contains(row)
    }

    private func scrollRowToComfortableSpot(_ row: Int) {
        let visible = tableView.rows(in: tableView.visibleRect)
        guard visible.length > 0 else { return }
        // Keep the playing line in the upper third once it passes the middle.
        let threshold = visible.location + Int(Double(visible.length) * 0.6)
        if row > threshold || row < visible.location {
            let rect = tableView.rect(ofRow: row)
            let target = max(0, rect.minY - tableView.visibleRect.height * 0.3)
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: target))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    // MARK: - Cursor actions

    private var selectedLineIndex: Int? {
        let row = tableView.selectedRow
        guard row >= 0, rows.indices.contains(row), case .line(let index) = rows[row] else { return nil }
        return index
    }

    /// The start time of the line the keyboard cursor is on.
    var selectedLineTime: TimeInterval? {
        selectedLineIndex.map { subtitles[$0].startTime }
    }

    private func playSelectedLine() {
        if let time = selectedLineTime { delegate?.transcriptPlay(from: time) }
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard rows.indices.contains(row), case .line(let index) = rows[row] else { return }
        delegate?.transcriptPlay(from: subtitles[index].startTime)
    }

    // MARK: - Find

    func beginFind() {
        view.window?.makeFirstResponder(searchField)
        searchField.currentEditor()?.selectAll(nil)
    }

    @objc private func searchChanged(_ sender: NSSearchField) {
        query = sender.stringValue.trimmingCharacters(in: .whitespaces)
        runSearch(moveSelection: true)
    }

    func controlTextDidChange(_ obj: Notification) {
        query = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        runSearch(moveSelection: false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            findNext()
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            searchField.stringValue = ""
            query = ""
            runSearch(moveSelection: false)
            focus()
            return true
        }
        return false
    }

    private func runSearch(moveSelection: Bool) {
        matches = query.isEmpty ? [] : subtitles.indices.filter {
            subtitles[$0].text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
        matchIndex = 0
        if !query.isEmpty, let playingLine, let next = matches.firstIndex(where: { $0 >= playingLine }) {
            matchIndex = next
        }
        updateMatchLabel()
        let visible = tableView.rows(in: tableView.visibleRect)
        tableView.reloadData(forRowIndexes: IndexSet(integersIn: Range(visible) ?? 0..<0), columnIndexes: IndexSet(integer: 0))
        if moveSelection { revealMatch() }
    }

    private func updateMatchLabel() {
        if query.isEmpty {
            matchLabel.stringValue = ""
        } else if matches.isEmpty {
            matchLabel.stringValue = "No matches"
        } else {
            matchLabel.stringValue = "\(matchIndex + 1) of \(matches.count)"
        }
    }

    // Rows scrolled into view later pick up the highlight in viewFor:.

    func findNext() { step(by: 1) }
    func findPrevious() { step(by: -1) }

    private func step(by delta: Int) {
        if query.isEmpty { beginFind(); return }
        guard !matches.isEmpty else { NSSound.beep(); return }
        matchIndex = (matchIndex + delta + matches.count) % matches.count
        updateMatchLabel()
        revealMatch()
    }

    private func revealMatch() {
        guard matches.indices.contains(matchIndex) else { return }
        let row = rowForLine[matches[matchIndex]]
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        tableView.scrollRowToVisible(row)
    }

    // MARK: - Context menu and empty state

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard rows.indices.contains(row), case .line(let index) = rows[row] else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let time = subtitles[index].startTime
        let play = menu.addItem(withTitle: "Play from Here", action: #selector(contextPlay(_:)), keyEquivalent: "")
        play.representedObject = time
        let add = menu.addItem(withTitle: "Add Chapter Here", action: #selector(contextAdd(_:)), keyEquivalent: "")
        add.representedObject = time
        if delegate?.transcriptCanMoveSelectedChapter == true {
            let move = menu.addItem(withTitle: "Move Selected Chapter Here", action: #selector(contextMove(_:)), keyEquivalent: "")
            move.representedObject = time
        }
        menu.addItem(.separator())
        let copy = menu.addItem(withTitle: "Copy Line", action: #selector(contextCopy(_:)), keyEquivalent: "")
        copy.representedObject = subtitles[index].text
        for item in menu.items { item.target = self }
    }

    @objc private func contextPlay(_ sender: NSMenuItem) {
        if let time = sender.representedObject as? TimeInterval { delegate?.transcriptPlay(from: time) }
    }

    @objc private func contextAdd(_ sender: NSMenuItem) {
        if let time = sender.representedObject as? TimeInterval { delegate?.transcriptAddChapter(at: time) }
    }

    @objc private func contextMove(_ sender: NSMenuItem) {
        if let time = sender.representedObject as? TimeInterval { delegate?.transcriptMoveSelectedChapter(to: time) }
    }

    @objc private func contextCopy(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc func copy(_ sender: Any?) {
        guard let index = selectedLineIndex else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(subtitles[index].text, forType: .string)
    }

    @objc private func generateClicked() { delegate?.transcriptGenerate() }
    @objc private func importClicked() { delegate?.transcriptImport() }
    @objc private func cancelClicked() { delegate?.transcriptCancel() }
}
#endif
