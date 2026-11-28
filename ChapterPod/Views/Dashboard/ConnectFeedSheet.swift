//
//  ConnectFeedSheet.swift
//  ChapterPod
//
//  Attaches a feed to an existing feed-less show (usually one migrated from
//  the old Show Profiles), keeping its artwork and place in the sidebar.
//  Styled to match AddShowSheet.
//

import SwiftUI

struct ConnectFeedSheet: View {
    let showID: UUID

    @EnvironmentObject private var showStore: ShowStore
    @Environment(\.dismiss) private var dismiss

    @State private var source: AddShowSheet.AddSource = .applePodcasts
    @State private var feedInput = ""
    @State private var isLoading = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            SheetHeader(title: "Connect Feed", confirmTitle: "Connect", confirmDisabled: confirmDisabled) {
                dismiss()
            } onConfirm: {
                Task { await connect() }
            }

            Divider()

            VStack(alignment: .leading, spacing: 24) {
                Picker("Connect from", selection: $source) {
                    ForEach(AddShowSheet.AddSource.allCases, id: \.self) { source in
                        Text(source.rawValue).tag(source)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                FeedURLField(source: source, text: $feedInput) {
                    Task { await connect() }
                }

                Label(
                    "The show keeps its artwork. Episode info and links come from the feed.",
                    systemImage: "info.circle"
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                if isLoading {
                    SheetLoadingRow(text: "Fetching show...")
                }

                Spacer()
            }
            .padding(24)
        }
        #if os(macOS)
        .frame(width: 420, height: 300)
        #endif
        .background(SheetStyle.backgroundColor)
        .alert("Couldn't Connect Feed", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK") { errorMessage = nil }
        } message: {
            if let errorMessage {
                Text(errorMessage)
            }
        }
    }

    private var confirmDisabled: Bool {
        feedInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isLoading
    }

    private func connect() async {
        let input = feedInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, let existing = showStore.show(id: showID) else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let fetched = try await ShowFeedService.fetchShow(source: source.feedSource, input: input)
            if showStore.shows.contains(where: { $0.podcastId == fetched.podcastId && $0.id != existing.id }) {
                errorMessage = "Another show is already using this feed."
                return
            }
            showStore.update(ShowFeedService.connect(fetched: fetched, into: existing))
            dismiss()
        } catch {
            switch source {
            case .applePodcasts:
                errorMessage = error.localizedDescription
            case .rssFeed:
                errorMessage = "Couldn't read that RSS feed. Check the URL and try again."
            }
        }
    }
}
