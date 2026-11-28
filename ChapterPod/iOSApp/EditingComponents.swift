//
//  EditingComponents.swift
//  ChapterPod
//
//  Small pieces the iPhone and iPad episode screens share: the
//  confirmation toast, the image chooser, and the chapter timeline.
//

#if os(iOS)
import PhotosUI
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Toast

/// A short confirmation that something happened ("Copied 9 chapters",
/// "Chapter added at 12:43"), with an optional follow-up action.
@MainActor
final class ToastCenter: ObservableObject {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let message: String
        let systemImage: String
        let actionTitle: String?
        let action: (() -> Void)?

        static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
    }

    @Published private(set) var current: Toast?

    func show(_ message: String, systemImage: String = "checkmark.circle.fill",
              actionTitle: String? = nil, action: (() -> Void)? = nil) {
        let toast = Toast(message: message, systemImage: systemImage, actionTitle: actionTitle, action: action)
        withAnimation(.snappy) { current = toast }
        UIAccessibility.post(notification: .announcement, argument: message)
        let delay: TimeInterval = action == nil ? 2.2 : 4
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.current?.id == toast.id else { return }
            withAnimation(.easeOut(duration: 0.3)) { self.current = nil }
        }
    }

    func dismiss() {
        withAnimation(.easeOut(duration: 0.2)) { current = nil }
    }
}

struct ToastView: View {
    @ObservedObject var center: ToastCenter

    var body: some View {
        if let toast = center.current {
            HStack(spacing: 10) {
                Image(systemName: toast.systemImage)
                    .foregroundStyle(.green)
                    .font(.title3)
                Text(toast.message)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                if let title = toast.actionTitle, let action = toast.action {
                    Button(title) {
                        center.dismiss()
                        action()
                    }
                    .font(.subheadline.weight(.semibold))
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .glassEffect(.regular, in: .capsule)
            .padding(.horizontal, 16)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .id(toast.id)
        }
    }
}

// MARK: - Images

enum ImportedImage {
    /// Photos arrive as large HEIC or PNG files. Store a JPEG no larger than
    /// the export ever uses, so the library and iCloud stay small.
    static func prepare(_ data: Data) -> Data? {
        ImageTranscoder.jpeg(from: data, maxPixelSize: 1400, quality: 0.88)
    }

    static func load(_ item: PhotosPickerItem) async -> Data? {
        guard let data = try? await item.loadTransferable(type: Data.self) else { return nil }
        return prepare(data)
    }

    static func load(fileURL url: URL) -> Data? {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return prepare(data)
    }
}

/// Shows an image with buttons to choose one from Photos or Files, or
/// remove it. Used for episode artwork and chapter images.
struct ImageChooser: View {
    let data: Data?
    var size: CGFloat = 72
    var placeholder = "photo"
    let onChange: (Data?) -> Void

    @State private var photoItem: PhotosPickerItem?
    @State private var showingFiles = false
    @State private var isDropTargeted = false

    var body: some View {
        HStack(spacing: 14) {
            ArtworkSquare(data: data, size: size, radius: 8, placeholder: placeholder)
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 3)
                    }
                }
                .onDrop(of: [.image, .fileURL], isTargeted: $isDropTargeted) { providers in
                    loadDrop(providers)
                }
            VStack(alignment: .leading, spacing: 8) {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    Label("Photos", systemImage: "photo.on.rectangle")
                }
                Button {
                    showingFiles = true
                } label: {
                    Label("Files", systemImage: "folder")
                }
                if data != nil {
                    Button(role: .destructive) {
                        onChange(nil)
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }
            .buttonStyle(.borderless)
            .font(.subheadline)
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = await ImportedImage.load(item) { onChange(data) }
                photoItem = nil
            }
        }
        .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.image]) { result in
            if case .success(let url) = result, let data = ImportedImage.load(fileURL: url) {
                onChange(data)
            }
        }
    }

    private func loadDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        if provider.canLoadObject(ofClass: UIImage.self) {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                guard let data, let prepared = ImportedImage.prepare(data) else { return }
                Task { @MainActor in onChange(prepared) }
            }
            return true
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, let data = ImportedImage.load(fileURL: url) else { return }
            Task { @MainActor in onChange(data) }
        }
        return true
    }
}

// MARK: - Chapter timeline

/// The episode as a strip: waveform, one tinted region per chapter, a
/// marker at each chapter start, and the playhead. Tap or drag to seek.
/// Drag a marker's handle to move that chapter; it snaps to the playhead.
struct ChapterTimeline: View {
    let chapters: [Chapter]
    let levels: [Float]?
    let duration: TimeInterval
    let clock: PlaybackClock
    var selectedChapterID: UUID?
    let onSeek: (TimeInterval) -> Void
    let onMoveChapter: (UUID, TimeInterval) -> Void

    @State private var draggingChapter: UUID?
    @State private var dragTime: TimeInterval = 0
    @State private var isScrubbing = false

