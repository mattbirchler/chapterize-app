//
//  TranscriptProgressView.swift
//  ChapterPod
//
//  Shown in the transcript column while a transcription is running, so the
//  progress is visible in place of the (not-yet-existing) transcript rather
//  than only in the toolbar button.
//

import SwiftUI

struct TranscriptProgressView: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "captions.bubble")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(.secondary)

            Text("Transcribing...")
                .font(.headline)

            VStack(spacing: 6) {
                ProgressView(value: appState.transcriptionProgress)
                    .progressViewStyle(.linear)

                if appState.transcriptionProgress > 0 {
                    Text("\(Int(appState.transcriptionProgress * 100))%")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: 320)

            Button("Cancel") {
                appState.cancelTranscription()
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#Preview {
    TranscriptProgressView()
        .environmentObject(AppState())
}
