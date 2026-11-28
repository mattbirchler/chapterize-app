//
//  TextChapterImportView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/2/26.
//

import SwiftUI

struct TextChapterImportView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var inputText: String = ""
    /// Import replaces the whole chapter list, artwork and links included, so
    /// it asks first when there is something to lose (as Magic Chapters does).
    @State private var showReplaceConfirmation = false

    private var existingChapterCount: Int {
        appState.currentEpisode?.chapters.count ?? 0
    }
    @FocusState private var isTextEditorFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                #if os(macOS)
                macOSLayout
                #else
                iOSLayout
                #endif
            }
            .navigationTitle("Import Chapters from Text")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismiss()
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        if existingChapterCount > 0 {
                            showReplaceConfirmation = true
                        } else {
                            performImport()
                        }
                    }
                    .disabled(!canImport)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .confirmationDialog(
                existingChapterCount == 1
                    ? "Replace the existing chapter?"
                    : "Replace the existing \(existingChapterCount) chapters?",
                isPresented: $showReplaceConfirmation,
                titleVisibility: .visible
            ) {
                Button("Replace Chapters", role: .destructive) {
                    performImport()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Importing builds a new list from the text. The current chapters, including any artwork and links, will be removed.")
            }
        }
        .onAppear {
            if ScreenshotDemo.isActive {
                // Prefill sample text and keep the keyboard out of screenshots
                inputText = ScreenshotDemo.sampleImportText
            } else {
                populateFromClipboard()
                isTextEditorFocused = true
            }
        }
    }

    // MARK: - Layouts

    private var iOSLayout: some View {
        VStack(spacing: 16) {
            instructionsView

            TextEditor(text: $inputText)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 150)
                .overlay(placeholderOverlay)
                .focused($isTextEditorFocused)
                .scrollContentBackground(.hidden)
                .background(.gray.opacity(0.1))
                .cornerRadius(8)
                .onKeyPress { keyPress in
                    if keyPress.key == .return && keyPress.modifiers.contains(.command) && canImport {
                        performImport()
                        return .handled
                    }
                    return .ignored
                }

            Divider()

            previewSection

            Spacer()
        }
        .padding()
    }

    private var macOSLayout: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                instructionsView

                TextEditor(text: $inputText)
                    .font(.system(.body, design: .monospaced))
                    .overlay(placeholderOverlay)
                    .focused($isTextEditorFocused)
                    .onKeyPress { keyPress in
                        if keyPress.key == .return && keyPress.modifiers.contains(.command) && canImport {
                            performImport()
                            return .handled
                        }
                        return .ignored
                    }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                previewSection
            }
            .frame(minWidth: 250)
        }
        .padding()
        .frame(minWidth: 600, minHeight: 400)
    }

    // MARK: - Components

    private var instructionsView: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Paste chapters in YouTube format:")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var placeholderOverlay: some View {
        Group {
            if inputText.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Example:\n0:00 - Introduction\n1:23 - Main Topic\n5:00 - Conclusion")
                        .foregroundStyle(.tertiary)
                        .font(.system(.body, design: .monospaced))
                        .padding(8)
                    Spacer()
                }
                .allowsHitTesting(false)
            }
        }
    }

    private var previewSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Preview")
                    .font(.headline)
                Spacer()
                Text("\(parsedChapters.count) chapters")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()

            if parsedChapters.isEmpty {
                Text("Enter chapters to see preview...")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(parsedChapters, id: \.lineNumber) { chapter in
                            HStack(spacing: 8) {
                                Text(TimeFormatter.string(from: chapter.startTime))
                                    .font(.system(.body, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 60, alignment: .trailing)
                                Text(chapter.title)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Logic

    private var parsedChapters: [TextChapterService.ParsedChapter] {
        TextChapterService.previewChapters(from: inputText)
    }

    private var canImport: Bool {
        !parsedChapters.isEmpty
    }

    private func performImport() {
        appState.importChaptersFromText(inputText)

        // Only dismiss if import succeeded (no error set)
        if appState.errorMessage == nil {
            dismiss()
        }
    }

    private func populateFromClipboard() {
        #if os(iOS)
        if let text = UIPasteboard.general.string {
            let preview = TextChapterService.previewChapters(from: text)
            if !preview.isEmpty {
                inputText = text
            }
        }
        #elseif os(macOS)
        if let text = NSPasteboard.general.string(forType: .string) {
            let preview = TextChapterService.previewChapters(from: text)
            if !preview.isEmpty {
                inputText = text
            }
        }
        #endif
    }
}

#Preview {
    TextChapterImportView()
        .environmentObject(AppState())
}
