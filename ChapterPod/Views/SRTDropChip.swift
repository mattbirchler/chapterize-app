//
//  SRTDropChip.swift
//  ChapterPod
//
//  A compact drop target for importing SRT/VTT transcripts. Appears when a
//  file drag enters the editor; accepts .srt and .vtt files and forwards
//  the URL to the supplied handler.
//

import SwiftUI
import UniformTypeIdentifiers

struct SRTDropChip: View {
    @Binding var isHovering: Bool
    var hasExistingTranscript: Bool = false
    let onImport: (URL) -> Void

    private var chipWidth: CGFloat {
        #if os(iOS)
        return 340
        #else
        return 320
        #endif
    }

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: isHovering ? "captions.bubble.fill" : "captions.bubble")
                .font(.system(size: 36, weight: .semibold))
                .foregroundStyle(isHovering ? Color.accentColor : .secondary)
                .symbolEffect(.bounce, value: isHovering)

            VStack(alignment: .leading, spacing: 4) {
                Text("Drop SRT or VTT")
                    .font(.title3)
                    .fontWeight(.bold)
                    .foregroundStyle(isHovering ? Color.accentColor : .primary)
                Text(hasExistingTranscript ? "to replace transcript" : "to import transcript")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(width: chipWidth)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 18)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: 18)
                    .fill(Color.accentColor.opacity(isHovering ? 0.18 : 0))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18)
                .strokeBorder(
                    isHovering ? Color.accentColor : Color.secondary.opacity(0.25),
                    style: StrokeStyle(lineWidth: isHovering ? 3 : 1.5,
                                       dash: isHovering ? [] : [6, 4])
                )
        )
        .shadow(color: isHovering ? Color.accentColor.opacity(0.35) : .black.opacity(0.18),
                radius: isHovering ? 18 : 10,
                x: 0,
                y: isHovering ? 8 : 5)
        .scaleEffect(isHovering ? 1.08 : 1.0)
        .animation(.spring(response: 0.28, dampingFraction: 0.7), value: isHovering)
        .onDrop(of: [.fileURL], isTargeted: $isHovering) { providers in
            handleDrop(providers: providers)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first,
              provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { data, _ in
            guard let data = data as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  ["srt", "vtt"].contains(url.pathExtension.lowercased())
            else { return }
            Task { @MainActor in
                onImport(url)
            }
        }
        return true
    }
}

/// Wires the editor-level passive file-drag detector to a `SRTDropChip` that
/// floats above the content.
///
/// Visibility tracks `isEditorTargeted || isChipHovered`. The chip's own
/// drop target captures hover priority from the editor's drop target — so
/// when the cursor moves over the chip, `isEditorTargeted` flips false. We
/// keep the chip on screen by also watching the chip's own targeting state.
struct SRTDropChipOverlay: ViewModifier {
    @Binding var isEditorTargeted: Bool
    let isEnabled: Bool
    var hasExistingTranscript: Bool = false
    let onImport: (URL) -> Void

    @State private var isChipHovered = false

    private var isVisible: Bool { isEnabled && (isEditorTargeted || isChipHovered) }

    func body(content: Content) -> some View {
        content
            .onDrop(of: [.fileURL], isTargeted: $isEditorTargeted) { _ in
                // Non-consuming: SRTDropChip handles SRT drops itself. Returning
                // false keeps child drop targets (chapter row images, artwork)
                // uncontested by this editor-level target.
                false
            }
            .overlay(alignment: .bottomTrailing) {
                if isVisible {
                    SRTDropChip(isHovering: $isChipHovered, hasExistingTranscript: hasExistingTranscript, onImport: onImport)
                        .padding(.trailing, 24)
                        .padding(.bottom, 100)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.22), value: isVisible)
    }
}

#Preview("Idle") {
    StatefulPreviewWrapper(false) { isHovering in
        SRTDropChip(isHovering: isHovering, onImport: { _ in })
            .padding(40)
            .background(Color.gray.opacity(0.2))
    }
}

#Preview("Hovered") {
    StatefulPreviewWrapper(true) { isHovering in
        SRTDropChip(isHovering: isHovering, onImport: { _ in })
            .padding(40)
            .background(Color.gray.opacity(0.2))
    }
}

private struct StatefulPreviewWrapper<Value, Content: View>: View {
    @State private var value: Value
    let content: (Binding<Value>) -> Content

    init(_ initial: Value, @ViewBuilder content: @escaping (Binding<Value>) -> Content) {
        _value = State(initialValue: initial)
        self.content = content
    }

    var body: some View {
        content($value)
    }
}
