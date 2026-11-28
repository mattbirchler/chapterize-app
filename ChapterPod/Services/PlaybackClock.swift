//
//  PlaybackClock.swift
//  ChapterPod
//
//  The playhead time, kept apart from the rest of the player. The player
//  moves it ten times a second while audio plays; anything observing it
//  redraws that often. Keeping it out of `AudioPlayerService`'s published
//  properties means a view that only cares about play/pause or the loaded
//  episode no longer rebuilds on every tick. Only time labels, progress
//  bars and the transcript highlight should observe this.
//

import Combine
import SwiftUI

@MainActor
final class PlaybackClock: ObservableObject {
    @Published fileprivate(set) var time: TimeInterval = 0

    fileprivate init() {}

    /// Only `AudioPlayerService` moves the clock.
    static func make() -> (clock: PlaybackClock, set: (TimeInterval) -> Void) {
        let clock = PlaybackClock()
        return (clock, { [weak clock] value in
            guard let clock, clock.time != value else { return }
            clock.time = value
        })
    }
}

/// Rebuilds only its content when the playhead moves.
struct PlaybackTimeReader<Content: View>: View {
    @ObservedObject var clock: PlaybackClock
    @ViewBuilder let content: (TimeInterval) -> Content

    init(_ clock: PlaybackClock, @ViewBuilder content: @escaping (TimeInterval) -> Content) {
        self.clock = clock
        self.content = content
    }

    var body: some View {
        content(clock.time)
    }
}
