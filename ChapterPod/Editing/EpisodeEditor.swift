//
//  EpisodeEditor.swift
//  ChapterPod
//
//  Every chapter edit on every platform goes through here, so every edit is
//  undoable. A chapter edit hands the new list to
//  DocumentState.replaceChapters, which keeps sync sparse, and records which
//  chapters it changed. Undo reverts only those chapters in whatever the list
//  is by then, so chapters that arrived from another device or from Siri in
//  the meantime are left alone. Redo comes for free: an undo is itself an edit.
//

import Combine
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@MainActor
final class EpisodeEditor: ObservableObject {
    let document: DocumentState
    let undoManager = UndoManager()

    /// The chapter list's selection. The inspector and menus read it.
    @Published var selectedChapterIDs: Set<UUID> = []

    /// Tells the chapter table to start editing a chapter's title.
    let renameRequests = PassthroughSubject<UUID, Never>()

    private var magicObserver: AnyCancellable?

    init(document: DocumentState) {
        self.document = document
        undoManager.levelsOfUndo = 200
        // AI chapters replace the list from outside the editor. The document
        // keeps the list they replaced until an editor turns it into an undo
        // step, so the step exists whether or not a screen was showing.
        if document.magicChaptersState != .generating { adoptMagicReplacement() }
        magicObserver = document.$magicChaptersState
            .sink { [weak self] state in
                if state == .completed { self?.adoptMagicReplacement() }
            }
    }

    /// Chapter edits are refused while AI chapters are being generated: the
    /// run replaces the list when it finishes, so an edit made meanwhile
    /// would be lost. Undo and Redo are edits too.
    var isLocked: Bool { document.magicChaptersState == .generating }

    var chapters: [Chapter] { document.episode?.chapters ?? [] }
    var duration: TimeInterval { document.episode?.duration ?? 0 }

    var selectedChapters: [Chapter] {
        chapters.filter { selectedChapterIDs.contains($0.id) }
    }

    /// The one selected chapter, when exactly one is selected.
    var singleSelectedChapter: Chapter? {
        let selected = selectedChapters
        return selected.count == 1 ? selected[0] : nil
    }

    // MARK: - Chapters

    /// One chapter as an edit found it and as it left it. `before` is nil
    /// for a chapter the edit added, `after` for one it removed.
    struct ChapterChange: Equatable {
        let id: UUID
        let before: Chapter?
        let after: Chapter?
    }

    /// Replaces the chapter list and records what changed for undo.
    /// Returns false when the edit was refused or changed nothing.
    @discardableResult
    func commit(_ newChapters: [Chapter], action: String) -> Bool {
        guard !isLocked else {
            Self.signalRefused()
            return false
        }
        let old = chapters
        var sorted = newChapters
        sorted.sortByStartTime()
        let changes = Self.changes(from: old, to: sorted)
        guard !changes.isEmpty else { return false }
        registerUndo(of: changes, action: action)
        document.replaceChapters(sorted)
        // Selection follows chapters that still exist.
        let ids = Set(sorted.map(\.id))
        selectedChapterIDs = selectedChapterIDs.filter { ids.contains($0) }
        return true
    }

    /// Records that something outside this editor (AI chapters, a text
    /// import) replaced the list, so Undo can put the previous one back.
    func recordExternalReplacement(previous: [Chapter], action: String) {
        let changes = Self.changes(from: previous, to: chapters)
        guard !changes.isEmpty else { return }
        registerUndo(of: changes, action: action)
    }

    private func registerUndo(of changes: [ChapterChange], action: String) {
        undoManager.registerUndo(withTarget: self) { editor in
            editor.commit(Self.reverting(changes, in: editor.chapters), action: action)
        }
        undoManager.setActionName(action)
    }

    private func adoptMagicReplacement() {
        guard let previous = document.takeChaptersReplacedByMagic() else { return }
        recordExternalReplacement(previous: previous, action: "Generate Chapters")
        selectedChapterIDs = []
    }

    /// The chapters that differ between two lists, by id.
    static func changes(from old: [Chapter], to new: [Chapter]) -> [ChapterChange] {
        let oldByID = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newByID = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var changes: [ChapterChange] = []
        for chapter in old where newByID[chapter.id] != chapter {
            changes.append(ChapterChange(id: chapter.id, before: chapter, after: newByID[chapter.id]))
        }
        for chapter in new where oldByID[chapter.id] == nil {
            changes.append(ChapterChange(id: chapter.id, before: nil, after: chapter))
        }
        return changes
    }

