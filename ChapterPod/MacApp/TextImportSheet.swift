//
//  TextImportSheet.swift
//  ChapterPod
//
//  Paste "TIME - Title" lines, see what will be imported, then replace the
//  chapters or add to them. Either way the import is one undo step.
//

#if os(macOS)
import SwiftUI

struct TextImportSheet: View {
    @State private var text: String
    let hasChapters: Bool
    /// (chapters, replace). Nil chapters means cancelled.
    let onFinish: ([Chapter]?, Bool) -> Void

    init(initialText: String, hasChapters: Bool, onFinish: @escaping ([Chapter]?, Bool) -> Void) {
        _text = State(initialValue: initialText)
        self.hasChapters = hasChapters
        self.onFinish = onFinish
    }

    private var preview: [TextChapterService.ParsedChapter] {
        TextChapterService.previewChapters(from: text)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import Chapters from Text")
                .font(.headline)
            Text("One chapter per line, like \u{201C}12:34 - Listener mail\u{201D}. Times can be M:SS or H:MM:SS.")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                TextEditor(text: $text)
                    .font(.system(.body, design: .monospaced))
                    .frame(minWidth: 280, minHeight: 260)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor)))
                List(Array(preview.enumerated()), id: \.offset) { _, chapter in
                    HStack {
                        Text(TimeFormatter.string(from: chapter.startTime))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text(chapter.title).lineLimit(1)
                    }
                }
                .frame(minWidth: 240, minHeight: 260)
            }
            HStack {
                Text(preview.isEmpty ? "No chapters found yet" : "\(preview.count) chapter\(preview.count == 1 ? "" : "s") found")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { onFinish(nil, false) }
                    .keyboardShortcut(.cancelAction)
                if hasChapters {
                    Button("Add to Chapters") { finish(replace: false) }
                        .disabled(preview.isEmpty)
                }
                Button(hasChapters ? "Replace Chapters" : "Import") { finish(replace: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(preview.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 640)
    }

    private func finish(replace: Bool) {
        onFinish(preview.map { Chapter(startTime: $0.startTime, title: $0.title) }, replace)
    }
}
#endif
