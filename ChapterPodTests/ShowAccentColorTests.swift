//
//  ShowAccentColorTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct ShowAccentColorTests {

    // MARK: - Hex parsing

    @Test func parsesHexWithAndWithoutHash() {
        let withHash = ShowAccentColor.components(from: "#0288FF")
        let bare = ShowAccentColor.components(from: "0288ff")
        #expect(withHash != nil)
        #expect(bare != nil)
        #expect(withHash?.red == bare?.red)
        #expect(withHash?.green == bare?.green)
        #expect(withHash?.blue == bare?.blue)
        #expect(withHash.map { abs($0.green - 136.0 / 255) < 0.001 } == true)
    }

    @Test func rejectsMalformedHex() {
        #expect(ShowAccentColor.components(from: "") == nil)
        #expect(ShowAccentColor.components(from: "#FFF") == nil)
        #expect(ShowAccentColor.components(from: "#GGGGGG") == nil)
        #expect(ShowAccentColor.components(from: "#0288FF00") == nil)
    }

    @Test func hexRoundTripsThroughComponents() {
        let original = "#3A7BD5"
        let c = ShowAccentColor.components(from: original)!
        #expect(ShowAccentColor.hexString(red: c.red, green: c.green, blue: c.blue) == original)
    }

    @Test func hexStringClampsOutOfRangeComponents() {
        #expect(ShowAccentColor.hexString(red: 1.2, green: -0.3, blue: 0) == "#FF0000")
    }

    // MARK: - Tint derivation

    @Test func saturatedPickProducesDistinctSchemeVariants() {
        let tint = ShowAccentColor.uiTint(fromHex: "#0288FF")
        #expect(tint != nil)
        #expect(tint?.light != tint?.dark)
    }

    @Test func nilAndInvalidHexProduceNoTint() {
        #expect(ShowAccentColor.uiTint(fromHex: nil) == nil)
        #expect(ShowAccentColor.uiTint(fromHex: "nope") == nil)
        #expect(ShowAccentColor.color(fromHex: nil) == nil)
    }

    @Test func saturatedPickMatchesArtworkClampMath() {
        let c = ShowAccentColor.components(from: "#0288FF")!
        let direct = ArtworkColorExtractor.uiTint(fromRed: c.red, green: c.green, blue: c.blue)
        #expect(ShowAccentColor.uiTint(fromHex: "#0288FF") == direct)
    }

    @Test func grayPickStaysGray() {
        // The artwork pipeline would colorize near-grays; an explicit gray
        // pick must not come out reddish.
        let tint = ShowAccentColor.uiTint(fromHex: "#808080")
        let artworkStyle = ArtworkColorExtractor.uiTint(fromRed: 0.5, green: 0.5, blue: 0.5)
        #expect(tint != nil)
        #expect(tint != artworkStyle)
    }

    // MARK: - Show conveniences

    @Test func showExposesCustomAccentOnlyWhenSet() {
        var show = Show(title: "Test")
        #expect(show.customAccentColor == nil)
        #expect(show.customAccentTint == nil)
        show.accentColorHex = "#0288FF"
        #expect(show.customAccentColor != nil)
        #expect(show.customAccentTint != nil)
    }

    @Test func accentColorCountsAsSyncedFieldChange() {
        let a = Show(title: "Test")
        var b = a
        #expect(Show.syncedFieldsDiffer(a, b) == false)
        b.accentColorHex = "#112233"
        #expect(Show.syncedFieldsDiffer(a, b))
    }

    @Test func showDecodesFromJSONWithoutAccentField() throws {
        // A pre-accent shows.json has no accentColorHex key at all; nil
        // optionals are omitted by the synthesized encoder, which makes an
        // encoded accent-less Show byte-for-byte equivalent to a legacy one.
        let legacy = try JSONEncoder().encode(Show(title: "Old Show"))
        #expect(!String(decoding: legacy, as: UTF8.self).contains("accentColorHex"))
        let decoded = try JSONDecoder().decode(Show.self, from: legacy)
        #expect(decoded.accentColorHex == nil)
    }
}
