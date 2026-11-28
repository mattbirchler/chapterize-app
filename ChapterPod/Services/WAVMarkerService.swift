//
//  WAVMarkerService.swift
//  ChapterPod
//
//  Created by Claude on 1/21/26.
//

import Foundation

/// Service for reading markers from WAV files (e.g., Logic Pro or other DAW exports)
class WAVMarkerService {

    struct WAVCuePoint {
        let id: UInt32
        let sampleOffset: UInt32
        var name: String?
    }

    /// Read markers from a WAV file
    /// - Parameter url: URL to the WAV file
    /// - Returns: Array of chapters converted from WAV markers, or empty array if none found
    static func readMarkers(from url: URL) -> [Chapter] {
        guard let data = try? Data(contentsOf: url) else {
            print("⚠️ [WAVMarker] Could not read file data")
            return []
        }

        // Verify this is a WAV file (starts with "RIFF" and contains "WAVE")
        guard data.count >= 12 else {
            print("⚠️ [WAVMarker] File too small to be WAV")
            return []
        }

        let riffID = String(data: data[0..<4], encoding: .ascii)
        let waveID = String(data: data[8..<12], encoding: .ascii)

        guard riffID == "RIFF", waveID == "WAVE" else {
            print("⚠️ [WAVMarker] Not a valid WAV file (RIFF=\(riffID ?? "nil"), type=\(waveID ?? "nil"))")
            return []
        }

        // Parse chunks to find fmt (for sample rate) and cue (for markers)
        var sampleRate: Double = 44100  // Default fallback
        var cuePoints: [UInt32: WAVCuePoint] = [:]  // Keyed by cue point ID

        var offset = 12  // Start after RIFF header

        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<offset+4], encoding: .ascii) ?? ""
            let chunkSize = data.readUInt32LE(at: offset + 4)

            let chunkDataStart = offset + 8
            let chunkDataEnd = chunkDataStart + Int(chunkSize)

            guard chunkDataEnd <= data.count else {
                print("⚠️ [WAVMarker] Chunk extends beyond file bounds")
                break
            }

            switch chunkID {
            case "fmt ":
                // Format chunk contains sample rate
                if chunkSize >= 8 {
                    sampleRate = Double(data.readUInt32LE(at: chunkDataStart + 4))
                    print("📖 [WAVMarker] Found sample rate: \(sampleRate)")
                }

            case "cue ":
                // Cue chunk contains marker positions
                if chunkSize >= 4 {
                    let numCuePoints = data.readUInt32LE(at: chunkDataStart)
                    print("📖 [WAVMarker] Found cue chunk with \(numCuePoints) cue points")

                    var cueOffset = chunkDataStart + 4

                    for _ in 0..<numCuePoints {
                        // Each cue point is 24 bytes
                        guard cueOffset + 24 <= chunkDataEnd else { break }

                        let cueID = data.readUInt32LE(at: cueOffset)
                        // dwPosition at offset+4 (play order position, often same as sample offset)
                        // fccChunk at offset+8 (usually "data")
                        // dwChunkStart at offset+12
                        // dwBlockStart at offset+16
                        let sampleOffset = data.readUInt32LE(at: cueOffset + 20)  // dwSampleOffset

                        cuePoints[cueID] = WAVCuePoint(id: cueID, sampleOffset: sampleOffset, name: nil)
                        cueOffset += 24
                    }
                }

            case "LIST":
                // LIST chunk may contain labels for cue points
                if chunkSize >= 4 {
                    let listType = String(data: data[chunkDataStart..<chunkDataStart+4], encoding: .ascii)

                    if listType == "adtl" {
                        // Associated data list - contains labels
                        var listOffset = chunkDataStart + 4

                        while listOffset + 8 <= chunkDataEnd {
                            let subChunkID = String(data: data[listOffset..<listOffset+4], encoding: .ascii) ?? ""
                            let subChunkSize = data.readUInt32LE(at: listOffset + 4)
                            let subChunkDataStart = listOffset + 8
                            let subChunkDataEnd = subChunkDataStart + Int(subChunkSize)

                            guard subChunkDataEnd <= chunkDataEnd else { break }

                            if subChunkID == "labl" && subChunkSize >= 4 {
                                // Label sub-chunk
                                let cueID = data.readUInt32LE(at: subChunkDataStart)
                                let labelStart = subChunkDataStart + 4
                                let labelLength = Int(subChunkSize) - 4

                                if labelLength > 0 {
                                    // Read null-terminated string
                                    var labelData = data[labelStart..<(labelStart + labelLength)]
                                    // Remove null terminator if present
                                    if let nullIndex = labelData.firstIndex(of: 0) {
                                        labelData = data[labelStart..<nullIndex]
                                    }

                                    let label = String(data: labelData, encoding: .utf8)
                                        ?? String(data: labelData, encoding: .isoLatin1)

                                    if var cuePoint = cuePoints[cueID], let label = label, !label.isEmpty {
                                        cuePoint.name = label
                                        cuePoints[cueID] = cuePoint
                                    }
                                }
                            }

                            // Move to next sub-chunk (padded to even byte boundary)
                            listOffset = subChunkDataEnd + (Int(subChunkSize) % 2)
                        }
                    }
                }

            default:
                break
            }

            // Move to next chunk (chunks are padded to even byte boundaries)
            offset = chunkDataEnd + (Int(chunkSize) % 2)
        }

        guard !cuePoints.isEmpty else {
            print("📖 [WAVMarker] No cue points found in file")
            return []
        }

        // Convert cue points to chapters
        let chapters = cuePoints.values
            .sorted { $0.sampleOffset < $1.sampleOffset }
            .map { cuePoint in
                let startTime = Double(cuePoint.sampleOffset) / sampleRate
                let title = cuePoint.name ?? "Marker \(cuePoint.id)"
                return Chapter(startTime: startTime, title: title)
            }

        print("📖 [WAVMarker] Converted \(chapters.count) cue points to chapters")
        return chapters
    }
}

// MARK: - Data Extensions for Little-Endian Reading

private extension Data {

    /// Read a little-endian UInt32 at the specified offset
    func readUInt32LE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
            | UInt32(self[offset + 1]) << 8
            | UInt32(self[offset + 2]) << 16
            | UInt32(self[offset + 3]) << 24
    }
}
