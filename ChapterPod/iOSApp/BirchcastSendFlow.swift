//
//  BirchcastSendFlow.swift
//  ChapterPod
//
//  Sending an episode to Birchcast from the iPhone and iPad episode screen:
//  working out the show (asking only when it cannot tell), starting the
//  send, and showing how it ended. Progress is the screen's activity chip.
//

#if os(iOS)
import Combine
import SwiftUI

@MainActor
final class BirchcastSendFlow: ObservableObject {
    /// Non-nil while the show picker is up.
    @Published var choices: [BirchcastShow]?
    @Published var outcome: BirchcastPublisher.Outcome?
    @Published var failure: String?

    private var pendingDocument: DocumentState?
    private var pendingShow: Show?

    func start(_ document: DocumentState, linkedShow: Show?) {
        let publisher = BirchcastPublisher.shared
        guard !publisher.isSending(document.id) else { return }
        Task {
            do {
                switch try await publisher.destination(for: document, linkedShow: linkedShow) {
                case .show(let slug):
                    send(document, toShow: slug, linkedShow: linkedShow)
                case .choose(let shows):
                    pendingDocument = document
                    pendingShow = linkedShow
                    choices = shows
                }
            } catch {
                report(error)
            }
        }
    }

    var linkedShowTitle: String? { pendingShow?.title }

    func picked(_ show: BirchcastShow?) {
        choices = nil
        guard let show, let document = pendingDocument else { return }
        let linkedShow = pendingShow
        pendingDocument = nil
        pendingShow = nil
        // Let the picker finish closing before the result can present.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
            self.send(document, toShow: show.slug, linkedShow: linkedShow)
        }
    }

    private func send(_ document: DocumentState, toShow slug: String, linkedShow: Show?) {
        BirchcastPublisher.shared.send(document, toShow: slug, linkedShow: linkedShow) { [weak self] result in
            switch result {
            case .success(let outcome):
                document.hasUnsavedChanges = false
                document.saveSession()
                self?.outcome = outcome
            case .failure(let error):
                self?.report(error)
            }
        }
    }

    private func report(_ error: Error) {
        // Cancelled from the chip: nothing to report.
        if error is CancellationError { return }
        failure = error.localizedDescription
    }
}

struct BirchcastSendPresentations: ViewModifier {
    @ObservedObject var flow: BirchcastSendFlow
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { flow.choices != nil }, set: { if !$0 { flow.picked(nil) } })) {
                BirchcastShowPicker(shows: flow.choices ?? [], linkedShowTitle: flow.linkedShowTitle) { flow.picked($0) }
                    .presentationDetents([.medium, .large])
            }
            .alert(flow.outcome?.title ?? "", isPresented: Binding(get: { flow.outcome != nil }, set: { if !$0 { flow.outcome = nil } }),
                   presenting: flow.outcome) { outcome in
                Button("Open in Birchcast") { openURL(outcome.episodeURL) }
                Button("Done", role: .cancel) {}
            } message: { outcome in
                Text(outcome.message)
            }
            .alert("Couldn\u{2019}t Send to Birchcast", isPresented: Binding(get: { flow.failure != nil }, set: { if !$0 { flow.failure = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(flow.failure ?? "")
            }
    }
}
#endif
