//
//  AutoTranscribeDecision.swift
//  ChapterPod
//
//  Pure gate for whether an imported document should auto-transcribe.
//  Kept free of any speech-engine or platform dependency so the policy is
//  unit-testable in isolation.
//

import Foundation

enum AutoTranscribeDecision {
    /// Whether auto-transcription should start for a just-loaded document.
    /// - Parameters:
    ///   - settingEnabled: the user's "Transcribe on import" setting.
    ///   - requested: false when this load explicitly opted out (a CLI drop
    ///     that already carries a sidecar SRT/VTT).
    ///   - hasSource: the episode has a usable audio source URL.
    ///   - subtitlesEmpty: no transcript is present yet.
    ///   - isIdle: transcription state is idle (nothing running/finished).
    static func shouldStart(
        settingEnabled: Bool,
        requested: Bool,
        hasSource: Bool,
        subtitlesEmpty: Bool,
        isIdle: Bool
    ) -> Bool {
        settingEnabled
            && requested
            && hasSource
            && subtitlesEmpty
            && isIdle
    }
}
