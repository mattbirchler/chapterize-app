//
//  ModeSwitcher.swift
//  ChapterPod
//

import SwiftUI

/// Prominent Studio/Dashboard switcher shown as a pair of big icon buttons at
/// the top of the sidebar, so switching modes happens in the same place the
/// document/show lists live.
struct ModeSwitcher: View {
    @Binding var mode: AppMode

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    /// Collapsed, the list below is inset-grouped, so the switcher lines up
    /// with its cards rather than sitting wider than them.
    private var horizontalPadding: CGFloat {
        #if os(iOS)
        return horizontalSizeClass == .compact ? 20 : 10
        #else
        return 10
        #endif
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppMode.allCases) { candidate in
                ModeButton(
                    mode: candidate,
                    isSelected: candidate == mode
                ) {
                    mode = candidate
                }
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

private struct ModeButton: View {
    let mode: AppMode
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                Image(systemName: mode.icon)
                    .font(.system(size: 20, weight: .medium))
                    // airpods.max ships hierarchical layers that render as grey
                    // ear cups against the selected tile's accent fill.
                    .symbolRenderingMode(.monochrome)
                Text(mode.title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 10)
                    .fill(isSelected ? Color.accentColor : Color.secondary.opacity(0.12))
            )
            .foregroundStyle(isSelected ? Color.white : Color.primary)
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(mode.title)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

// MARK: - Collapsed sidebar chrome

/// Both sidebars are a ModeSwitcher over a List. On regular width the pair sits
/// on the sidebar's own material and reads as one surface. Collapsed (iPhone,
/// iPhone Duo closed) the list brings a grouped grey background that the
/// switcher above it did not share, leaving a white block with a seam under
/// it. This puts both on the grouped background.
struct CollapsedSidebarChrome: ViewModifier {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        if horizontalSizeClass == .compact {
            content
                .scrollContentBackground(.hidden)
                .background(Color(uiColor: .systemGroupedBackground))
        } else {
            content
        }
        #else
        content
        #endif
    }
}

/// The hairline under the switcher; only drawn where the sidebar is a column
/// of its own, since collapsed it was the visible half of the seam.
struct SidebarSwitcherDivider: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    var body: some View {
        #if os(iOS)
        if horizontalSizeClass != .compact {
            Divider()
        }
        #else
        Divider()
        #endif
    }
}

#Preview {
    ModeSwitcher(mode: .constant(.studio))
        .frame(width: 250)
        .padding()
}
