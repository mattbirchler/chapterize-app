//
//  SettingsView.swift
//  ChapterPod
//
//  Created by Claude on 1/6/26.
//

import SwiftUI
import CloudKit

struct SettingsView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var syncService: CloudSyncService
    @ObservedObject private var birchcast = BirchcastAccount.shared
    @AppStorage("chapterOffset") private var chapterOffset: Int = 0
    @AppStorage("mp3Quality") private var mp3QualityRawValue: Int = MP3Quality.standard.rawValue
    @AppStorage("autoTranscribeOnImport") private var autoTranscribeOnImport = false
    @AppStorage(ReencodePolicy.convertOnImportKey) private var convertMP3OnImport = false
    @Environment(\.dismiss) private var dismiss

    private var mp3Quality: Binding<MP3Quality> {
        Binding(
            get: { MP3Quality(rawValue: mp3QualityRawValue) ?? .standard },
            set: { mp3QualityRawValue = $0.rawValue }
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    // Chapter Settings Section
                    SettingsSection(header: "Settings") {
                        SettingsRow(
                            icon: "plus",
                            iconColor: .blue,
                            title: "Add Chapter Offset",
                            subtitle: "Compensate for reaction time"
                        ) {
                            Picker("", selection: $chapterOffset) {
                                Text("0s").tag(0)
                                Text("1s").tag(1)
                                Text("2s").tag(2)
                                Text("3s").tag(3)
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 140)
                        }

                        SettingsRow(
                            icon: "waveform",
                            iconColor: .purple,
                            title: "MP3 Quality",
                            subtitle: "Used whenever Chapterize converts audio"
                        ) {
                            Picker("", selection: mp3Quality) {
                                ForEach(MP3Quality.allCases) { quality in
                                    Text(quality.displayLabel).tag(quality)
                                }
                            }
                            .pickerStyle(.menu)
                            .frame(minWidth: 120)
                        }

                        SettingsRow(
                            icon: "arrow.triangle.2.circlepath",
                            iconColor: .orange,
                            title: "Convert MP3s on import",
                            subtitle: "MP3s with a higher bitrate than the quality above are converted too. The rest are left alone."
                        ) {
                            Toggle("", isOn: $convertMP3OnImport)
                                .labelsHidden()
                        }

                        SettingsRow(
                            icon: "text.bubble",
                            iconColor: .green,
                            title: "Transcribe on import",
                            subtitle: "Automatically start a transcript when you import an episode."
                        ) {
                            Toggle("", isOn: $autoTranscribeOnImport)
                                .labelsHidden()
                        }
                    }

                    // iCloud Sync Section
                    VStack(alignment: .leading, spacing: 8) {
                        SettingsSection(header: "iCloud") {
                            SettingsRow(
                                icon: "icloud",
                                iconColor: .blue,
                                title: "Sync with iCloud",
                                subtitle: "Shows and episodes, including audio, chapters, and transcripts, sync to your other devices automatically."
                            ) {
                                Toggle("", isOn: Binding(
                                    get: { syncService.isEnabled },
                                    set: { syncService.setEnabled($0) }
                                ))
                                .labelsHidden()
                            }

                            if syncService.isEnabled {
                                SettingsRow(
                                    icon: "arrow.triangle.2.circlepath.icloud",
                                    iconColor: .blue,
                                    title: "Resync from iCloud",
                                    subtitle: "Re-checks everything in iCloud against this device. Use this if the devices ever look out of step."
                                ) {
                                    Button("Resync") {
                                        syncService.resyncFromScratch()
                                    }
                                    .buttonStyle(.bordered)
                                }
                            }
                        }

                        if syncService.isEnabled && syncService.accountStatus != .available {
                            Text("iCloud is not signed in on this device. Your library stays on this device until you sign in.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }

                        if syncService.isEnabled && syncService.isQuotaExceeded {
                            Text("Your iCloud storage is full, so recent changes are waiting to upload. Free up space or upgrade your iCloud plan to resume syncing.")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 4)
                        }
                    }

                    // Birchcast Section
                    SettingsSection(header: "Publishing") {
                        NavigationLink {
                            BirchcastSettingsView()
                        } label: {
                            SettingsRow(
                                icon: "antenna.radiowaves.left.and.right",
                                iconColor: .blue,
                                title: "Birchcast",
                                subtitle: birchcast.connection.map { "Connected as \($0.email)" }
                                    ?? "Send episodes to your Birchcast account as drafts."
                            ) {
                                Image(systemName: "chevron.right")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    // About Section
                    SettingsSection(header: "About") {
                        SettingsRow(
                            icon: "info.circle.fill",
                            iconColor: .secondary,
                            title: "Chapterize",
                            subtitle: "Add chapters to your podcasts"
                        ) {
                            Text(appVersion)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // The encoder is LGPL: say what it is and where its source lives.
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MP3 encoding uses FLAME, a version of the LAME encoder tuned for podcasts, under the GNU Library General Public License.")
                        Link("FLAME source code", destination: URL(string: "https://github.com/marcoarment/flame")!)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)

                }
                .padding()
            }
            #if os(macOS)
            .background(Color(nsColor: .windowBackgroundColor))
            #else
            .background(Color(uiColor: .systemGroupedBackground))
            #endif
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            #endif
        }
        #if os(macOS)
        .frame(width: 420, height: 500)
        #endif
    }

    private var appVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }
}

// MARK: - Settings Section

struct SettingsSection<Content: View>: View {
    let header: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(header)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            VStack(spacing: 1) {
                content
            }
            .background(Color(white: 0.5, opacity: 0.1))
            .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - Settings Row

struct SettingsRow<Accessory: View>: View {
    let icon: String
    let iconColor: Color
    let title: String
    let subtitle: String
    @ViewBuilder let accessory: Accessory

    var body: some View {
        HStack(spacing: 12) {
            // Icon with colored background
            Image(systemName: icon)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(iconColor.gradient)
                .clipShape(RoundedRectangle(cornerRadius: 8))

            // Title and subtitle
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.body)
                    .fontWeight(.medium)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            // Accessory view
            accessory
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(.background)
    }
}

#Preview {
    SettingsView()
        .environmentObject(AppState())
        .environmentObject(CloudSyncService())
}
