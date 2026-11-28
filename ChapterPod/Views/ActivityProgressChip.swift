//
//  ActivityProgressChip.swift
//  ChapterPod
//
//  A compact floating capsule showing progress for a background audio task
//  (enhancement, MP3 conversion, iCloud audio download). Replaces the old
//  full-width banners: it is overlaid on the editor rather than inserted
//  above it, so appearing and disappearing never reflows the content.
//

import SwiftUI

struct ActivityProgressChip: View {
    let systemImage: String
    let label: String
    /// Fraction complete. `nil` renders an indeterminate spinner instead of
    /// the ring (CKSyncEngine reports no per-asset transfer progress).
    let progress: Double?
    /// When set, the chip ends with a Cancel button for the job it shows.
    /// The toolbar used to turn into a stop button while a job ran; the chip
    /// is where the job is, so Cancel lives here instead.
    var onCancel: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 10) {
            if let progress {
                progressRing(progress)
            } else {
                ProgressView()
                    .controlSize(.small)
            }

            Text(label)
                .font(.subheadline)
                .fontWeight(.medium)

            if let progress {
                Text("\(Int(progress * 100))%")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            if let onCancel {
                Button(action: onCancel) {
                    Label("Cancel", systemImage: "xmark.circle.fill")
                        .labelStyle(.iconOnly)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Cancel")
                .accessibilityLabel("Cancel \(label)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Capsule().fill(.regularMaterial))
        .overlay(
            Capsule()
                .strokeBorder(Color.secondary.opacity(0.2), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.15), radius: 10, x: 0, y: 4)
    }

    private func progressRing(_ progress: Double) -> some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.25), lineWidth: 2.5)
            Circle()
                // A sliver at 0% so the ring reads as determinate immediately
                .trim(from: 0, to: max(progress, 0.03))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.3), value: progress)

            Image(systemName: systemImage)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
        }
        .frame(width: 20, height: 20)
    }
}

#Preview("Determinate") {
    VStack(spacing: 20) {
        ActivityProgressChip(systemImage: "wand.and.stars", label: "Measuring loudness", progress: 0.0)
        ActivityProgressChip(systemImage: "wand.and.stars", label: "Reducing noise and leveling", progress: 0.42) {}
        ActivityProgressChip(systemImage: "arrow.triangle.2.circlepath", label: "Converting to MP3...", progress: 0.87)
    }
    .padding(40)
    .background(Color.gray.opacity(0.2))
}

#Preview("Indeterminate") {
    ActivityProgressChip(systemImage: "icloud.and.arrow.down", label: "Downloading from iCloud", progress: nil)
        .padding(40)
        .background(Color.gray.opacity(0.2))
}