    private static let handleHeight: CGFloat = 16
    private static let palette: [Color] = [.blue, .teal, .orange, .purple, .pink, .green, .indigo, .red, .mint, .yellow]

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            ZStack(alignment: .topLeading) {
                waveformLayer
                PlaybackTimeReader(clock) { time in
                    playhead(at: time, width: width, height: geo.size.height)
                }
                markers(width: width, height: geo.size.height)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard draggingChapter == nil else { return }
                        isScrubbing = true
                        onSeek(time(at: value.location.x, width: width))
                    }
                    .onEnded { _ in isScrubbing = false }
            )
        }
        .accessibilityElement()
        .accessibilityLabel("Timeline")
        .accessibilityValue(TimeFormatter.string(from: clock.time))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onSeek(min(duration, clock.time + 15))
            case .decrement: onSeek(max(0, clock.time - 15))
            @unknown default: break
            }
        }
    }

    private var sorted: [Chapter] { chapters.sortedByStartTime() }

    private var waveformLayer: some View {
        let sorted = self.sorted
        let levels = self.levels
        let duration = self.duration
        return Canvas { context, size in
            let top = Self.handleHeight
            let height = size.height - top
            guard duration > 0 else { return }
            // Chapter regions.
            for (index, chapter) in sorted.enumerated() {
                let start = chapter.startTime / duration * size.width
                let end = (index + 1 < sorted.count ? sorted[index + 1].startTime : duration) / duration * size.width
                let color = Self.palette[index % Self.palette.count]
                context.fill(Path(CGRect(x: start, y: top, width: max(0, end - start), height: height)),
                             with: .color(color.opacity(0.10)))
            }
            // Waveform, or a center line while it is being measured.
            let mid = top + height / 2
            if let levels, !levels.isEmpty {
                let barWidth = size.width / CGFloat(levels.count)
                var path = Path()
                for (index, level) in levels.enumerated() {
                    let amplitude = CGFloat(max(0.04, min(1, level))) * height * 0.46
                    path.addRect(CGRect(x: CGFloat(index) * barWidth, y: mid - amplitude,
                                        width: max(1, barWidth * 0.7), height: amplitude * 2))
                }
                context.fill(path, with: .color(.secondary.opacity(0.55)))
            } else {
                context.fill(Path(CGRect(x: 0, y: mid - 0.5, width: size.width, height: 1)),
                             with: .color(.secondary.opacity(0.4)))
            }
        }
        .allowsHitTesting(false)
    }

    private func playhead(at time: TimeInterval, width: CGFloat, height: CGFloat) -> some View {
        let x = duration > 0 ? min(width, max(0, time / duration * width)) : 0
        return Rectangle()
            .fill(Color.accentColor)
            .frame(width: 2, height: height - Self.handleHeight + 4)
            .offset(x: x - 1, y: Self.handleHeight - 2)
            .allowsHitTesting(false)
    }

    @ViewBuilder
    private func markers(width: CGFloat, height: CGFloat) -> some View {
        let sorted = self.sorted
        ForEach(Array(sorted.enumerated()), id: \.element.id) { index, chapter in
            let shown = draggingChapter == chapter.id ? dragTime : chapter.startTime
            let x = duration > 0 ? shown / duration * width : 0
            let color = Self.palette[index % Self.palette.count]
            let isSelected = selectedChapterID == chapter.id
            ZStack(alignment: .top) {
                Rectangle()
                    .fill(color.opacity(isSelected ? 1 : 0.8))
                    .frame(width: isSelected ? 2 : 1.5, height: height)
                Image(systemName: "arrowtriangle.down.fill")
                    .font(.system(size: 13))
                    .foregroundStyle(color)
            }
            .frame(width: 30, height: height)
            .contentShape(Rectangle().size(width: 30, height: Self.handleHeight + 8))
            .offset(x: x - 15)
            .gesture(markerDrag(chapter: chapter, width: width))
            .accessibilityElement()
            .accessibilityLabel("\(chapter.title.isEmpty ? "Untitled" : chapter.title), \(MacTime.format(shown))")
        }
    }

    private func markerDrag(chapter: Chapter, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if draggingChapter == nil {
                    draggingChapter = chapter.id
                    UISelectionFeedbackGenerator().selectionChanged()
                }
                var proposed = chapter.startTime + Double(value.translation.width / width) * duration
                proposed = min(max(0, proposed), duration)
                // Snap to the playhead within 8 points.
                let playhead = clock.time
                if abs(proposed - playhead) / duration * width < 8 { proposed = playhead }
                dragTime = (proposed * 10).rounded() / 10
            }
            .onEnded { _ in
                if let id = draggingChapter { onMoveChapter(id, dragTime) }
                draggingChapter = nil
            }
    }

    private func time(at x: CGFloat, width: CGFloat) -> TimeInterval {
        guard duration > 0 else { return 0 }
        return min(max(0, Double(x / width)) * duration, duration)
    }
}
#endif
