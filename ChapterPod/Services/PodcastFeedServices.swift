//
//  PodcastFeedServices.swift
//  ChapterPod
//
//  iTunes Search/Lookup + RSS feed fetching for Shows. Ported from the
//  Podcast Dashboard project (iTunesAPIService.swift).
//

import Foundation
import os

enum iTunesAPIError: LocalizedError {
    case invalidURL
    case invalidPodcastURL
    case networkError(Error)
    case decodingError(Error)
    case noResults
    case podcastNotFound

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "The provided URL is invalid."
        case .invalidPodcastURL:
            return "Could not extract podcast ID from the URL. Please ensure it's a valid Apple Podcasts URL."
        case .networkError(let error):
            return "Network error: \(error.localizedDescription)"
        case .decodingError(let error):
            return "Failed to parse response: \(error.localizedDescription)"
        case .noResults:
            return "No podcast found for this URL."
        case .podcastNotFound:
            return "The podcast could not be found."
        }
    }
}

struct iTunesSearchResponse: Codable {
    let resultCount: Int
    let results: [iTunesResult]
}

struct iTunesResult: Codable {
    let wrapperType: String?
    let kind: String?
    let collectionId: Int?
    let trackId: Int?
    let artistName: String?
    let collectionName: String?
    let trackName: String?
    let collectionViewUrl: String?
    let feedUrl: String?
    let artworkUrl600: String?
    let artworkUrl100: String?
    let releaseDate: String?
    let trackCount: Int?
    let primaryGenreName: String?
    let description: String?
    let shortDescription: String?
    let episodeUrl: String?
    let trackTimeMillis: Int?
    let episodeGuid: String?

    var isCollection: Bool {
        wrapperType == "track" && kind == "podcast"
    }

    var isEpisode: Bool {
        wrapperType == "podcastEpisode"
    }
}

