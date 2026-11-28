//
//  AssociateShowSheet.swift
//  ChapterPod
//
//  Offered after importing an audio file: pick a show to prefill the
//  episode's show name and artwork, or keep it unassociated. Ported from the
//  Podcast Dashboard project.
//

import SwiftUI

struct AssociateShowSheet: View {
    let shows: [Show]
    var onAssociate: (Show) -> Void
    var onSkip: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Associate with a Show")
                    .font(.headline)
                Text("Prefill this episode's show name and artwork from one of your shows.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(20)

            Divider()

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(shows) { show in
                        Button {
                            onAssociate(show)
                            dismiss()
                        } label: {
                            showRow(show)
                        }
                        .buttonStyle(.plain)
                        Divider()
                    }
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            HStack {
                Spacer()
                Button("Keep Unassociated") {
                    onSkip()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
            }
            .padding(20)
        }
        #if os(macOS)
        .frame(width: 460, height: 460)
        #else
        .presentationDetents([.medium, .large])
        #endif
    }

    private func showRow(_ show: Show) -> some View {
        HStack(spacing: 12) {
            ShowArtworkView(show: show, cornerRadius: 6)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(show.title)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                if !show.artistName.isEmpty {
                    Text(show.artistName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }
}
