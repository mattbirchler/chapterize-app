//
//  BirchcastSendViews.swift
//  ChapterPod
//
//  What the Mac and iOS apps share around a send to Birchcast: working out
//  which show a draft goes to, the picker for when that cannot be worked
//  out, and the words for how a send ended.
//

import SwiftUI

extension BirchcastPublisher {

    enum Destination {
        /// Nothing to ask: the episode already has a draft, or its show is known.
        case show(slug: String)
        /// More than one show could take it. Ask once; the answer is remembered.
        case choose([BirchcastShow])
    }

    /// Decides where a draft goes, asking Birchcast for the account's shows
    /// when the episode has no draft yet.
    func destination(for document: DocumentState, linkedShow: Show?) async throws -> Destination {
        if let reason = Self.blockReason(for: document) {
            throw BirchcastError(code: "busy", message: reason)
        }
        if let link = existingLink(for: document) { return .show(slug: link.showSlug) }
        let account = BirchcastAccount.shared
        let shows = try await account.refreshShows().filter(\.canAddEpisodes)
        guard !shows.isEmpty else {
            throw BirchcastError(code: "no_show",
                                 message: "Your Birchcast account has no shows you can add episodes to.",
                                 hint: "Create a show in Birchcast, or ask a show's owner for the editor role.")
        }
        if let match = account.suggestedShow(for: linkedShow, documentShowID: document.showID, among: shows) {
            return .show(slug: match.slug)
        }
        return .choose(shows)
    }

    /// The button and menu title: sending again updates the draft.
    func sendTitle(for document: DocumentState) -> String {
        existingLink(for: document) == nil ? "Send to Birchcast" : "Update Birchcast Draft"
    }

    /// The draft's page in Birchcast, for an episode that has been sent.
    func draftURL(for document: DocumentState) -> URL? {
        guard let link = existingLink(for: document), let client = BirchcastAccount.shared.client else { return nil }
        return client.adminURL(show: link.showSlug, episodeID: link.episodeID)
    }
}

extension BirchcastPublisher.Outcome {
    var title: String {
        updatedExistingDraft ? "Birchcast draft updated" : "Sent to Birchcast"
    }

    /// What to do next, then anything Birchcast flagged, one per line.
    var message: String {
        let next = updatedExistingDraft
            ? "The draft has the new audio. Publish it in Birchcast when it's ready."
            : "The episode is in Birchcast as a draft. Add your notes and publish it there."
        return ([next] + warnings).joined(separator: "\n\n")
    }
}

/// Asked once per show, when Chapterize cannot tell which Birchcast show an
/// episode belongs to.
struct BirchcastShowPicker: View {
    let shows: [BirchcastShow]
    /// The Chapterize show the episode is linked to, if any, to say what
    /// the choice will be remembered for.
    let linkedShowTitle: String?
    let onFinish: (BirchcastShow?) -> Void

    @State private var selection: BirchcastShow.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Send to Birchcast")
                    .font(.title3.weight(.semibold))
                Text("Choose the show this draft belongs to.")
                    .foregroundStyle(.secondary)
            }
            .padding(20)
            Divider()
            List(shows, selection: $selection) { show in
                Text(show.title).tag(show.id)
            }
            #if os(macOS)
            .listStyle(.inset(alternatesRowBackgrounds: true))
            #else
            .listStyle(.plain)
            .environment(\.editMode, .constant(.active))
            #endif
            Divider()
            HStack {
                Text(linkedShowTitle.map { "Chapterize remembers this for \($0)." } ?? "Chapterize remembers your choice.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                Button("Cancel") { onFinish(nil) }
                    .keyboardShortcut(.cancelAction)
                Button("Send") { onFinish(shows.first { $0.id == selection }) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selection == nil)
            }
            .padding(16)
        }
        #if os(macOS)
        .frame(width: 420, height: 360)
        #endif
    }
}
