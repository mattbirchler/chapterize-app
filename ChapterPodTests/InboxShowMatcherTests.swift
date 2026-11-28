//
//  InboxShowMatcherTests.swift
//  ChapterPodTests
//

import Testing
@testable import Chapterize

struct InboxShowMatcherTests {

    private let shows = [
        Show(title: "Cortex"),
        Show(title: "The Talk Show"),
    ]

    @Test func matchesExactTitle() {
        let match = InboxShowMatcher.match(name: "Cortex", in: shows)
        #expect(match?.title == "Cortex")
    }

    @Test func matchIsCaseInsensitive() {
        let match = InboxShowMatcher.match(name: "cortex", in: shows)
        #expect(match?.title == "Cortex")
    }

    @Test func matchTrimsWhitespace() {
        let match = InboxShowMatcher.match(name: "  The Talk Show  ", in: shows)
        #expect(match?.title == "The Talk Show")
    }

    @Test func returnsNilWhenNoTitleMatches() {
        #expect(InboxShowMatcher.match(name: "Unknown Show", in: shows) == nil)
    }

    @Test func returnsNilForNilName() {
        #expect(InboxShowMatcher.match(name: nil, in: shows) == nil)
    }

    @Test func returnsNilForWhitespaceOnlyName() {
        #expect(InboxShowMatcher.match(name: "   ", in: shows) == nil)
    }

    @Test func normalizedNameTrimsAndRejectsEmpty() {
        #expect(InboxShowMatcher.normalizedName("  Cortex ") == "Cortex")
        #expect(InboxShowMatcher.normalizedName("   ") == nil)
        #expect(InboxShowMatcher.normalizedName(nil) == nil)
    }
}
