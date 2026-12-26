//
//  MacSettingsView.swift
//  ChapterPod
//

#if os(macOS)
import SwiftUI
import AppKit
import CloudKit

/// The Mac settings window.
///
/// This is deliberately not the iOS `SettingsView`. That one is a stack of
/// rounded cards in a `ScrollView`, which reads as an iPhone screen bolted into
/// a window: no tabs, no grouped form, and a title bar that had to fake being a
/// settings window. Here the app hosts a real `Settings` scene, so macOS gives
/// us the "Settings..." app menu item, Command+comma, single-instance behavior,
/// and a Command+W that closes the window instead of the user's episode.
struct MacSettingsView: View {
    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") {
                GeneralSettingsTab()
            }

            Tab("iCloud", systemImage: "icloud") {
                SyncSettingsTab()
            }

            Tab("Birchcast", systemImage: "antenna.radiowaves.left.and.right") {
                BirchcastSettingsView()
            }

            Tab("About", systemImage: "info.circle") {
                AboutSettingsTab()
            }
        }
        .frame(width: 480, height: 400)
    }
}

// MARK: - General

/// The settings window of the AppKit interface: the three tabs as toolbar
/// icons in the title bar, the way a Mac settings window looks, with the
/// window resizing to fit each tab.
///
/// A SwiftUI `Settings` scene does this for `MacSettingsView` on its own.
/// Hosted in a plain window the same `TabView` falls back to a segmented
/// control that straddles the title bar, so the AppKit interface builds the
/// tabs itself.
enum MacSettingsWindow {
    static let width: CGFloat = 500

    @MainActor
    static func make(appState: AppState) -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar

        func add<Content: View>(_ title: String, _ symbol: String, _ content: Content) {
            let host = NSHostingController(rootView: content
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
                .environmentObject(appState)
                .environmentObject(appState.showStore)
                .environmentObject(appState.syncService))
            // The tab controller sizes the window to the tab on show.
            host.sizingOptions = [.preferredContentSize]
            // The window takes its title from the selected tab's controller;
            // without one it reads "Untitled" after a sheet or a tab change.
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            tabs.addTabViewItem(item)
        }
        add("General", "gearshape", GeneralSettingsTab())
        add("iCloud", "icloud", SyncSettingsTab())
        add("Birchcast", "antenna.radiowaves.left.and.right", BirchcastSettingsView())
        add("About", "info.circle", AboutSettingsTab())

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.title = "General"
        return window
    }
}

private struct GeneralSettingsTab: View {
    @AppStorage("chapterOffset") private var chapterOffset: Int = 0
    @AppStorage("mp3Quality") private var mp3QualityRawValue: Int = MP3Quality.standard.rawValue
    @AppStorage("autoTranscribeOnImport") private var autoTranscribeOnImport = false
    @AppStorage(ReencodePolicy.convertOnImportKey) private var convertMP3OnImport = false
    @State private var checksForUpdates = SoftwareUpdate.automaticallyChecksForUpdates

    private var mp3Quality: Binding<MP3Quality> {
        Binding(
            get: { MP3Quality(rawValue: mp3QualityRawValue) ?? .standard },
            set: { mp3QualityRawValue = $0.rawValue }
        )
    }

    var body: some View {
        Form {
            Section {
                LabeledContent {
                    Picker("", selection: $chapterOffset) {
                        Text("None").tag(0)
                        Text("1 second").tag(1)
                        Text("2 seconds").tag(2)
                        Text("3 seconds").tag(3)
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("Add chapter offset")
                    Text("Chapters added at the playhead move back by this much, so you do not have to be quick on the shortcut.")
                }
            }

            Section {
                LabeledContent {
                    Picker("", selection: mp3Quality) {
                        ForEach(MP3Quality.allCases) { quality in
                            Text(quality.displayLabel).tag(quality)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                } label: {
                    Text("MP3 quality")
                    Text("Used whenever Chapterize converts audio to MP3.")
                }

                Toggle(isOn: $convertMP3OnImport) {
                    Text("Convert MP3s on import")
                    Text("MP3s with a higher bitrate than this are converted too, which makes them smaller. Anything at or below it is left alone.")
                }

                Toggle(isOn: $autoTranscribeOnImport) {
                    Text("Transcribe on import")
                    Text("Start a transcript automatically when you import an episode.")
                }
            }

            // Only in the copy downloaded from GitHub; the App Store updates its own.
            if SoftwareUpdate.isSupported {
                Section {
                    Toggle(isOn: $checksForUpdates) {
                        Text("Check for updates automatically")
                        Text("Chapterize looks for a new version once a day and asks before installing it.")
                    }
                    .onChange(of: checksForUpdates) { _, newValue in
                        SoftwareUpdate.automaticallyChecksForUpdates = newValue
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}

// MARK: - iCloud

private struct SyncSettingsTab: View {
    @EnvironmentObject private var syncService: CloudSyncService

    var body: some View {
        Form {
            Section {
                Toggle(isOn: Binding(
                    get: { syncService.isEnabled },
                    set: { syncService.setEnabled($0) }
                )) {
                    Text("Sync with iCloud")
                    Text("Shows and episodes, including audio, chapters, and transcripts, sync to your other devices automatically.")
                }

                if syncService.isEnabled {
                    LabeledContent {
                        Button("Resync") {
                            syncService.resyncFromScratch()
                        }
                    } label: {
                        Text("Resync from iCloud")
                        Text("Re-checks everything in iCloud against this device. Use this if the devices ever look out of step.")
                    }
                }
            }

            if syncService.isEnabled, syncService.accountStatus != .available {
                Section {
                    Label("iCloud is not signed in on this device. Your library stays on this device until you sign in.",
                          systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.secondary)
                }
            }

            if syncService.isEnabled, syncService.isQuotaExceeded {
                Section {
                    Label("Your iCloud storage is full, so recent changes are waiting to upload. Free up space or upgrade your iCloud plan to resume syncing.",
                          systemImage: "externaldrive.badge.exclamationmark")
                        .foregroundStyle(.orange)
                }
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }
}

// MARK: - About

private struct AboutSettingsTab: View {

    var body: some View {
        Form {
            Section {
                HStack(spacing: 16) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 64, height: 64)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Chapterize")
                            .font(.title2)
                            .fontWeight(.semibold)
                        Text("Add chapters to your podcasts")
                            .foregroundStyle(.secondary)
                        Text(appVersion)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }

                    Spacer()
                }
                .padding(.vertical, 4)
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Acknowledgements")
                    Text("Enhance Audio uses FFmpeg 8.1.3 (ffmpeg.org), which is licensed under the GNU Lesser General Public License, version 2.1. MP3 encoding uses FLAME (github.com/marcoarment/flame), a version of the LAME encoder tuned for podcasts, also under the LGPL.\(SoftwareUpdate.isSupported ? " Updates are delivered by Sparkle (sparkle-project.org), under the MIT license." : "")")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Link("FFmpeg source code", destination: URL(string: "https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz")!)
                        .font(.callout)
                    Link("FLAME source code", destination: URL(string: "https://github.com/marcoarment/flame")!)
                        .font(.callout)
                }
                .padding(.vertical, 2)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "Version \(version) (\(build))"
    }
}

#Preview {
    MacSettingsView()
        .environmentObject(AppState(restoreSessions: false))
        .environmentObject(CloudSyncService())
}
#endif
