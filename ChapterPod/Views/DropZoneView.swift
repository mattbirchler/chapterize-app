//
//  DropZoneView.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

struct DropZoneView: View {
    @EnvironmentObject private var appState: AppState
    @State private var isTargeted = false
    @State private var showFilePicker = false
    @State private var showSettingsSheet = false

    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "waveform.badge.plus")
                    .font(.system(size: 64))
                    .foregroundStyle(.secondary)

                Text("Drop an audio file here")
                    .font(.title2)
                    .foregroundStyle(.secondary)

                Text("MP3, M4A, WAV, AIFF")
                    .font(.caption)
                    .foregroundStyle(.tertiary)

                Text("or")
                    .foregroundStyle(.tertiary)

                Button("Choose File...") {
                    showFilePicker = true
                }
                .buttonStyle(.borderedProminent)

                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(
                        isTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: 2, dash: [8])
                    )
                    .padding()
            }
            .navigationTitle("Chapterize")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        #if os(macOS)
                        openSettings()
                        #else
                        showSettingsSheet = true
                        #endif
                    } label: {
                        Label("Settings", systemImage: "gear")
                    }
                    // macOS gets Command+comma from the Settings scene itself.
                    #if os(iOS)
                    .keyboardShortcut(",", modifiers: .command)
                    #endif
                }
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            handleDrop(providers: providers)
        }
        .fileImporter(
            isPresented: $showFilePicker,
            allowedContentTypes: [.mp3, .mpeg4Audio, .aiff, .wav],
            allowsMultipleSelection: false
        ) { result in
            handleFileImport(result: result)
        }
        #if os(iOS)
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.syncService)
        }
        #endif
        .overlay {
            if appState.isLoading {
                ProgressView("Loading...")
                    .padding()
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil)
            else { return }

            // Check if file format is supported
            guard AudioConversionService.isSupported(url) else {
                Task { @MainActor in
                    appState.errorMessage = "Unsupported format. Please use MP3, M4A, WAV, or AIFF files."
                }
                return
            }

            Task { @MainActor in
                await appState.addDocument(from: url)
            }
        }

        return true
    }

    private func handleFileImport(result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            Task {
                await appState.addDocument(from: url)
            }
        case .failure(let error):
            appState.errorMessage = error.localizedDescription
        }
    }
}

#Preview {
    DropZoneView()
        .environmentObject(AppState())
}
