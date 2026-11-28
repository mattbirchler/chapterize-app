//
//  AddChapterView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI

struct AddChapterView: View {
    @EnvironmentObject private var appState: AppState
    @State private var timeInput: String = "0:00"
    @State private var titleInput: String = ""
    @FocusState private var focusedField: FocusedField?

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// The keyboard should never open itself on iPhone; wide layouts keep the
    /// convenience focus.
    private var shouldAutoFocus: Bool {
        #if os(iOS)
        return horizontalSizeClass != .compact
        #else
        return true
        #endif
    }

    enum FocusedField {
        case time
        case title
    }

    var body: some View {
        HStack(spacing: 12) {
            TextField("0:00", text: $timeInput)
                .font(.system(.body, design: .monospaced))
                .frame(width: 80)
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #endif
                .focused($focusedField, equals: .time)

            TextField("New chapter title", text: $titleInput)
                #if os(macOS)
                .textFieldStyle(.roundedBorder)
                #endif
                .focused($focusedField, equals: .title)
                .onSubmit {
                    addChapter()
                }

            Button("Add") {
                addChapter()
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canAddChapter)
        }
        .onAppear {
            // Keep the keyboard out of App Store screenshots
            if !ScreenshotDemo.isActive && shouldAutoFocus {
                focusedField = .title
            }
        }
        .onChange(of: appState.pendingChapterTime) { _, newTime in
            if let time = newTime {
                timeInput = TimeFormatter.string(from: time)
                titleInput = ""
                focusedField = .title
                appState.pendingChapterTime = nil
            }
        }
        #if os(iOS)
        // iPhone: tapping the time field selects its whole value so a new
        // time can be typed straight over it.
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) { note in
            guard horizontalSizeClass == .compact,
                  let textField = note.object as? UITextField else { return }
            DispatchQueue.main.async {
                if focusedField == .time {
                    textField.selectAll(nil)
                }
            }
        }
        #endif
    }

    private var canAddChapter: Bool {
        guard !titleInput.trimmingCharacters(in: .whitespaces).isEmpty else {
            return false
        }
        guard TimeFormatter.timeInterval(from: timeInput) != nil else {
            return false
        }
        return true
    }

    private func addChapter() {
        guard let time = TimeFormatter.timeInterval(from: timeInput) else { return }
        let title = titleInput.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }

        appState.addChapter(startTime: time, title: title)

        // Reset inputs and increment time by 5 minutes
        let nextTime = time + (5 * 60)
        timeInput = TimeFormatter.string(from: nextTime)
        titleInput = ""
        // iPhone: adding dismisses the keyboard so the list comes back;
        // wide layouts keep focus for rapid sequential entry.
        if shouldAutoFocus {
            focusedField = .time
        } else {
            focusedField = nil
        }
    }
}

#Preview {
    AddChapterView()
        .environmentObject(AppState())
        .padding()
}