actor iTunesAPIService {
    static let shared = iTunesAPIService()

    private let baseURL = "https://itunes.apple.com"
    private let session: URLSession
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ChapterPod", category: "iTunesAPI")

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    /// Pulls the collection ID out of an Apple Podcasts URL or a bare numeric
    /// ID. Returns nil when the input is neither, which is how the Add Show
    /// sheet decides whether the user pasted a link or typed a search term.
    nonisolated static func podcastId(from urlString: String) -> String? {
        let patterns = [
            #"/id(\d+)"#,
            #"id=(\d+)"#,
            #"/(\d{9,})"#
        ]

        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: urlString, range: NSRange(urlString.startIndex..., in: urlString)),
               let range = Range(match.range(at: 1), in: urlString) {
                return String(urlString[range])
            }
        }

        if let _ = Int(urlString), urlString.count >= 9 {
            return urlString
        }

        return nil
    }

    func extractPodcastId(from urlString: String) throws -> String {
        guard let id = Self.podcastId(from: urlString) else {
            throw iTunesAPIError.invalidPodcastURL
        }
        return id
    }

    /// Searches the public iTunes Search API by show title. No key required.
    /// Returns an empty array for a blank term rather than hitting the network.
    func searchPodcasts(term: String, limit: Int = 25) async throws -> [PodcastSearchResult] {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        guard var components = URLComponents(string: "\(baseURL)/search") else {
            throw iTunesAPIError.invalidURL
        }
        components.queryItems = [
            URLQueryItem(name: "media", value: "podcast"),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "term", value: trimmed),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        guard let url = components.url else { throw iTunesAPIError.invalidURL }

        let (data, _) = try await performRequest(url: url)
        let response = try decodeResponse(data)
        return Self.searchResults(from: response)
    }

    /// Maps a raw search response to display rows, dropping anything with no
    /// usable collection ID. Pure, so it is unit tested against a fixture.
    nonisolated static func searchResults(from response: iTunesSearchResponse) -> [PodcastSearchResult] {
        response.results.compactMap { result in
            guard let collectionId = result.collectionId, collectionId > 0 else { return nil }
            return PodcastSearchResult(
                podcastId: String(collectionId),
                title: result.collectionName ?? result.trackName ?? "Unknown Podcast",
                artistName: result.artistName ?? "",
                artworkURL: result.artworkUrl100 ?? result.artworkUrl600,
                episodeCount: result.trackCount ?? 0,
                genre: result.primaryGenreName
            )
        }
    }

    func fetchPodcast(from urlString: String, limit: Int = 50) async throws -> (podcast: PodcastData, episodes: [EpisodeData]) {
        let podcastId = try extractPodcastId(from: urlString)
        return try await fetchPodcastById(podcastId, limit: limit)
    }

    func fetchPodcastById(_ podcastId: String, limit: Int = 50) async throws -> (podcast: PodcastData, episodes: [EpisodeData]) {
        guard var components = URLComponents(string: "\(baseURL)/lookup") else {
            logger.error("Failed to create URL components for /lookup")
            throw iTunesAPIError.invalidURL
        }

        components.queryItems = [
            URLQueryItem(name: "id", value: podcastId),
            URLQueryItem(name: "entity", value: "podcastEpisode"),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000)))
        ]

        guard let url = components.url else {
            logger.error("Failed to build URL from components: \(components.description)")
            throw iTunesAPIError.invalidURL
        }

        let (data, _) = try await performRequest(url: url)
        let response = try decodeResponse(data)

        guard response.resultCount > 0 else {
            logger.warning("No results returned for podcast ID \(podcastId)")
            throw iTunesAPIError.noResults
        }

        guard let podcastResult = response.results.first(where: { $0.isCollection }) else {
            logger.warning("No collection found in \(response.resultCount) results for podcast ID \(podcastId)")
            throw iTunesAPIError.podcastNotFound
        }

        let podcast = PodcastData(
            podcastId: String(podcastResult.collectionId ?? 0),
            title: podcastResult.collectionName ?? "Unknown Podcast",
            artistName: podcastResult.artistName ?? "",
            feedURL: podcastResult.feedUrl ?? "",
            artworkURL: podcastResult.artworkUrl600 ?? podcastResult.artworkUrl100,
            podcastDescription: nil,
            genre: podcastResult.primaryGenreName,
            trackCount: podcastResult.trackCount ?? 0,
            releaseDate: parseDate(podcastResult.releaseDate),
            applePodcastsURL: podcastResult.collectionViewUrl
        )

        let episodes = response.results
            .filter { $0.isEpisode }
            .map { result in
                EpisodeData(
                    trackId: result.trackId ?? 0,
                    trackName: result.trackName ?? "Unknown Episode",
                    episodeDescription: result.description ?? result.shortDescription,
                    releaseDate: parseDate(result.releaseDate),
                    episodeURL: result.episodeUrl,
                    artworkURL: result.artworkUrl600 ?? result.artworkUrl100,
                    duration: result.trackTimeMillis,
                    episodeNumber: nil,
                    guid: result.episodeGuid
                )
            }

        return (podcast, episodes)
    }

    private func performRequest(url: URL) async throws -> (Data, URLResponse) {
        logger.info("Request: GET \(url.absoluteString)")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("no-cache, no-store, must-revalidate", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        do {
            let (data, response) = try await session.data(for: request)
            if let httpResponse = response as? HTTPURLResponse {
                logger.info("Response: \(httpResponse.statusCode) for \(url.absoluteString) (\(data.count) bytes)")
            }
            return (data, response)
        } catch {
            logger.error("Network error for \(url.absoluteString): \(error.localizedDescription)")
            throw iTunesAPIError.networkError(error)
        }
    }

    private func decodeResponse(_ data: Data) throws -> iTunesSearchResponse {
        let decoder = JSONDecoder()
        do {
            let response = try decoder.decode(iTunesSearchResponse.self, from: data)
            logger.info("Decoded response: \(response.resultCount) results")
            return response
        } catch {
            let body = String(data: data, encoding: .utf8) ?? "(non-UTF8 body)"
            logger.error("Decoding error: \(error.localizedDescription)\nResponse body: \(body)")
            throw iTunesAPIError.decodingError(error)
        }
    }

    private func parseDate(_ dateString: String?) -> Date? {
        guard let dateString = dateString else { return nil }

        let formatters = [
            ISO8601DateFormatter(),
        ]

        for formatter in formatters {
            if let date = formatter.date(from: dateString) {
                return date
            }
        }

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssZ"
        return dateFormatter.date(from: dateString)
    }
}

