//
//  SRTDocument.swift
//  ChapterPod
//
//  Created by Matt Birchler on 1/3/26.
//

import SwiftUI
import UniformTypeIdentifiers

/// FileDocument for exporting SRT subtitle files
struct SRTDocument: FileDocument {
    enum ExportFormat {
        case srt
        case vtt

        var contentType: UTType {
            switch self {
            case .srt:
                return UTType(filenameExtension: "srt") ?? .plainText
            case .vtt:
                return UTType(filenameExtension: "vtt") ?? UTType(mimeType: "text/vtt") ?? .plainText
            }
        }

        var fileExtension: String {
            switch self {
            case .srt: return "srt"
            case .vtt: return "vtt"
            }
        }
    }

    static var readableContentTypes: [UTType] {
        [
            UTType(filenameExtension: "srt") ?? .plainText,
            UTType(filenameExtension: "vtt") ?? UTType(mimeType: "text/vtt") ?? .plainText
        ]
    }

    let subtitles: [Subtitle]
    let format: ExportFormat

    init(subtitles: [Subtitle], format: ExportFormat = .srt) {
        self.subtitles = subtitles
        self.format = format
    }

    init(configuration: ReadConfiguration) throws {
        self.subtitles = []
        self.format = .srt
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let content: String
        switch format {
        case .srt:
            content = subtitles.toSRTString()
        case .vtt:
            content = subtitles.toVTTString()
        }
        let data = Data(content.utf8)
        return FileWrapper(regularFileWithContents: data)
    }
}
