# Premium UI Phase 1: Artwork Tint Foundation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each open document derives a legibility-clamped tint from its episode artwork and that tint themes the Studio editor: ambient background, header hero wash, environment accent, waveform progress, and a glassier NowPlayingCard with episode artwork.

**Architecture:** A pure HSB clamp in `ArtworkColorExtractor` produces a `DocumentTint` (light + dark variants). `DocumentState` recomputes its tint whenever episode artwork changes; `AppState` forwards the selected document's tint. Views consume a resolved `Color` through a new `\.documentTint` environment value plus `.tint()` at the editor root. Spec: `docs/superpowers/specs/2026-07-22-premium-ui-design.md` (Part 1).

**Tech Stack:** SwiftUI (iOS 26 / macOS 26), swift-testing for new pure-logic tests, XCTest for the DocumentState test (matches the existing file), no new dependencies.

## Global Constraints

- Deployment targets iOS 26.0 / macOS 26.0; `glassEffect` and `@Entry` are available.
- Light AND dark mode are both first-class; every visual change ships with per-scheme values.
- No em dashes in any user-facing copy.
- No changes to the chapter list's layout or interactions (`ChapterRowView` gets color-only swaps, nothing structural).
- No new persisted data; tints are derived at runtime.
- Module name for tests is `Chapterize` (`@testable import Chapterize`).
- Commit messages: plain imperative sentence, repo style (e.g. "Add artwork tint clamping"), no `feat:` prefixes.
- All test/build commands run from `/Users/matt/Apps/ChapterPod`. If a command errors with "scheme not found", run `xcodebuild -list -project ChapterPod.xcodeproj` and use the single app scheme it prints.
- Phases 2 (transcript reader) and 3 (dashboard) are separate plans; do not start them here.

---

### Task 1: HSB conversion and UI clamp helpers

**Files:**
- Modify: `ChapterPod/Utilities/ArtworkColorExtractor.swift`
- Create: `ChapterPodTests/ArtworkColorExtractorTests.swift`

**Interfaces:**
- Consumes: nothing new.
- Produces: `ArtworkColorExtractor.hsb(fromRed:green:blue:) -> (hue: Double, saturation: Double, brightness: Double)` and `ArtworkColorExtractor.clampForUI(saturation:brightness:darkScheme:) -> (saturation: Double, brightness: Double)`. Task 2 builds `uiTint` on these.

- [ ] **Step 1: Write the failing tests**

Create `ChapterPodTests/ArtworkColorExtractorTests.swift`:

```swift
//
//  ArtworkColorExtractorTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
import CoreGraphics
import ImageIO
@testable import Chapterize

struct ArtworkColorExtractorTests {

    // MARK: - HSB conversion

    @Test func hsbOfPureRed() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 1, green: 0, blue: 0)
        #expect(abs(hsb.hue - 0) < 0.001)
        #expect(abs(hsb.saturation - 1) < 0.001)
        #expect(abs(hsb.brightness - 1) < 0.001)
    }

    @Test func hsbOfPureBlue() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0, green: 0, blue: 1)
        #expect(abs(hsb.hue - 2.0 / 3.0) < 0.001)
        #expect(abs(hsb.saturation - 1) < 0.001)
        #expect(abs(hsb.brightness - 1) < 0.001)
    }

    @Test func hsbOfMidGrayHasZeroSaturation() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0.5, green: 0.5, blue: 0.5)
        #expect(hsb.saturation == 0)
        #expect(abs(hsb.brightness - 0.5) < 0.001)
    }

    @Test func hsbOfBlackIsZeroBrightness() {
        let hsb = ArtworkColorExtractor.hsb(fromRed: 0, green: 0, blue: 0)
        #expect(hsb.saturation == 0)
        #expect(hsb.brightness == 0)
    }

    // MARK: - UI clamp

    @Test func clampRaisesLowSaturation() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 0.05, brightness: 0.5, darkScheme: true)
        #expect(c.saturation == 0.25)
    }

    @Test func clampCapsHighSaturation() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 1.0, brightness: 0.5, darkScheme: true)
        #expect(c.saturation == 0.85)
    }

    @Test func clampBrightnessDarkScheme() {
        // Near-black comes up to the floor, near-white comes down to the cap.
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.1, darkScheme: true).brightness == 0.55)
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 1.0, darkScheme: true).brightness == 0.80)
    }

    @Test func clampBrightnessLightScheme() {
        // Light mode wants a darker color for contrast on white backgrounds.
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.1, darkScheme: false).brightness == 0.35)
        #expect(ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 1.0, darkScheme: false).brightness == 0.60)
    }

    @Test func clampLeavesMidValuesAlone() {
        let c = ArtworkColorExtractor.clampForUI(saturation: 0.5, brightness: 0.6, darkScheme: true)
        #expect(c.saturation == 0.5)
        #expect(c.brightness == 0.6)
    }
}

// MARK: - Shared test image helper (used by later tint tests too)

enum TestImages {
    /// An 8x8 PNG of a single solid color.
    static func solidPNG(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
        let size = 8
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8,
            bytesPerRow: size * 4, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: red, green: green, blue: blue, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size, height: size))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ArtworkColorExtractorTests 2>&1 | tail -10`