/// One row in the Add Show search results. Deliberately thin: selecting a
/// result runs the existing lookup pipeline by ID, so this only carries what
/// the row displays.
struct PodcastSearchResult: Identifiable, Equatable, Sendable {
    var id: String { podcastId }
    let podcastId: String
    let title: String
    let artistName: String
    let artworkURL: String?
    let episodeCount: Int
    let genre: String?
}

struct PodcastData {
    let podcastId: String
    let title: String
    let artistName: String
    let feedURL: String
    let artworkURL: String?
    let podcastDescription: String?
    let genre: String?
    let trackCount: Int
    let releaseDate: Date?
    let applePodcastsURL: String?
}

struct EpisodeData {
    let trackId: Int
    let trackName: String
    let episodeDescription: String?
    var rssDescription: String?
    let releaseDate: Date?
    let episodeURL: String?
    let artworkURL: String?
    let duration: Int?
    let episodeNumber: Int?
    var guid: String?
}

// MARK: - RSS Feed Parser

nonisolated class RSSFeedParser: NSObject, XMLParserDelegate {
    private var episodes: [RSSEpisode] = []
    private var currentElement = ""
    private var currentTitle = ""
    private var currentDescription = ""
    private var currentGuid = ""
    private var currentPubDate = ""
    private var currentEnclosureURL = ""
    private var currentDuration = ""
    private var currentImageURL = ""
    private var currentChaptersURL = ""
    private var isInItem = false
    private var cdataBuffer = ""

    // Channel-level metadata (captured before/outside <item>), for adding a show
    // directly from an RSS feed with no iTunes lookup.
    private var channelTitle = ""
    private var channelDescription = ""
    private var channelAuthor = ""
    private var channelImageURL = ""

    struct RSSEpisode {
        let title: String
        let description: String
        let guid: String
        let pubDate: String
        let enclosureURL: String
        let duration: String
        let imageURL: String
        /// Podcasting 2.0 `<podcast:chapters url="...">` JSON location, if the
        /// feed publishes one. Empty when absent.
        var chaptersURL: String = ""
    }

    struct Channel {
        let title: String
        let description: String
        let author: String
        let imageURL: String
    }

    var channel: Channel {
        Channel(title: channelTitle, description: channelDescription, author: channelAuthor, imageURL: channelImageURL)
    }

    func parse(data: Data) -> [RSSEpisode] {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
        return episodes
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String : String] = [:]) {
        currentElement = elementName
        if elementName == "item" {
            isInItem = true
            currentTitle = ""
            currentDescription = ""
            currentGuid = ""
            currentPubDate = ""
            currentEnclosureURL = ""
            currentDuration = ""
            currentImageURL = ""
            currentChaptersURL = ""
        }
        if isInItem && elementName == "enclosure" {
            currentEnclosureURL = attributeDict["url"] ?? ""
        }
        // Podcasting 2.0 chapters. Parsing is not namespace-aware, so the
        // element arrives as a qualified name and the prefix is whatever the
        // feed declared for the podcast namespace (usually "podcast").
        if isInItem, elementName == "chapters" || elementName.hasSuffix(":chapters") {
            // The spec only defines a JSON chapters document; skip anything
            // else rather than fetching something we cannot parse.
            let type = attributeDict["type"] ?? "application/json+chapters"
            if type.localizedCaseInsensitiveContains("json"),
               let href = attributeDict["url"], !href.isEmpty {
                currentChaptersURL = href
            }
        }
        if isInItem && elementName == "itunes:image" {
            if let href = attributeDict["href"], !href.isEmpty {
                currentImageURL = href
            }
        }
        if !isInItem && elementName == "itunes:image" {
            if let href = attributeDict["href"], !href.isEmpty, channelImageURL.isEmpty {
                channelImageURL = href
            }
        }
        cdataBuffer = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        cdataBuffer += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let cdataString = String(data: CDATABlock, encoding: .utf8) {
            cdataBuffer += cdataString
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if isInItem {
            let trimmedContent = cdataBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "title":
                if currentTitle.isEmpty {
                    currentTitle = trimmedContent
                }
            case "description":
                currentDescription = trimmedContent
            case "guid":
                currentGuid = trimmedContent
            case "pubDate":
                currentPubDate = trimmedContent
            case "itunes:duration":
                currentDuration = trimmedContent
            case "item":
                let episode = RSSEpisode(
                    title: currentTitle,
                    description: currentDescription,
                    guid: currentGuid,
                    pubDate: currentPubDate,
                    enclosureURL: currentEnclosureURL,
                    duration: currentDuration,
                    imageURL: currentImageURL,
                    chaptersURL: currentChaptersURL
                )
                episodes.append(episode)
                isInItem = false
            default:
                break
            }
        } else {
            // Channel-level metadata (first occurrence wins, before <item>s).
            let trimmed = cdataBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            switch elementName {
            case "title": if channelTitle.isEmpty { channelTitle = trimmed }
            case "description": if channelDescription.isEmpty { channelDescription = trimmed }
            case "itunes:author": if channelAuthor.isEmpty { channelAuthor = trimmed }
            default: break
            }
        }
        cdataBuffer = ""
    }
}

