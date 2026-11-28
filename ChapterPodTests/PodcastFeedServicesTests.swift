//
//  PodcastFeedServicesTests.swift
//  ChapterPodTests
//

import Testing
import Foundation
@testable import Chapterize

struct PodcastFeedServicesTests {

    // MARK: - extractPodcastId

    @Test func extractsIdFromApplePodcastsURL() async throws {
        let id = try await iTunesAPIService.shared.extractPodcastId(
            from: "https://podcasts.apple.com/us/podcast/the-talk-show/id528458508"
        )
        #expect(id == "528458508")
    }

    @Test func extractsIdFromQueryForm() async throws {
        let id = try await iTunesAPIService.shared.extractPodcastId(from: "https://example.com/lookup?id=123456789")
        #expect(id == "123456789")
    }

    @Test func passesThroughBareId() async throws {
        let id = try await iTunesAPIService.shared.extractPodcastId(from: "528458508")
        #expect(id == "528458508")
    }

    @Test func throwsOnGarbage() async {
        await #expect(throws: iTunesAPIError.self) {
            try await iTunesAPIService.shared.extractPodcastId(from: "not a podcast url")
        }
    }

    // MARK: - podcastId(from:) as the search/lookup branch

    @Test("A pasted Apple Podcasts link is treated as a direct lookup")
    func podcastIdFromLink() {
        #expect(iTunesAPIService.podcastId(
            from: "https://podcasts.apple.com/us/podcast/comfort-zone/id1749879483"
        ) == "1749879483")
    }

    @Test("A bare collection ID is treated as a direct lookup")
    func podcastIdFromBareId() {
        #expect(iTunesAPIService.podcastId(from: "1749879483") == "1749879483")
    }

    @Test("A show title is not an ID, so it routes to search")
    func podcastIdNilForSearchTerm() {
        #expect(iTunesAPIService.podcastId(from: "Comfort Zone") == nil)
        #expect(iTunesAPIService.podcastId(from: "99% Invisible") == nil)
        #expect(iTunesAPIService.podcastId(from: "") == nil)
    }

    @Test("A short number is a search term, not an ID")
    func shortNumberIsNotAnId() {
        #expect(iTunesAPIService.podcastId(from: "1234") == nil)
    }

    // MARK: - Search results

    private func searchResponse(_ resultsJSON: String) throws -> iTunesSearchResponse {
        let json = """
        {"resultCount": 1, "results": [\(resultsJSON)]}
        """
        return try JSONDecoder().decode(iTunesSearchResponse.self, from: Data(json.utf8))
    }

    @Test("Maps a search result to a display row")
    func mapsSearchResult() throws {
        let response = try searchResponse("""
        {"wrapperType":"track","kind":"podcast","collectionId":1749879483,
         "collectionName":"Comfort Zone","artistName":"Christopher Lawley, Matt Birchler, and Niléane",
         "artworkUrl100":"https://example.com/100.jpg","trackCount":112,
         "primaryGenreName":"Technology","feedUrl":"https://example.com/feed.xml"}
        """)

        let results = iTunesAPIService.searchResults(from: response)
        #expect(results.count == 1)
        #expect(results.first?.podcastId == "1749879483")
        #expect(results.first?.title == "Comfort Zone")
        #expect(results.first?.episodeCount == 112)
        #expect(results.first?.artworkURL == "https://example.com/100.jpg")
        #expect(results.first?.id == "1749879483")
    }

    @Test("Drops results with no usable collection ID")
    func dropsResultsWithoutCollectionId() throws {
        let response = try searchResponse("""
        {"wrapperType":"track","kind":"podcast","collectionName":"No ID Here"}
        """)
        #expect(iTunesAPIService.searchResults(from: response).isEmpty)
    }

    @Test("Falls back to placeholder text for missing fields")
    func toleratesMissingFields() throws {
        let response = try searchResponse("""
        {"collectionId":123456789}
        """)

        let result = try #require(iTunesAPIService.searchResults(from: response).first)
        #expect(result.title == "Unknown Podcast")
        #expect(result.artistName == "")
        #expect(result.episodeCount == 0)
        #expect(result.artworkURL == nil)
    }

    @Test("A blank search term never hits the network")
    func blankSearchReturnsEmpty() async throws {
        #expect(try await iTunesAPIService.shared.searchPodcasts(term: "   ").isEmpty)
    }

    // MARK: - RSSFeedParser

    private let fixtureXML = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" version="2.0">
      <channel>
        <title>Test Show</title>
        <description>A show about testing.</description>
        <itunes:author>Test Author</itunes:author>
        <itunes:image href="https://example.com/show.jpg"/>
        <item>
          <title>Episode Two</title>
          <description><![CDATA[<p>Second episode notes</p>]]></description>
          <guid>ep-2-guid</guid>
          <pubDate>Tue, 14 Jul 2026 10:00:00 +0000</pubDate>
          <enclosure url="https://example.com/ep2.mp3" length="1" type="audio/mpeg"/>
          <itunes:duration>1:02:03</itunes:duration>
        </item>
        <item>
          <title>Episode One</title>
          <description>First episode notes</description>
          <guid>ep-1-guid</guid>
          <pubDate>Tue, 07 Jul 2026 10:00:00 +0000</pubDate>
          <enclosure url="https://example.com/ep1.mp3" length="1" type="audio/mpeg"/>
          <itunes:duration>45:00</itunes:duration>
          <itunes:image href="https://example.com/ep1.jpg"/>
        </item>
      </channel>
    </rss>
    """

    @Test func parsesChannelMetadata() {
        let parser = RSSFeedParser()
        _ = parser.parse(data: Data(fixtureXML.utf8))
        let channel = parser.channel
        #expect(channel.title == "Test Show")
        #expect(channel.description == "A show about testing.")
        #expect(channel.author == "Test Author")
        #expect(channel.imageURL == "https://example.com/show.jpg")
    }

    @Test func parsesEpisodes() {
        let parser = RSSFeedParser()
        let episodes = parser.parse(data: Data(fixtureXML.utf8))
        #expect(episodes.count == 2)
        #expect(episodes[0].title == "Episode Two")
        #expect(episodes[0].description == "<p>Second episode notes</p>")
        #expect(episodes[0].guid == "ep-2-guid")
        #expect(episodes[0].enclosureURL == "https://example.com/ep2.mp3")
        #expect(episodes[0].duration == "1:02:03")
        #expect(episodes[0].imageURL.isEmpty)
        #expect(episodes[1].title == "Episode One")
        #expect(episodes[1].imageURL == "https://example.com/ep1.jpg")
    }

    // MARK: - podcast:chapters

    private func chaptersFixture(_ itemBody: String, prefix: String = "podcast") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss xmlns:\(prefix)="https://podcastindex.org/namespace/1.0" version="2.0">
          <channel>
            <title>Test Show</title>
            <item>
              <title>Episode One</title>
              <enclosure url="https://example.com/ep1.mp3" length="1" type="audio/mpeg"/>
              \(itemBody)
            </item>
          </channel>
        </rss>
        """
    }

    @Test func parsesPodcastChaptersURL() {
        let xml = chaptersFixture(
            #"<podcast:chapters url="https://example.com/ep1-chapters.json" type="application/json+chapters"/>"#
        )
        let episodes = RSSFeedParser().parse(data: Data(xml.utf8))
        #expect(episodes.count == 1)
        #expect(episodes[0].chaptersURL == "https://example.com/ep1-chapters.json")
    }

    /// The namespace prefix is up to the publisher, and parsing is not
    /// namespace-aware, so any prefix has to resolve.
    @Test func parsesPodcastChaptersWithNonStandardPrefix() {
        let xml = chaptersFixture(
            #"<pc:chapters url="https://example.com/ep1-chapters.json" type="application/json+chapters"/>"#,
            prefix: "pc"
        )
        let episodes = RSSFeedParser().parse(data: Data(xml.utf8))
        #expect(episodes[0].chaptersURL == "https://example.com/ep1-chapters.json")
    }

    @Test func ignoresNonJSONChaptersDocument() {
        let xml = chaptersFixture(
            #"<podcast:chapters url="https://example.com/ep1.txt" type="text/plain"/>"#
        )
        let episodes = RSSFeedParser().parse(data: Data(xml.utf8))
        #expect(episodes[0].chaptersURL.isEmpty)
    }

    @Test func chaptersURLDoesNotLeakBetweenItems() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss xmlns:podcast="https://podcastindex.org/namespace/1.0" version="2.0">
          <channel>
            <item>
              <title>Has Chapters</title>
              <podcast:chapters url="https://example.com/ep2-chapters.json" type="application/json+chapters"/>
            </item>
            <item>
              <title>No Chapters</title>
            </item>
          </channel>
        </rss>
        """
        let episodes = RSSFeedParser().parse(data: Data(xml.utf8))
        #expect(episodes.count == 2)
        #expect(episodes[0].chaptersURL == "https://example.com/ep2-chapters.json")
        #expect(episodes[1].chaptersURL.isEmpty)
    }
}