Expected: build FAILURE with "type 'ArtworkColorExtractor' has no member 'hsb'" (compile error is the failing state here).

- [ ] **Step 3: Implement the helpers**

In `ChapterPod/Utilities/ArtworkColorExtractor.swift`, add inside the `enum ArtworkColorExtractor` (below `dominantColor`):

```swift
    // MARK: - UI tint math

    /// Textbook RGB -> HSB conversion. Hue is 0...1 (fraction of the wheel).
    static func hsb(fromRed r: Double, green g: Double, blue b: Double) -> (hue: Double, saturation: Double, brightness: Double) {
        let maxC = max(r, g, b)
        let minC = min(r, g, b)
        let delta = maxC - minC

        var hue = 0.0
        if delta > 0 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxC == g {
                hue = (b - r) / delta + 2
            } else {
                hue = (r - g) / delta + 4
            }
            hue /= 6
            if hue < 0 { hue += 1 }
        }

        let saturation = maxC == 0 ? 0 : delta / maxC
        return (hue, saturation, maxC)
    }

    /// Clamps saturation and brightness so an arbitrary artwork color is safe
    /// to drive UI: never gray, never blinding, dark enough for light mode and
    /// bright enough for dark mode.
    static func clampForUI(saturation: Double, brightness: Double, darkScheme: Bool) -> (saturation: Double, brightness: Double) {
        let s = min(max(saturation, 0.25), 0.85)
        let b = darkScheme
            ? min(max(brightness, 0.55), 0.80)
            : min(max(brightness, 0.35), 0.60)
        return (s, b)
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ArtworkColorExtractorTests 2>&1 | tail -10`
Expected: TEST SUCCEEDED. (If the compiler complains about main-actor isolation calling these from tests, mark the two new static funcs `nonisolated` and re-run.)

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Utilities/ArtworkColorExtractor.swift ChapterPodTests/ArtworkColorExtractorTests.swift
git commit -m "Add HSB conversion and UI clamp helpers to ArtworkColorExtractor"
```

---

### Task 2: DocumentTint and uiTint(for:)

**Files:**
- Modify: `ChapterPod/Utilities/ArtworkColorExtractor.swift`
- Modify: `ChapterPodTests/ArtworkColorExtractorTests.swift`

**Interfaces:**
- Consumes: `hsb(fromRed:green:blue:)`, `clampForUI(saturation:brightness:darkScheme:)`, existing `dominantColor(from:)`.
- Produces: `struct DocumentTint: Equatable { let light: Color; let dark: Color; func resolved(for scheme: ColorScheme) -> Color }` and `ArtworkColorExtractor.uiTint(for data: Data?) -> DocumentTint?`. Tasks 3 and 4 rely on these exact names.

- [ ] **Step 1: Write the failing tests**

Add to `ArtworkColorExtractorTests.swift` inside the struct:

```swift
    // MARK: - uiTint

    @Test func uiTintNilForNilData() {
        #expect(ArtworkColorExtractor.uiTint(for: nil) == nil)
    }

    @Test func uiTintNilForGarbageData() {
        #expect(ArtworkColorExtractor.uiTint(for: Data([0x00, 0x01, 0x02])) == nil)
    }

    @Test func uiTintFromSolidArtworkHasDistinctSchemeVariants() {
        let data = TestImages.solidPNG(red: 0.1, green: 0.3, blue: 0.9)
        let tint = ArtworkColorExtractor.uiTint(for: data)
        #expect(tint != nil)
        // Brightness clamps differ per scheme, so the variants must differ.
        #expect(tint?.light != tint?.dark)
    }

    @Test func uiTintResolvesPerScheme() {
        let data = TestImages.solidPNG(red: 0.9, green: 0.2, blue: 0.1)
        let tint = ArtworkColorExtractor.uiTint(for: data)!
        #expect(tint.resolved(for: .light) == tint.light)
        #expect(tint.resolved(for: .dark) == tint.dark)
    }
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ArtworkColorExtractorTests 2>&1 | tail -10`
Expected: build FAILURE with "has no member 'uiTint'".

- [ ] **Step 3: Implement**

In `ChapterPod/Utilities/ArtworkColorExtractor.swift`, add above the `enum ArtworkColorExtractor` declaration:

```swift
/// Artwork-derived accent for one document, pre-resolved for both appearances.
/// Light mode gets a darker variant for contrast on white; dark mode a
/// brighter one.
struct DocumentTint: Equatable {
    let light: Color
    let dark: Color

