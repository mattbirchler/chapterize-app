//
//  JSONChapterService.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/1/26.
//

import Foundation

// MARK: - Podcasting 2.0 JSON Models

struct ChaptersFile: Codable {
    let version: String?
    let chapters: [JSONChapter]
    let author: String?
    let title: String?
    let podcastName: String?
}

struct JSONChapter: Codable {
    let startTime: TimeInterval
    let title: String?
    let img: String?
    let url: String?
    let toc: Bool?
    let endTime: TimeInterval?
}

// MARK: - Service

enum JSONChapterService {
    enum ImportError: LocalizedError {
        case invalidJSON
        case downloadFailed(URL)

        var errorDescription: String? {
            switch self {
            case .invalidJSON:
                return "The file does not contain valid chapter JSON"
            case .downloadFailed(let url):
                return "Failed to download image from \(url)"
            }
        }
    }

    static func parseChapters(from url: URL) async throws -> [Chapter] {
        let data = try Data(contentsOf: url)

        let chaptersFile: ChaptersFile
        do {
            chaptersFile = try JSONDecoder().decode(ChaptersFile.self, from: data)
        } catch {
            throw ImportError.invalidJSON
        }

        var chapters: [Chapter] = []

        for jsonChapter in chaptersFile.chapters {
            // Skip chapters marked as not in TOC
            if jsonChapter.toc == false { continue }

            var imageData: Data?

            // Download chapter image if URL provided
            if let imgURLString = jsonChapter.img,
               let imgURL = URL(string: imgURLString) {
                imageData = try? await downloadImage(from: imgURL)
            }

            let chapter = Chapter(
                startTime: jsonChapter.startTime,
                title: jsonChapter.title ?? "Untitled",
                imageData: imageData,
                linkURL: jsonChapter.url.flatMap { URL(string: $0) }
            )

            chapters.append(chapter)
        }

        return chapters.sortedByStartTime()
    }

    private static func downloadImage(from url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)

        guard let httpResponse = response as? HTTPURLResponse,
              httpResponse.statusCode == 200
        else {
            throw ImportError.downloadFailed(url)
        }

        return data
    }
}