    /// `current` with `changes` taken back out. Only the chapters an edit
    /// touched move: one it added is removed, one it removed comes back, one
    /// it changed returns to how the edit found it. A changed chapter that
    /// has since been deleted elsewhere stays deleted.
    static func reverting(_ changes: [ChapterChange], in current: [Chapter]) -> [Chapter] {
        var list = current
        for change in changes {
            let index = list.firstIndex { $0.id == change.id }
            switch (change.before, change.after) {
            case (nil, _):
                if let index { list.remove(at: index) }
            case (let before?, nil):
                if let index { list[index] = before } else { list.append(before) }
            case (let before?, _?):
                if let index { list[index] = before }
            }
        }
        list.sortByStartTime()
        return list
    }

    @discardableResult
    func addChapter(at time: TimeInterval, title: String = "") -> UUID {
        let start = clamp(time)
        let chapter = Chapter(startTime: start, title: title)
        commit(chapters + [chapter], action: "Add Chapter")
        selectedChapterIDs = [chapter.id]
        return chapter.id
    }

    func deleteChapters(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        commit(chapters.filter { !ids.contains($0.id) }, action: ids.count == 1 ? "Delete Chapter" : "Delete Chapters")
    }

    func updateChapter(_ id: UUID, action: String, _ edit: (inout Chapter) -> Void) {
        var list = chapters
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        edit(&list[index])
        list[index].startTime = clamp(list[index].startTime)
        commit(list, action: action)
    }

    func setTitle(_ id: UUID, _ title: String) {
        updateChapter(id, action: "Rename Chapter") { $0.title = title }
    }

    func setStart(_ id: UUID, _ time: TimeInterval) {
        updateChapter(id, action: "Change Start Time") { $0.startTime = time }
    }

    func setLink(_ id: UUID, _ url: URL?) {
        updateChapter(id, action: "Change Link") { $0.linkURL = url }
    }

    func setImage(_ id: UUID, _ data: Data?) {
        updateChapter(id, action: data == nil ? "Remove Chapter Image" : "Set Chapter Image") { $0.imageData = data }
    }

    func nudge(_ ids: Set<UUID>, by delta: TimeInterval) {
        guard !ids.isEmpty else { return }
        var list = chapters
        for index in list.indices where ids.contains(list[index].id) {
            // Round to a tenth so repeated fine nudges don't drift.
            let moved = ((list[index].startTime + delta) * 10).rounded() / 10
            list[index].startTime = clamp(moved)
        }
        commit(list, action: "Nudge Chapter")
    }

    func replaceAll(_ newChapters: [Chapter], action: String) {
        commit(newChapters, action: action)
        selectedChapterIDs = []
    }

    private func clamp(_ time: TimeInterval) -> TimeInterval {
        let upper = duration > 0 ? duration : .greatestFiniteMagnitude
        return min(max(0, time), upper)
    }

    // MARK: - Episode metadata

    func setEpisodeTitle(_ title: String) {
        let old = document.episode?.title ?? ""
        guard title != old else { return }
        undoManager.registerUndo(withTarget: self) { $0.setEpisodeTitle(old) }
        undoManager.setActionName("Change Title")
        document.updateEpisodeTitle(title)
    }

    func setShowName(_ name: String?) {
        let old = document.episode?.showName
        let new = (name?.isEmpty ?? true) ? nil : name
        guard new != old else { return }
        undoManager.registerUndo(withTarget: self) { $0.setShowName(old) }
        undoManager.setActionName("Change Show Name")
        document.updateShowName(new)
    }

    func setArtwork(_ data: Data?) {
        let old = document.episode?.artwork
        guard data != old else { return }
        undoManager.registerUndo(withTarget: self) { $0.setArtwork(old) }
        undoManager.setActionName(data == nil ? "Remove Artwork" : "Set Artwork")
        document.setEpisodeArtwork(data)
    }

    // MARK: - Text

    static func chaptersAsText(_ chapters: [Chapter]) -> String {
        chapters.map { "\(TimeFormatter.string(from: $0.startTime)) - \($0.title)" }.joined(separator: "\n")
    }

    /// The edit was refused (AI chapters are still being generated).
    static func signalRefused() {
        #if os(macOS)
        NSSound.beep()
        #else
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }
}