    func resolved(for scheme: ColorScheme) -> Color {
        scheme == .dark ? dark : light
    }
}
```

Then inside `ArtworkColorExtractor`, below `clampForUI`:

```swift
    /// The document-tint pipeline: dominant artwork color, clamped per scheme.
    /// Nil whenever the data is missing or not a decodable image; callers fall
    /// back to the accent color.
    static func uiTint(for data: Data?) -> DocumentTint? {
        guard let data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let cgColor = dominantColor(from: image),
              let comps = cgColor.components, comps.count >= 3 else { return nil }

        let base = hsb(fromRed: comps[0], green: comps[1], blue: comps[2])
        let lightC = clampForUI(saturation: base.saturation, brightness: base.brightness, darkScheme: false)
        let darkC = clampForUI(saturation: base.saturation, brightness: base.brightness, darkScheme: true)
        return DocumentTint(
            light: Color(hue: base.hue, saturation: lightC.saturation, brightness: lightC.brightness),
            dark: Color(hue: base.hue, saturation: darkC.saturation, brightness: darkC.brightness)
        )
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/ArtworkColorExtractorTests 2>&1 | tail -10`
Expected: TEST SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Utilities/ArtworkColorExtractor.swift ChapterPodTests/ArtworkColorExtractorTests.swift
git commit -m "Add DocumentTint with per-scheme artwork tint extraction"
```

---

### Task 3: DocumentState.artworkTint and AppState forwarding

**Files:**
- Modify: `ChapterPod/DocumentState.swift:22` (the `episode` property)
- Modify: `ChapterPod/AppState.swift` (compatibility layer)
- Test: `ChapterPodTests/DocumentStateTests.swift`

**Interfaces:**
- Consumes: `ArtworkColorExtractor.uiTint(for:)`, `DocumentTint` (Task 2).
- Produces: `DocumentState.artworkTint: DocumentTint?` (published, read-only outside) and `AppState.artworkTint: DocumentTint?` (computed, forwards to `selectedDocument`). Task 4 reads `appState.artworkTint`.

- [ ] **Step 1: Write the failing test**

`DocumentStateTests.swift` is XCTest; add this method inside its test class, matching the file's existing style:

```swift
    @MainActor
    func testArtworkTintTracksEpisodeArtwork() {
        let doc = DocumentState()

        doc.episode = Episode(title: "No Art")
        XCTAssertNil(doc.artworkTint)

        var withArt = doc.episode!
        withArt.artwork = TestImages.solidPNG(red: 0.1, green: 0.3, blue: 0.9)
        doc.episode = withArt
        XCTAssertNotNil(doc.artworkTint)

        var artRemoved = doc.episode!
        artRemoved.artwork = nil
        doc.episode = artRemoved
        XCTAssertNil(doc.artworkTint)
    }
```

- [ ] **Step 2: Run test to verify it fails**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentStateTests 2>&1 | tail -10`
Expected: build FAILURE with "has no member 'artworkTint'".

- [ ] **Step 3: Implement**

In `ChapterPod/DocumentState.swift`, replace the line `@Published var episode: Episode?` with:

```swift
    @Published var episode: Episode? {
        didSet {
            // Data == fast-paths identical backing storage, so ordinary chapter
            // and title edits skip the image work entirely.
            if oldValue?.artwork != episode?.artwork {
                artworkTint = ArtworkColorExtractor.uiTint(for: episode?.artwork)
            }
        }
    }

    /// Artwork-derived accent for this document; nil without artwork. Derived,
    /// never persisted: session restore reassigns `episode` and recomputes it.
    @Published private(set) var artworkTint: DocumentTint?
```

In `ChapterPod/AppState.swift`, add alongside the other computed forwarding properties of the compatibility layer (near `currentEpisode`):

```swift
    /// Artwork tint of the selected document; nil when it has no artwork.
    var artworkTint: DocumentTint? {
        selectedDocument?.artworkTint
    }
```

- [ ] **Step 4: Run tests to verify they pass**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests/DocumentStateTests 2>&1 | tail -10`
Expected: TEST SUCCEEDED.

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/DocumentState.swift ChapterPod/AppState.swift ChapterPodTests/DocumentStateTests.swift
git commit -m "Derive a per-document artwork tint on DocumentState"
```

---

### Task 4: documentTint environment value, editor injection, ambient background

**Files:**
- Create: `ChapterPod/Utilities/DocumentTintEnvironment.swift`
- Modify: `ChapterPod/Views/EpisodeEditorView.swift`

**Interfaces:**
- Consumes: `AppState.artworkTint` (Task 3), `DocumentTint.resolved(for:)` (Task 2).
- Produces: `EnvironmentValues.documentTint: Color` (defaults to `.accentColor`) available to every view under the editor; Tasks 5 and 6 read `@Environment(\.documentTint)`.

- [ ] **Step 1: Create the environment value**

Create `ChapterPod/Utilities/DocumentTintEnvironment.swift`:

```swift
//
//  DocumentTintEnvironment.swift
//  ChapterPod
//

import SwiftUI

extension EnvironmentValues {
    /// The resolved artwork tint for the current document. Defaults to the
    /// accent color so views outside the editor (or episodes without artwork)
    /// keep the standard appearance.
    @Entry var documentTint: Color = .accentColor
}
```

- [ ] **Step 2: Inject the tint at the editor root**

In `ChapterPod/Views/EpisodeEditorView.swift`, add these properties near the other `@Environment`/`@State` properties of `EpisodeEditorView`:

```swift
    @Environment(\.colorScheme) private var colorScheme

    /// This document's tint, resolved for the current appearance.
    private var documentTint: Color {
        appState.artworkTint?.resolved(for: colorScheme) ?? .accentColor
    }

    /// Faint full-editor wash; the "full ambient" treatment from the spec.
    private var ambientGradient: LinearGradient {
        LinearGradient(
            colors: [
                documentTint.opacity(colorScheme == .dark ? 0.16 : 0.10),
                documentTint.opacity(colorScheme == .dark ? 0.05 : 0.03),
                .clear
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }
```

Note: `EpisodeEditorView` already has `@Environment(\.openWindow)` inside `#if os(macOS)`; the new `colorScheme` property must be OUTSIDE any `#if` block.

In `body`, append two modifiers to the existing chain (after `.onChange(of: appState.generatedSubtitles.isEmpty) { ... }`):

```swift
        .tint(documentTint)
        .environment(\.documentTint, documentTint)
```

- [ ] **Step 3: Add the ambient background**

Still in `EpisodeEditorView.swift`, inside `editorContent`, find the `VStack(spacing: 0) { ... }` that holds the conversion banner and editor, and add a `.background` modifier to it, directly before the existing `.safeAreaInset(edge: .bottom)`:

```swift
            .background(alignment: .top) {
                ambientGradient
                    .ignoresSafeArea()
            }
```

- [ ] **Step 4: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 5: Commit**

```bash
git add ChapterPod/Utilities/DocumentTintEnvironment.swift ChapterPod/Views/EpisodeEditorView.swift
git commit -m "Theme the editor with an ambient artwork tint"
```

---

### Task 5: Header hero wash and tinted artwork shadow

**Files:**
- Modify: `ChapterPod/Views/EpisodeEditorView.swift` (`editorStack`)
- Modify: `ChapterPod/Views/EpisodeHeaderView.swift`

**Interfaces:**
- Consumes: `documentTint` computed property (Task 4), `\.documentTint` environment (Task 4).
- Produces: visual only; nothing downstream.

- [ ] **Step 1: Add the hero wash in editorStack**

In `EpisodeEditorView.editorStack`, replace:

```swift
            if !shouldHideHeaderForTranscript {
                EpisodeHeaderView(episode: episode)
                    .padding()

                Divider()
            }
```

with:

```swift
            if !shouldHideHeaderForTranscript {
                EpisodeHeaderView(episode: episode)
                    .padding()
                    .background {
                        LinearGradient(
                            colors: [
                                documentTint.opacity(colorScheme == .dark ? 0.30 : 0.18),
                                documentTint.opacity(colorScheme == .dark ? 0.12 : 0.06),
                                .clear
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
```

(The `Divider()` goes away on purpose: the wash fading out now provides the separation, and a hard hairline on top of a gradient looks broken.)

- [ ] **Step 2: Tint the artwork shadow**

In `ChapterPod/Views/EpisodeHeaderView.swift`, add to `EpisodeHeaderView`'s properties:

```swift
    @Environment(\.documentTint) private var documentTint
```

Then in `body`, on the artwork, append a shadow after `.clipShape(RoundedRectangle(cornerRadius: artworkCornerRadius))`:

```swift
                .shadow(color: documentTint.opacity(0.35), radius: 10, y: 5)
```

- [ ] **Step 3: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 4: Commit**

```bash
git add ChapterPod/Views/EpisodeEditorView.swift ChapterPod/Views/EpisodeHeaderView.swift
git commit -m "Add artwork-tinted hero wash behind the episode header"
```

---

### Task 6: Tint the waveform, player card, and remaining accent spots

**Files:**
- Modify: `ChapterPod/Views/WaveformScrubberView.swift:79,91-92`
- Modify: `ChapterPod/Views/NowPlayingCard.swift`
- Modify: `ChapterPod/Views/TranscriptChapterView.swift` (`TranscriptRowView`)
- Modify: `ChapterPod/Views/ChapterRowView.swift:68,174` (color-only)

**Interfaces:**
- Consumes: `\.documentTint` environment (Task 4).
- Produces: visual only; nothing downstream.

- [ ] **Step 1: WaveformScrubberView uses the tint**

Add to `WaveformScrubberView`'s properties:

```swift
    @Environment(\.documentTint) private var documentTint
```

In `bars(levels:size:)`, replace:

```swift
                context.fill(path, with: .color(played ? Color.accentColor : Color.secondary.opacity(0.35)))
```

with:

```swift
                context.fill(path, with: .color(played ? documentTint : Color.secondary.opacity(0.35)))
```

In `placeholder(size:)`, replace `.fill(Color.accentColor)` with `.fill(documentTint)`.

- [ ] **Step 2: NowPlayingCard gains artwork, glass, tint, rolling digits**

In `ChapterPod/Views/NowPlayingCard.swift`:

Add to properties:

```swift
    @Environment(\.documentTint) private var documentTint
```

Add this helper view below `addChapterButton`:

```swift
    @ViewBuilder
    private var artworkThumb: some View {
        if let data = appState.currentEpisode?.artwork,
           let image = PlatformImage(data: data) {
            Image(platformImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 6))
        }
    }
```

In `body`, add the thumbnail as the first element of both layouts. Compact branch:

```swift
            if useCompactLayout {
                scrubberRow
                HStack(spacing: 16) {
                    artworkThumb
                    transportCluster
                    Spacer()
                    speedMenu
                    addChapterButton
                }
            } else {
                HStack(spacing: 16) {
                    artworkThumb
                    transportCluster
                    scrubberRow
                    speedMenu
                    addChapterButton
                }
            }
```

Replace the card chrome. Delete these three modifiers:

```swift
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(Color.primary.opacity(0.08))
        )
        .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
```

and replace with:

```swift
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16))
```

In `scrubberRow`, give both time labels rolling digits. Current time becomes:

```swift
            Text(TimeFormatter.string(from: audioPlayer.currentTime))
                .font(.system(.subheadline, design: .monospaced))
                .contentTransition(.numericText())
                .animation(.linear(duration: 0.2), value: audioPlayer.currentTime)
```

Remaining time becomes:

```swift
            Text("-" + TimeFormatter.string(from: max(0, audioPlayer.duration - audioPlayer.currentTime)))
                .font(.system(.subheadline, design: .monospaced))
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .animation(.linear(duration: 0.2), value: audioPlayer.currentTime)
```

In `addChapterButton`, replace `.foregroundStyle(Color.accentColor)` with `.foregroundStyle(documentTint)`.

- [ ] **Step 3: TranscriptRowView accent swap**

In `ChapterPod/Views/TranscriptChapterView.swift`, add to `TranscriptRowView`'s properties (the `@Environment` wrapper does not disturb the custom `Equatable` conformance):

```swift
    @Environment(\.documentTint) private var documentTint
```

Replace every `Color.accentColor` inside `TranscriptRowView` with `documentTint`. There are five: the add-chapter button's foreground, the two `Rectangle()` fills and the `Capsule()` fill in `chapterMarker` plus the drag-preview `Capsule()`, and the two occurrences in `backgroundColor` (`.opacity(0.25)` targeted and `.opacity(0.1)` currently playing).

- [ ] **Step 4: ChapterRowView color-only swap**

In `ChapterPod/Views/ChapterRowView.swift`, add to `ChapterRowView`'s properties:

```swift
    @Environment(\.documentTint) private var documentTint
```

Replace exactly two colors (NO structural changes to this file, per the spec):
- Line ~68, the image drop-target stroke: `strokeBorder(Color.accentColor, lineWidth: 2)` becomes `strokeBorder(documentTint, lineWidth: 2)`.
- Line ~174, the iOS link icon: `chapter.linkURL != nil ? Color.accentColor : .secondary` becomes `chapter.linkURL != nil ? documentTint : .secondary`.

- [ ] **Step 5: Verify no editor-scoped accent stragglers**

Run: `grep -n "Color.accentColor" ChapterPod/Views/*.swift`
Expected: remaining hits only in files outside the tinted editor surface (e.g. `DropZoneView.swift`, `SRTDropChip.swift`, `SRTDownloadButton.swift`, dashboard files). Those keep the standard accent on purpose. If a hit remains in `NowPlayingCard.swift`, `WaveformScrubberView.swift`, `TranscriptChapterView.swift`, or `ChapterRowView.swift`, fix it per the patterns above.

- [ ] **Step 6: Build both platforms**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 7: Commit**

```bash
git add ChapterPod/Views/WaveformScrubberView.swift ChapterPod/Views/NowPlayingCard.swift ChapterPod/Views/TranscriptChapterView.swift ChapterPod/Views/ChapterRowView.swift
git commit -m "Tint the waveform, player card, and editor accents from artwork"
```

---

### Task 7: Full verification

**Files:** none created; verification only.

- [ ] **Step 1: Run the full unit test suite**

Run: `xcodebuild test -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' -only-testing:ChapterPodTests 2>&1 | tail -10`
Expected: TEST SUCCEEDED. (Do not run ChapterPodUITests; `testExample` fails pre-existing on main.)

- [ ] **Step 2: Build both platforms clean**

Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'platform=macOS' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED
Run: `xcodebuild -project ChapterPod.xcodeproj -scheme ChapterPod -destination 'generic/platform=iOS Simulator' build 2>&1 | tail -3`
Expected: BUILD SUCCEEDED

- [ ] **Step 3: Hand off for manual visual review**

Report to the user for a manual pass in Xcode. The checklist they need:
- Light AND dark mode, macOS and iOS: ambient wash and hero wash visible but subtle, text legible everywhere.
- An episode with no artwork: everything falls back to the standard accent, no blank washes.
- Garish artwork (pure white, pure black, neon): tint stays legible thanks to the clamp.
- Switching document tabs re-themes the editor immediately.
- NowPlayingCard shows artwork, glass chrome, rolling time digits.
- Chapter list looks and behaves exactly as before apart from the two swapped colors.
