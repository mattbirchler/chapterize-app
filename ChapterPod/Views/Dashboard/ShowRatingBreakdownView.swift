//
//  ShowRatingBreakdownView.swift
//  ChapterPod
//
//  Per-country ratings for a show, shown from the rating stat tile. Sweeping
//  every storefront costs one page download each, so it runs only when the
//  user opens this, and is cached for 24 hours like the single-store rating.
//

import SwiftUI

struct ShowRatingBreakdownView: View {
    let showID: UUID

    @EnvironmentObject private var showStore: ShowStore
    @State private var isLoading = false

    private var show: Show? { showStore.show(id: showID) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Ratings by Country")
                .font(.headline)

            if let show, let ratings = show.storefrontRatings, !ratings.isEmpty {
                combinedRow(for: ratings)
                Divider()
                countryList(ratings)
            } else if isLoading {
                loadingRow
            } else {
                Text("No ratings found.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            if isLoading, let show, show.storefrontRatings?.isEmpty == false {
                loadingRow
            }
        }
        .padding(16)
        .frame(width: 260)
        .task(id: showID) {
            await loadIfNeeded()
        }
    }

    private func combinedRow(for ratings: [StorefrontRating]) -> some View {
        Group {
            if let combined = ShowRatingService.combined(ratings) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Worldwide")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(String(format: "%.2f", combined.average))
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Text(combined.count == 1 ? "1 rating" : "\(combined.count) ratings")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func countryList(_ ratings: [StorefrontRating]) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(ratings) { rating in
                    HStack(alignment: .firstTextBaseline) {
                        Text(rating.countryName)
                            .font(.subheadline)
                            .lineLimit(1)
                        Spacer()
                        Text(String(format: "%.1f", rating.average))
                            .font(.subheadline)
                            .monospacedDigit()
                        Text(rating.count == 1 ? "1 rating" : "\(rating.count) ratings")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .frame(maxHeight: 260)
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text("Checking stores...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func loadIfNeeded() async {
        guard let current = show else { return }
        guard ShowRatingService.needsRefresh(fetchedAt: current.storefrontRatingsFetchedAt) else { return }

        isLoading = true
        defer { isLoading = false }

        guard let updated = await ShowRatingService.refreshStorefrontRatingsIfNeeded(current),
              !Task.isCancelled
        else { return }

        guard var latest = showStore.show(id: showID) else { return }
        latest.storefrontRatings = updated.storefrontRatings
        latest.storefrontRatingsFetchedAt = updated.storefrontRatingsFetchedAt
        showStore.update(latest)
    }
}