actor RSSService {
    static let shared = RSSService()

    private let session: URLSession
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "ChapterPod", category: "RSSService")

    private init() {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 60
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        self.session = URLSession(configuration: config)
    }

    func fetchRSSEpisodes(feedURL: String) async throws -> [RSSFeedParser.RSSEpisode] {
        guard let data = try await fetchData(feedURL: feedURL) else { return [] }
        return RSSFeedParser().parse(data: data)
    }

    /// Fetch and parse a feed's channel metadata + episodes, for adding a show
    /// directly from an RSS URL. Throws on an unreachable/invalid feed.
    func fetchFeed(feedURL: String) async throws -> (channel: RSSFeedParser.Channel, episodes: [RSSFeedParser.RSSEpisode]) {
        guard let data = try await fetchData(feedURL: feedURL) else {
            throw iTunesAPIError.invalidURL
        }
        let parser = RSSFeedParser()
        let episodes = parser.parse(data: data)
        return (parser.channel, episodes)
    }

    private func fetchData(feedURL: String) async throws -> Data? {
        guard var components = URLComponents(string: feedURL) else {
            logger.warning("Invalid RSS feed URL: \(feedURL)")
            return nil
        }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "_", value: String(Int(Date().timeIntervalSince1970 * 1000))))
        components.queryItems = items
        guard let url = components.url else {
            logger.warning("Failed to build RSS URL from components: \(feedURL)")
            return nil
        }

        logger.info("Request: GET \(url.absoluteString)")
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData)
        request.setValue("no-cache, no-store, must-revalidate", forHTTPHeaderField: "Cache-Control")
        request.setValue("no-cache", forHTTPHeaderField: "Pragma")
        let (data, response) = try await session.data(for: request)
        if let httpResponse = response as? HTTPURLResponse {
            logger.info("Response: \(httpResponse.statusCode) for \(url.absoluteString) (\(data.count) bytes)")
        }
        return data
    }
}
