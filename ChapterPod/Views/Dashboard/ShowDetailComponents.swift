//
//  ShowDetailComponents.swift
//  ChapterPod
//
//  Small pieces of the show detail page: stat tiles, app link chips, and
//  feed episode rows. Ported from the Podcast Dashboard project.
//

import SwiftUI

// MARK: - Stat Tile

/// One header stat: a bold value over a small uppercase caption, on a
/// translucent tile that sits on the hero gradient.
struct StatTile: View {
    let value: String
    let caption: String
    /// Set in a single row of tiles, where an equal split would otherwise wrap
    /// a long value ("3 minutes ago") while a short one ("126") has room to
    /// spare. Holding the natural width makes the row share space by need.
    var holdsValueWidth = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline)
                .fixedSize(horizontal: holdsValueWidth, vertical: false)
            Text(caption)
                .font(.caption2)
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 9))
    }
}

// MARK: - Cadence Tile

/// Header stat showing how often the show publishes: a sparkline of the
/// recent gaps between episodes over a "Weekly · Fridays" style caption.
struct CadenceTile: View {
    let cadence: ReleaseCadence
    let tint: Color
    /// In a row of equal-width tiles this is the widest caption, so it is the
    /// one that truncates. Holding it at full width makes the row give this
    /// tile what it needs and share the rest.
    var holdsCaptionWidth = false

    private var caption: String {
        if let weekday = cadence.weekdayName() {
            return "\(cadence.label) · \(weekday)"
        }
        return cadence.label
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(Array(cadence.recentGapsDays.enumerated()), id: \.offset) { _, gap in
                    let maxGap = cadence.recentGapsDays.max() ?? 1
                    Capsule()
                        .fill(tint)
                        .frame(width: 4, height: 4 + 10 * (maxGap > 0 ? gap / maxGap : 0))
                }
            }
            .frame(height: 15, alignment: .bottom)

            Text(caption)
                .font(.caption2)
                .textCase(.uppercase)
                .kerning(0.5)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .fixedSize(horizontal: holdsCaptionWidth, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 9))
        .help(cadence.sparklineDescription)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Release cadence: \(caption)")
        .accessibilityHint(cadence.sparklineDescription)
    }
}

// MARK: - App Link Chip

/// Header chip for a podcast app/service. `.link` opens the service; `.add`
/// renders a dashed "+ Title" chip that triggers the add-URL flow.
struct AppLinkChip: View {
    enum Kind {
        case link(URL)
        case add(() -> Void)
    }

    let title: String
    let tint: Color
    let kind: Kind

    var body: some View {
        switch kind {
        case .link(let url):
            Link(destination: url) { linkLabel }
                .buttonStyle(.plain)
        case .add(let action):
            Button(action: action) {
                HStack(spacing: 5) {
                    Image(systemName: "plus")
                        .font(.caption2.weight(.semibold))
                    Text(title)
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .overlay(
                    Capsule().strokeBorder(
                        Color.secondary.opacity(0.5),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                    )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private var linkLabel: some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .contentShape(Capsule())
            .glassEffect(.regular.tint(tint).interactive())
    }
}

// MARK: - Action Chip

/// Quiet accent-tinted capsule button used for episode and info actions.
/// With `showsCopiedFeedback`, the chip flashes a green "Copied" state after
/// its action fires.
struct ActionChip: View {
    let label: String
    var systemImage: String? = nil
    var isCompact = false
    var showsCopiedFeedback = false
    let action: () -> Void

    @State private var showCopied = false

    var body: some View {
        Button {
            action()
            guard showsCopiedFeedback else { return }
            withAnimation { showCopied = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                withAnimation { showCopied = false }
            }
        } label: {
            HStack(spacing: 4) {
                if showCopied {
                    Image(systemName: "checkmark")
                } else if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(showCopied ? "Copied" : label)
            }
            .font((isCompact ? Font.caption2 : .caption).weight(.medium))
            .foregroundStyle(showCopied ? Color.green : Color.accentColor)
            .padding(.horizontal, isCompact ? 8 : 11)
            .padding(.vertical, isCompact ? 3 : 5)
            .background(
                (showCopied ? Color.green : Color.accentColor).opacity(0.12),
                in: Capsule()
            )
        }
        .buttonStyle(.plain)
    }
}
