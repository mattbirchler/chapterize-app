//
//  TranscriptClipExportView.swift
//  ChapterPod
//

import SwiftUI
import UniformTypeIdentifiers

struct TranscriptClipExportView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let allSubtitles: [Subtitle]

    @State private var selectedIDs: Set<UUID> = []
    @State private var config = VideoConfiguration.default
    @State private var accentColor: Color = VideoConfiguration.loadSavedAccentColor()
    @State private var showFileExporter = false
    #if os(iOS)
    @State private var shareItem: URL?
    #endif

    private var selectedSubtitles: [Subtitle] {
        allSubtitles.filter { selectedIDs.contains($0.id) }
            .sorted { $0.startTime < $1.startTime }
    }

    /// Returns the selected subtitles with the last one's endTime extended
    /// to reach the start of the next subtitle in the full transcript.
    private var clipSubtitles: [Subtitle] {
        var subs = selectedSubtitles
        guard var last = subs.last else { return subs }

        // Find the next subtitle after the last selected one in the full list
        if let nextSub = allSubtitles.first(where: { $0.startTime > last.startTime }) {
            last = Subtitle(id: last.id, startTime: last.startTime, endTime: nextSub.startTime, text: last.text)
        }

        subs[subs.count - 1] = last
        return subs
    }

    private var clipDurationText: String {
        guard let first = clipSubtitles.first, let last = clipSubtitles.last else {
            return "No segments selected"
        }
        let totalSeconds = Int(last.endTime - first.startTime)
        return "\(selectedSubtitles.count) segment\(selectedSubtitles.count == 1 ? "" : "s") · \(totalSeconds)s"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Export Clip")
                    .font(.headline)
                Spacer()
                Text(clipDurationText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 12)

            settingsSection
                .padding(.horizontal, 20)
                .padding(.top, 12)

            Divider()
                .padding(.top, 12)

            segmentSelector

            Divider()

            actionSection
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
        }
        .onChange(of: accentColor) { _, newValue in
            config.accentColor = CodableColor(color: newValue)
            VideoConfiguration.saveAccentColor(CodableColor(color: newValue))
        }
        .onAppear {
            config.accentColor = CodableColor(color: accentColor)
        }
        #if os(macOS)
        .fileExporter(
            isPresented: $showFileExporter,
            document: clipDocument,
            contentType: .mpeg4Movie,
            defaultFilename: clipFilename
        ) { result in
            switch result {
            case .success:
                appState.resetClipExport()
                dismiss()
            case .failure:
                break
            }
        }
        .onChange(of: appState.clipExportState) { _, newValue in
            if case .completed = newValue {
                showFileExporter = true
            }
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: 600, idealHeight: 700)
        #endif
        #if os(iOS)
        .onChange(of: appState.clipExportState) { _, newValue in
            if case .completed(let url) = newValue {
                shareItem = url
            }
        }
        .sheet(item: $shareItem) { url in
            ShareSheet(items: [url]) {
                appState.resetClipExport()
                dismiss()
            }
        }
        #endif
        .onDisappear {
            if appState.clipExportState != .exporting {
                appState.resetClipExport()
            }
        }
    }

    // MARK: - Preview

    private var previewSection: some View {
        ClipPreviewMockup(
            episode: appState.currentEpisode,
            subtitles: selectedSubtitles,
            config: config
        )
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
        .frame(maxHeight: 160)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Settings

    private var isExporting: Bool {
        appState.clipExportState == .exporting
    }

    private var isComplete: Bool {
        if case .completed = appState.clipExportState { return true }
        return false
    }

    private var settingsSection: some View {
        HStack(spacing: 8) {
            Picker("Appearance", selection: $config.colorScheme) {
                Text("Light").tag(VideoConfiguration.VideoColorScheme.light)
                Text("Dark").tag(VideoConfiguration.VideoColorScheme.dark)
            }
            .pickerStyle(.menu)

            Picker("Resolution", selection: $config.resolution) {
                ForEach(VideoConfiguration.VideoResolution.allCases, id: \.self) { res in
                    Text(res.displayName).tag(res)
                }
            }
            .pickerStyle(.menu)

            ColorPicker("Accent", selection: $accentColor, supportsOpacity: false)
        }
        .opacity(isExporting || isComplete ? 0.4 : 1.0)
        .disabled(isExporting || isComplete)
    }

    // MARK: - Segment Selector

    /// Returns the indices of selected subtitles in allSubtitles
    private var selectedIndices: Set<Int> {
        Set(allSubtitles.indices.filter { selectedIDs.contains(allSubtitles[$0].id) })
    }

    /// Whether a subtitle at the given index can be toggled (selected or deselected)
    private func canToggle(at index: Int) -> Bool {
        let isSelected = selectedIDs.contains(allSubtitles[index].id)
        let indices = selectedIndices

        if indices.isEmpty {
            return true
        }

        if isSelected {
            // Can only deselect from edges of contiguous selection
            let minSelected = indices.min()!
            let maxSelected = indices.max()!
            return index == minSelected || index == maxSelected
        } else {
            // Can only select if adjacent to current selection
            return indices.contains(index - 1) || indices.contains(index + 1)
        }
    }

    private var segmentSelector: some View {
        ScrollView {
            LazyVStack(spacing: 2) {
                ForEach(Array(allSubtitles.enumerated()), id: \.element.id) { index, subtitle in
                    let isSelected = selectedIDs.contains(subtitle.id)
                    let toggleable = canToggle(at: index)
                    Button {
                        if isSelected {
                            selectedIDs.remove(subtitle.id)
                        } else {
                            selectedIDs.insert(subtitle.id)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                                .font(.title3)

                            Text(TimeFormatter.string(from: subtitle.startTime))
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .frame(width: 50, alignment: .leading)

                            Text(subtitle.text)
                                .font(.callout)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                        .background(isSelected ? Color.accentColor.opacity(0.08) : Color.clear)
                    }
                    .buttonStyle(.plain)
                    .disabled(!toggleable)
                    .opacity(!isSelected && !toggleable ? 0.4 : 1.0)
                }
            }
        }
        .disabled(isExporting || isComplete)
    }

    // MARK: - Action Section

    private var actionSection: some View {
        VStack(spacing: 8) {
            switch appState.clipExportState {
            case .completed:
                Label("Clip ready", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            default:
                EmptyView()
            }

            actionButton

            Button {
                if appState.clipExportState == .exporting {
                    appState.cancelClipExport()
                } else {
                    appState.resetClipExport()
                    dismiss()
                }
            } label: {
                Group {
                    if appState.clipExportState == .exporting {
                        Text("Cancel Export")
                            .foregroundStyle(.red)
                    } else if case .completed = appState.clipExportState {
                        Text("Close")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Cancel")
                            .foregroundStyle(.secondary)
                    }
                }
                .font(.subheadline)
            }
            .buttonStyle(.plain)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch appState.clipExportState {
        case .idle, .failed:
            Button {
                appState.startClipExport(subtitles: clipSubtitles, config: config)
            } label: {
                Text("Export Clip")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 10))
            .disabled(selectedSubtitles.isEmpty)
            .opacity(selectedSubtitles.isEmpty ? 0.5 : 1.0)

        case .exporting:
            let progress = appState.clipExportProgress
            Text("Rendering... \(Int(progress * 100))%")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(alignment: .leading) {
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.accentColor.opacity(0.25))
                            .frame(width: geo.size.width * progress)
                            .animation(.none, value: progress)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(Color.accentColor.opacity(0.3), lineWidth: 1)
                )

        case .completed:
            #if os(macOS)
            Button {
                showFileExporter = true
            } label: {
                Text("Save Clip")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white)
            .background(Color.green, in: RoundedRectangle(cornerRadius: 10))
            #else
            EmptyView()
            #endif
        }
    }

    // MARK: - File Export (macOS)

    #if os(macOS)
    private var clipDocument: MP4Document? {
        if case .completed(let url) = appState.clipExportState {
            return MP4Document(fileURL: url)
        }
        return nil
    }
    #endif

    private var clipFilename: String {
        let baseName = appState.currentEpisode?.title ?? "clip"
        return baseName + " - Clip.mp4"
    }
}

// MARK: - MP4 Document for File Export

struct MP4Document: FileDocument {
    static var readableContentTypes: [UTType] { [.mpeg4Movie] }

    let data: Data

    init(fileURL: URL) {
        self.data = (try? Data(contentsOf: fileURL)) ?? Data()
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

// MARK: - Share Sheet (iOS)

#if os(iOS)
extension URL: @retroactive Identifiable {
    public var id: String { absoluteString }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    var onComplete: (() -> Void)?

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            if completed {
                onComplete?()
            }
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
#endif

// MARK: - Clip Preview Mockup

private struct ClipPreviewMockup: View {
    let episode: Episode?
    let subtitles: [Subtitle]
    let config: VideoConfiguration

    private var bgColor: Color { config.colorScheme.backgroundColor.color }
    private var primaryColor: Color { config.colorScheme.primaryTextColor.color }
    private var secondaryColor: Color { config.colorScheme.secondaryTextColor.color }
    private var trackColor: Color { config.colorScheme.trackColor.color }
    private var accent: Color { config.accentColor.color }

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                artworkSection
                    .frame(width: geo.size.width / 2)

                rightPanel
                    .frame(width: geo.size.width / 2)
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(bgColor)
        }
    }

    // MARK: - Artwork

    private var artworkSection: some View {
        VStack(spacing: 3) {
            if let artworkData = episode?.artwork, let image = platformImage(from: artworkData) {
                Image(platformImage: image)
                    .resizable()
                    .aspectRatio(1, contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(trackColor)
                    .aspectRatio(1, contentMode: .fit)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.largeTitle)
                            .foregroundStyle(secondaryColor)
                    }
            }

            // Show name
            if let showName = episode?.showName, !showName.isEmpty {
                Text(showName)
                    .font(.system(size: 7))
                    .foregroundStyle(secondaryColor)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            // Episode title
            Text(episode?.title ?? "Episode Title")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(primaryColor)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(24)
    }

    // MARK: - Right Panel

    private var rightPanel: some View {
        VStack(alignment: .leading, spacing: 3) {
            // Transcript
            transcriptSection
                .frame(maxHeight: .infinity)

            // Waveform
            waveformPreview

            // Progress bar
            progressBarPreview
        }
        .frame(maxHeight: .infinity)
        .padding(12)
    }

    private var transcriptSection: some View {
        VStack(alignment: .leading, spacing: 3) {
            if subtitles.isEmpty {
                Text("Select segments below")
                    .font(.system(size: 8))
                    .foregroundStyle(secondaryColor)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let highlightIndex = subtitles.count > 1 ? 1 : 0
                ForEach(Array(subtitles.prefix(4).enumerated()), id: \.element.id) { index, subtitle in
                    Text(subtitle.text)
                        .font(.system(size: 7, weight: index == highlightIndex ? .bold : .regular))
                        .foregroundStyle(
                            index == highlightIndex ? accent :
                            index < highlightIndex ? secondaryColor :
                            secondaryColor.opacity(0.5)
                        )
                        .lineLimit(2)
                        .padding(.vertical, 1)
                        .padding(.horizontal, 3)
                        .background {
                            if index == highlightIndex {
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(accent.opacity(config.colorScheme == .dark ? 0.15 : 0.10))
                            }
                        }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var waveformPreview: some View {
        HStack(alignment: .bottom, spacing: 2) {
            let heights: [CGFloat] = [0.3, 0.5, 0.7, 0.9, 0.6, 0.8, 1.0, 0.7,
                                       0.5, 0.9, 0.8, 0.6, 1.0, 0.7, 0.4, 0.6]
            ForEach(0..<16, id: \.self) { i in
                RoundedRectangle(cornerRadius: 2)
                    .fill(
                        LinearGradient(
                            colors: [accent, accent.opacity(0.5)],
                            startPoint: .bottom,
                            endPoint: .top
                        )
                    )
                    .frame(height: max(2, 24 * heights[i]))
            }
        }
        .frame(height: 24)
    }

    private var progressBarPreview: some View {
        VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(trackColor)
                    RoundedRectangle(cornerRadius: 2)
                        .fill(accent)
                        .frame(width: geo.size.width * 0.35)
                }
            }
            .frame(height: 3)

            HStack {
                Text("0:12")
                    .font(.system(size: 6, design: .monospaced))
                    .foregroundStyle(secondaryColor)
                Spacer()
                Text("-0:22")
                    .font(.system(size: 6, design: .monospaced))
                    .foregroundStyle(secondaryColor)
            }
        }
    }

    private func platformImage(from data: Data) -> PlatformImage? {
        #if os(macOS)
        return NSImage(data: data)
        #else
        return UIImage(data: data)
        #endif
    }
}
