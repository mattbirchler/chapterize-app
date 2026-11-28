//
//  DocumentListView.swift
//  ChapterPod
//

import SwiftUI
import UniformTypeIdentifiers

struct DocumentListView: View {
    @EnvironmentObject private var appState: AppState
    @Binding var selectedDocumentID: UUID?
    @AppStorage("appMode") private var mode: AppMode = .studio
    @State private var showSettingsSheet = false
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        VStack(spacing: 0) {
            ModeSwitcher(mode: $mode)

            SidebarSwitcherDivider()

            documentList
        }
        .modifier(CollapsedSidebarChrome())
        #if os(macOS)
        .navigationTitle("Documents")
        #else
        .navigationBarTitleDisplayMode(.inline)
        // No title to show, so don't hold a bar's worth of height for one:
        // on iPhone Duo the buttons live in the vertical bar and this left an
        // empty band above the switcher.
        .toolbar(removing: .title)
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
            .overflowPriority(.low)

            ToolbarItem(placement: .primaryAction) {
                Button {
                    openFile()
                } label: {
                    Label("Add Episode", systemImage: "plus")
                }
            }
            .overflowPriority(.high)
        }
        .onDrop(of: [.fileURL], isTargeted: nil, perform: handleDrop)
        #if os(iOS)
        .sheet(isPresented: $showSettingsSheet) {
            SettingsView()
                .environmentObject(appState)
                .environmentObject(appState.syncService)
        }
        #endif
    }

    private var documentList: some View {
        List(appState.documents, selection: $selectedDocumentID) { document in
            DocumentRowView(document: document)
                .tag(document.id)
                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                    Button(role: .destructive) {
                        appState.requestCloseDocument(id: document.id)
                    } label: {
                        Label("Remove", systemImage: "xmark")
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        appState.requestCloseDocument(id: document.id)
                    } label: {
                        Label("Remove", systemImage: "xmark")
                    }
                }
        }
    }

    // MARK: - Open File

    private func openFile() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.mp3, .mpeg4Audio, .aiff, .wav]

        if panel.runModal() == .OK, let url = panel.url {
            Task { @MainActor in
                await appState.loadAudioFile(from: url)
            }
        }
        #else
        // iOS file picking is handled via .fileImporter on ContentView
        appState.addEmptyDocument()
        #endif
    }

    // MARK: - Drop Support

    private static let supportedExtensions: Set<String> = [
        "mp3", "m4a", "mp4", "m4b", "m4p", "wav", "wave", "aiff", "aif"
    ]

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            guard let data = item as? Data,
                  let url = URL(dataRepresentation: data, relativeTo: nil),
                  Self.supportedExtensions.contains(url.pathExtension.lowercased()) else {
                return
            }
            Task { @MainActor in
                await appState.addDocument(from: url)
            }
        }
        return true
    }
}
