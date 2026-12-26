//
//  BirchcastSettingsView.swift
//  ChapterPod
//
//  The Birchcast account, for both platforms: a tab in Mac Settings and a
//  screen pushed from iOS Settings. Connect opens Birchcast's approval page
//  in the browser; a token pasted from Birchcast's admin is the fallback.
//

import Combine
import SwiftUI

struct BirchcastSettingsView: View {
    @ObservedObject private var account = BirchcastAccount.shared
    @State private var serverText = ""
    @State private var token = ""
    @State private var showsTokenField = false
    @State private var confirmsDisconnect = false

    var body: some View {
        Form {
            if let connection = account.connection {
                connected(connection)
            } else {
                notConnected
            }
        }
        .formStyle(.grouped)
        #if os(macOS)
        .scrollDisabled(true)
        #else
        .navigationTitle("Birchcast")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            if serverText.isEmpty { serverText = Self.display(account.lastServer) }
        }
        .onDisappear {
            // Leaving with a sign-in half done would keep polling for a
            // code nobody is looking at.
            if !account.isConnected { account.cancelSignIn() }
        }
    }

    /// "birchcast.app" rather than "https://birchcast.app".
    private static func display(_ server: URL) -> String {
        server.scheme == "https" ? (server.host ?? server.absoluteString) + (server.port.map { ":\($0)" } ?? "")
                                 : server.absoluteString
    }

    private var server: URL? { BirchcastClient.normalizedServer(serverText) }

    // MARK: - Connected

    @ViewBuilder
    private func connected(_ connection: BirchcastAccount.Connection) -> some View {
        Section {
            LabeledContent("Account") {
                VStack(alignment: .trailing, spacing: 2) {
                    if !connection.name.isEmpty { Text(connection.name) }
                    Text(connection.email)
                        .font(connection.name.isEmpty ? .body : .callout)
                        .foregroundStyle(connection.name.isEmpty ? .primary : .secondary)
                }
            }
            LabeledContent("Server", value: Self.display(connection.server))
        } footer: {
            Text("Episodes you send arrive in Birchcast as drafts. You publish them there.")
        }

        Section {
            Button("Disconnect", role: .destructive) { confirmsDisconnect = true }
                .confirmationDialog("Disconnect from Birchcast?", isPresented: $confirmsDisconnect, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { account.disconnect() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This device stops sending to Birchcast. Drafts you already sent stay where they are.")
                }
        }
    }

    // MARK: - Not connected

    @ViewBuilder
    private var notConnected: some View {
        Section {
            TextField("Server", text: $serverText, prompt: Text("birchcast.app"))
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .disabled(isBusy)

            switch account.signIn {
            case .waiting(let code, let url):
                waiting(code: code, url: url)
            case .checkingToken:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Contacting Birchcast")
                        .foregroundStyle(.secondary)
                }
            case .idle, .failed:
                Button("Connect") {
                    if let server { account.connect(server: server) }
                }
                .disabled(server == nil)
            }

            if case .failed(let message) = account.signIn {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        } header: {
            Text("Birchcast")
        } footer: {
            Text("Connect your Birchcast account to send episodes there as drafts, with their chapters, transcript and artwork. Connect opens Birchcast in your browser to approve this device.")
        }

        if !isBusy {
            Section {
                DisclosureGroup("Use a token instead", isExpanded: $showsTokenField) {
                    SecureField("API token", text: $token)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Button("Connect with Token") {
                        if let server { account.connect(server: server, token: token) }
                        token = ""
                    }
                    .disabled(server == nil || token.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                if showsTokenField {
                    Text("Create a token in Birchcast under API Tokens, with read and write access.")
                }
            }
        }
    }

    private var isBusy: Bool {
        switch account.signIn {
        case .waiting, .checkingToken: return true
        case .idle, .failed: return false
        }
    }

    @ViewBuilder
    private func waiting(code: String, url: URL) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for you to approve in the browser")
            }
            Text("The code on Birchcast's page should be \(Text(code).font(.body.monospaced().weight(.semibold))).")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
        Button("Open the Page Again") { BirchcastAccount.openInBrowser(url) }
        Button("Cancel", role: .cancel) { account.cancelSignIn() }
    }
}
