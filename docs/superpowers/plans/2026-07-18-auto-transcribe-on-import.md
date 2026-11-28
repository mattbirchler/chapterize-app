# Auto-transcribe on Import Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add an opt-in, off-by-default setting that automatically starts on-device transcription of a document as soon as its imported audio is ready.

**Architecture:** A pure decision helper (`AutoTranscribeDecision`) encodes the gate and is unit-tested in isolation. `DocumentState` calls it at the two points where imported audio becomes ready (MP3 copy, and post-conversion) and starts the existing background transcription when it returns true. A suppression flag is threaded from the CLI inbox so drops that already ship a sidecar SRT do not auto-transcribe. A toggle in `SettingsView` drives the stored setting.

**Tech Stack:** Swift, SwiftUI, swift-testing (`import Testing`), `@testable import Chapterize`. Xcode project `ChapterPod.xcodeproj`, scheme `ChapterPod`.

## Global Constraints

- Setting is **off by default**.
- Setting key (string literal, used verbatim in both reader and writer): `autoTranscribeOnImport`.
- No em dashes in any user-facing copy.
- Toggle label: `Transcribe on import`. Caption: `Automatically start a transcript when you import an episode.`
- Transcription engine is gated `@available(iOS 26.0, macOS 26.0, *)`.
- Free tier respected: auto-transcribe only fires when `purchaseManager?.canTranscribe == true`; otherwise it silently does nothing.
- App module name for tests: `Chapterize`.
- Tests are normally run by the user in Xcode; the `xcodebuild` commands below are the exact equivalents.

---

### Task 1: AutoTranscribeDecision pure helper

**Files:**
- Create: `ChapterPod/Services/AutoTranscribeDecision.swift`
- Test: `ChapterPodTests/AutoTranscribeDecisionTests.swift`

**Interfaces:**
- Consumes: nothing.
- Produces:
  ```swift
  enum AutoTranscribeDecision {
      static func shouldStart(
          settingEnabled: Bool,
          requested: Bool,
          hasSource: Bool,
          subtitlesEmpty: Bool,
          isIdle: Bool,
          canTranscribe: Bool
      ) -> Bool
  }
  ```

- [ ] **Step 1: Write the failing test**

Create `ChapterPodTests/AutoTranscribeDecisionTests.swift`:

```swift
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
            isIdle: true,
            canTranscribe: true
        ) == true)
    }

    /// Setting off: never starts.
    @Test func skipsWhenSettingDisabled() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: false,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true,
            canTranscribe: true
        ) == false)
    }

    /// This load asked to be skipped (CLI drop with a sidecar SRT).
    @Test func skipsWhenNotRequested() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: false,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true,
            canTranscribe: true
        ) == false)
    }

    /// No audio source yet: never starts.
    @Test func skipsWhenNoSource() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: false,
            subtitlesEmpty: true,
            isIdle: true,
            canTranscribe: true
        ) == false)
    }

    /// Subtitles already present: do not clobber them.
    @Test func skipsWhenSubtitlesExist() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: false,
            isIdle: true,
            canTranscribe: true
        ) == false)
    }

    /// Not idle (already transcribing/completed/failed): do not restart.
    @Test func skipsWhenNotIdle() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: false,
            canTranscribe: true
        ) == false)
    }

    /// Free tier exhausted: silently skip.
    @Test func skipsWhenCannotTranscribe() {
        #expect(AutoTranscribeDecision.shouldStart(
            settingEnabled: true,
            requested: true,
            hasSource: true,
            subtitlesEmpty: true,
            isIdle: true,
            canTranscribe: false
        ) == false)
    }
}
```

- [ ] **Step 2: Run the test to verify it fails**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/AutoTranscribeDecisionTests 2>&1 | tail -20`
Expected: FAIL — compile error, "cannot find 'AutoTranscribeDecision' in scope".

- [ ] **Step 3: Write the minimal implementation**

Create `ChapterPod/Services/AutoTranscribeDecision.swift`:

```swift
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
    ///   - canTranscribe: purchase gate (free-tier allowance remaining or unlocked).
    static func shouldStart(
        settingEnabled: Bool,
        requested: Bool,
        hasSource: Bool,
        subtitlesEmpty: Bool,
        isIdle: Bool,
        canTranscribe: Bool
    ) -> Bool {
        settingEnabled
            && requested
            && hasSource
            && subtitlesEmpty
            && isIdle
            && canTranscribe
    }
}
```

- [ ] **Step 4: Run the test to verify it passes**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/AutoTranscribeDecisionTests 2>&1 | tail -20`
Expected: PASS — all 7 tests pass.

