//
//  AutoTranscribeDecisionTests.swift
//  ChapterPodTests
//

import Testing
@testable import Chapterize

struct AutoTranscribeDecisionTests {

    /// Every input favorable: should start.
    @Test func startsWhenAllFavorable() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true
        ) == true)
    }

    /// Setting off: never starts.
    @Test func skipsWhenSettingDisabled() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: false,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true
        ) == false)
    }

    /// This load asked to be skipped (CLI drop with a sidecar SRT).
    @Test func skipsWhenNotRequested() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: false,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true
        ) == false)
    }

    /// No audio source yet: never starts.
    @Test func skipsWhenNoSource() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: false,
            subtitlesEmpty: true,
            isIdle: true
        ) == false)
    }

    /// Subtitles already present: do not clobber them.
    @Test func skipsWhenSubtitlesExist() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: false,
            isIdle: true
        ) == false)
    }

    /// Not idle (already transcribing/completed/failed): do not restart.
    @Test func skipsWhenNotIdle() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: false
        ) == false)
    }
}
