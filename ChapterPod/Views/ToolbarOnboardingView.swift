//
//  ToolbarOnboardingView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/4/26.
//

import SwiftUI

struct ToolbarOnboardingView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 24) {
            Text("Quick Guide")
                .font(.largeTitle)
                .fontWeight(.bold)

            Text("The toolbar groups everything by what it changes:")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 16) {
                #if os(macOS)
                if AudioEnhancementService.isAvailable {
                    ToolbarFeatureRow(
                        icon: "waveform",
                        title: "Audio",
                        description: "Reduce noise and level the volume, or go back to the original"
                    )
                }
                #endif

                ToolbarFeatureRow(
                    icon: "captions.bubble",
                    title: "Transcript",
                    description: "Make a transcript on this device, or import and save SRT and VTT files"
                )

                ToolbarFeatureRow(
                    icon: "list.bullet",
                    title: "Chapters",
                    description: "Generate chapters from the transcript, or paste timestamps from show notes"
                )

                ToolbarFeatureRow(
                    icon: "square.and.arrow.up",
                    title: "Export MP3",
                    description: "Save your MP3 with the chapters embedded"
                )
            }
            .padding(.vertical)

            Button {
                dismiss()
            } label: {
                Text("Get Started")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(24)
        .frame(maxWidth: 400)
        #if os(macOS)
        .frame(minWidth: 360)
        #endif
    }
}

private struct ToolbarFeatureRow: View {
    let icon: String
    let title: String
    let description: String

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 32)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .fontWeight(.medium)

                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

#Preview {
    ToolbarOnboardingView()
}
