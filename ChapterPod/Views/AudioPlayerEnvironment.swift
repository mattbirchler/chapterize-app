//
//  AudioPlayerEnvironment.swift
//  ChapterPod
//
//  Non-observing access to the app's AudioPlayerService. @EnvironmentObject
//  subscribes a view to every objectWillChange, and the player publishes
//  currentTime at 10Hz during playback; views that only need to *send*
//  commands to the player (seek from a chapter row, for example) read this
//  key instead so playback ticks never re-render them.
//

import SwiftUI

private struct AudioPlayerServiceKey: EnvironmentKey {
    static let defaultValue: AudioPlayerService? = nil
}

extension EnvironmentValues {
    var audioPlayerService: AudioPlayerService? {
        get { self[AudioPlayerServiceKey.self] }
        set { self[AudioPlayerServiceKey.self] = newValue }
    }
}