> Note: the new files must be added to the `ChapterPod` app target and the test file to the `ChapterPodTests` target. If the project uses file-system synchronized groups this is automatic; otherwise add them in Xcode before running.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Services/AutoTranscribeDecision.swift ChapterPodTests/AutoTranscribeDecisionTests.swift
git commit -m "Add AutoTranscribeDecision gate with tests"
```

---

### Task 2: Wire the decision into DocumentState

**Files:**
- Modify: `ChapterPod/DocumentState.swift` (add `autoTranscribe` param to `loadAudioFile`, add stored flag + `maybeStartAutoTranscription()`, call at both ready points near lines 415 and 468)

**Interfaces:**
- Consumes: `AutoTranscribeDecision.shouldStart(...)` (Task 1); existing `startBackgroundTranscription()`, `generatedSubtitles`, `transcriptionState`, `episode`, `purchaseManager`.
- Produces:
  - `func loadAudioFile(from url: URL, autoTranscribe: Bool = true, applyProfile: (@Sendable (String, inout Episode) -> Void)? = nil) async`
  - `private func maybeStartAutoTranscription()`

- [ ] **Step 1: Add the `autoTranscribe` parameter and stored flag**

In `ChapterPod/DocumentState.swift`, change the `loadAudioFile` signature (currently at line 343):

```swift
    func loadAudioFile(from url: URL, autoTranscribe: Bool = true, applyProfile: (@Sendable (String, inout Episode) -> Void)? = nil) async {
```

Immediately after the opening line of the method body (right after `isLoading = true`), record the flag on a new stored property so the async conversion continuation can read it. First add the property near the other private task handles (e.g. just below `private var transcriptionTask: Task<Void, Never>?` at line 67):

```swift
    /// Whether the in-flight load should auto-transcribe once audio is ready.
    /// Set at the start of `loadAudioFile`; read at each "audio ready" point.
    private var autoTranscribeOnLoad = true
```

Then, at the top of `loadAudioFile`, set it (place directly under `isLoading = true` at line 344):

```swift
        autoTranscribeOnLoad = autoTranscribe
```

- [ ] **Step 2: Add `maybeStartAutoTranscription()`**

In the `// MARK: - Transcription` section of `ChapterPod/DocumentState.swift`, directly above `func startBackgroundTranscription()` (line 666), add:

```swift
    /// Starts a background transcription for a just-imported document when the
    /// user's setting and all gates allow it. Silently does nothing otherwise.
    private func maybeStartAutoTranscription() {
        guard #available(iOS 26.0, macOS 26.0, *) else { return }

        let isIdle: Bool
        if case .idle = transcriptionState { isIdle = true } else { isIdle = false }

        guard AutoTranscribeDecision.shouldStart(
            settingEnabled: UserDefaults.standard.bool(forKey: "autoTranscribeOnImport"),
            requested: autoTranscribeOnLoad,
            hasSource: episode?.sourceURL != nil,
            subtitlesEmpty: generatedSubtitles.isEmpty,
            isIdle: isIdle,
            canTranscribe: purchaseManager?.canTranscribe ?? false
        ) else { return }

        startBackgroundTranscription()
    }
```

- [ ] **Step 3: Call it at both "audio ready" points**

In `loadAudioFile`, the non-conversion (MP3) branch currently ends with (line 414-415):

```swift
                saveSession(originalFileName: originalName)
                prepareWaveform()
```

Add the call right after `prepareWaveform()`:

```swift
                saveSession(originalFileName: originalName)
                prepareWaveform()
                maybeStartAutoTranscription()
```

In `performBackgroundConversion`, the success path currently ends with (line 467-469):

```swift
            saveSession(originalFileName: fileName)
            prepareWaveform()
            print("🔄 [AudioConversion] Background conversion complete, UI updated")
```

Add the call right after `prepareWaveform()`:

```swift
            saveSession(originalFileName: fileName)
            prepareWaveform()
            maybeStartAutoTranscription()
            print("🔄 [AudioConversion] Background conversion complete, UI updated")
```

- [ ] **Step 4: Build to verify it compiles**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -5`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/DocumentState.swift
git commit -m "Auto-start transcription when imported audio is ready"
```

---

### Task 3: Thread the suppression flag through AppState and InboxService

**Files:**
- Modify: `ChapterPod/AppState.swift` (add `autoTranscribe` param to `addDocument`, forward to `loadAudioFile`, around lines 203-220)
- Modify: `ChapterPod/Services/InboxService.swift` (pass suppression when a sidecar subtitle exists, around line 162)

**Interfaces:**
- Consumes: `DocumentState.loadAudioFile(from:autoTranscribe:applyProfile:)` (Task 2).
- Produces: `func addDocument(from url: URL, show: Show? = nil, allowAssociationPrompt: Bool = true, autoTranscribe: Bool = true) async -> DocumentState`

- [ ] **Step 1: Add the `autoTranscribe` parameter to `addDocument`**

In `ChapterPod/AppState.swift`, change the signature (line 203):

```swift
    func addDocument(from url: URL, show: Show? = nil, allowAssociationPrompt: Bool = true, autoTranscribe: Bool = true) async -> DocumentState {
```

Then forward it to the load call. The current call (line 213) is:

```swift
        await doc.loadAudioFile(from: url) { _, episode in
```

Change it to:

```swift
        await doc.loadAudioFile(from: url, autoTranscribe: autoTranscribe) { _, episode in
```

- [ ] **Step 2: Suppress auto-transcribe for CLI drops that carry a sidecar SRT**

In `ChapterPod/Services/InboxService.swift`, the current import call (line 162) is:

```swift
            let doc = await appState.addDocument(from: drop.audioURL, allowAssociationPrompt: false)
```

Change it to:

```swift
            let doc = await appState.addDocument(from: drop.audioURL, allowAssociationPrompt: false, autoTranscribe: drop.subtitleURL == nil)
```

- [ ] **Step 3: Build to verify it compiles**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -5`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/AppState.swift ChapterPod/Services/InboxService.swift
git commit -m "Skip auto-transcribe for inbox drops with a sidecar SRT"
```

---

### Task 4: Add the Settings toggle

**Files:**
- Modify: `ChapterPod/Views/SettingsView.swift` (add `@AppStorage` and a `SettingsRow` with a `Toggle` in the "Settings" section)

**Interfaces:**
- Consumes: existing `SettingsSection`, `SettingsRow`. Writes the `autoTranscribeOnImport` key read by `DocumentState` (Task 2).
- Produces: user-visible toggle.

- [ ] **Step 1: Add the backing `@AppStorage`**

In `ChapterPod/Views/SettingsView.swift`, next to the other `@AppStorage` declarations (lines 13-14), add:

```swift
    @AppStorage("autoTranscribeOnImport") private var autoTranscribeOnImport = false
```

- [ ] **Step 2: Add the toggle row**

In the `SettingsSection(header: "Settings")` block, add a new `SettingsRow` after the MP3 Quality row (after its closing `}` at line 64, before the section's closing `}` at line 65):

```swift
                        SettingsRow(
                            icon: "text.bubble",
                            iconColor: .green,
                            title: "Transcribe on import",
                            subtitle: "Automatically start a transcript when you import an episode."
                        ) {
                            Toggle("", isOn: $autoTranscribeOnImport)
                                .labelsHidden()
                        }
```

- [ ] **Step 3: Build to verify it compiles**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -5`
Expected: `** BUILD SUCCEEDED **`

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/SettingsView.swift
git commit -m "Add Transcribe on import setting toggle"
```

---

### Task 5: Full-suite regression check

- [ ] **Step 1: Run the full test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' 2>&1 | tail -20`
Expected: all tests pass (including the new `AutoTranscribeDecisionTests`).

- [ ] **Step 2: Manual verification checklist (in Xcode / running app)**

Confirm, on a running build:
- Setting is OFF by default; importing an MP3 does nothing extra.
- With setting ON, importing an MP3 starts the transcription progress UI automatically.
- With setting ON, importing an M4A/WAV starts transcription only after conversion finishes.
- With setting ON, importing a file that already has a transcript (or a CLI drop with a sidecar SRT) does not start a transcription.
- On the free tier with transcriptions exhausted, importing with the setting ON does nothing (no popup).

## Self-Review Notes

- **Spec coverage:** setting + default off (Task 4), trigger at both ready points (Task 2), full gate incl. free tier and OS availability (Tasks 1-2), CLI sidecar suppression (Task 3), pure testable helper + tests (Task 1), regression (Task 5). All spec sections covered.
- **Type consistency:** `AutoTranscribeDecision.shouldStart(settingEnabled:requested:hasSource:subtitlesEmpty:isIdle:canTranscribe:)` used identically in Task 1 and Task 2. `loadAudioFile(from:autoTranscribe:applyProfile:)` defined in Task 2, called in Task 3. `addDocument(...autoTranscribe:)` defined and called in Task 3. Key `autoTranscribeOnImport` identical in Tasks 2 and 4.
- **No placeholders:** every code step shows full content.
