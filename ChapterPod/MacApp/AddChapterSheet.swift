//
//  AddChapterSheet.swift
//  ChapterPod
//
//  Add Chapter… (Command+Return): type a time and a title in one step, for
//  entering chapters from notes without touching the playhead. "Add Another"
//  keeps the sheet open and moves the time on five minutes, like the add row
//  in earlier versions.
//

#if os(macOS)
import SwiftUI

struct AddChapterSheet: View {
    let duration: TimeInterval
    /// Adds a chapter. Returns false when the edit was refused.
    let onAdd: (TimeInterval, String) -> Bool
    let onDone: () -> Void

    @State private var time: String
    @State private var title = ""
    @State private var added = 0
    @FocusState private var focus: Field?

    private enum Field { case time, title }

    init(initialTime: TimeInterval, duration: TimeInterval,
         onAdd: @escaping (TimeInterval, String) -> Bool, onDone: @escaping () -> Void) {
        self.duration = duration
        self.onAdd = onAdd
        self.onDone = onDone
        _time = State(initialValue: MacTime.format(initialTime))
    }

    private var parsedTime: TimeInterval? {
        guard let value = MacTime.parse(time) else { return nil }
        if duration > 0, value > duration { return nil }
        return value
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add Chapter")
                .font(.headline)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 10) {
                GridRow {
                    Text("Start").foregroundStyle(.secondary)
                    TextField("0:00", text: $time)
                        .font(.body.monospacedDigit())
                        .frame(width: 90)
                        .focused($focus, equals: .time)
                        .onSubmit { focus = .title }
                }
                GridRow {
                    Text("Title").foregroundStyle(.secondary)
                    TextField("Chapter title", text: $title)
                        .focused($focus, equals: .title)
                        .onSubmit { add(keepOpen: false) }
                }
            }
            Text(hint)
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(parsedTime == nil ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            HStack {
                Button("Cancel", role: .cancel, action: onDone)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Add Another") { add(keepOpen: true) }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(parsedTime == nil)
                Button("Add") { add(keepOpen: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(parsedTime == nil)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focus = .title }
    }

    private var hint: String {
        if parsedTime == nil {
            return duration > 0
                ? "Enter a time up to \(MacTime.format(duration)), like 12:34 or 1:02:03."
                : "Enter a time like 12:34 or 1:02:03."
        }
        if added > 0 {
            return "\(added) chapter\(added == 1 ? "" : "s") added. Command-Return adds another."
        }
        return "Command-Return adds this one and keeps the sheet open."
    }

    private func add(keepOpen: Bool) {
        guard let start = parsedTime else { return }
        guard onAdd(start, title.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            onDone()
            return
        }
        guard keepOpen else { return onDone() }
        added += 1
        title = ""
        let next = start + 300
        time = MacTime.format(duration > 0 ? min(next, duration) : next)
        focus = .title
    }
}
#endif
