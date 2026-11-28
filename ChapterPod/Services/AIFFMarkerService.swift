//
//  AIFFMarkerService.swift
//  ChapterPod
//
//  Created by Claude on 1/19/26.
//

import Foundation

/// Service for reading markers from AIFF files (e.g., Logic Pro exports)
class AIFFMarkerService {

    struct AIFFMarker {
        let id: UInt16
        let position: UInt32  // Position in sample frames
        let name: String
    }

    /// Read markers from an AIFF file
    /// - Parameter url: URL to the AIFF file
    /// - Returns: Array of chapters converted from AIFF markers, or empty array if none found
    static func readMarkers(from url: URL) -> [Chapter] {
        guard let data = try? Data(contentsOf: url) else {
            print("⚠️ [AIFFMarker] Could not read file data")
            return []
        }

        // Verify this is an AIFF file (starts with "FORM" and contains "AIFF" or "AIFC")
        guard data.count >= 12 else {
            print("⚠️ [AIFFMarker] File too small to be AIFF")
            return []
        }

        let formID = String(data: data[0..<4], encoding: .ascii)
        let formType = String(data: data[8..<12], encoding: .ascii)

        guard formID == "FORM", (formType == "AIFF" || formType == "AIFC") else {
            print("⚠️ [AIFFMarker] Not a valid AIFF file (FORM=\(formID ?? "nil"), type=\(formType ?? "nil"))")
            return []
        }

        // Parse chunks to find COMM (for sample rate) and MARK (for markers)
        var sampleRate: Double = 44100  // Default fallback
        var markers: [AIFFMarker] = []

        var offset = 12  // Start after FORM header

        while offset + 8 <= data.count {
            let chunkID = String(data: data[offset..<offset+4], encoding: .ascii) ?? ""
            let chunkSize = data.readUInt32BE(at: offset + 4)

            let chunkDataStart = offset + 8
            let chunkDataEnd = chunkDataStart + Int(chunkSize)

            guard chunkDataEnd <= data.count else {
                print("⚠️ [AIFFMarker] Chunk extends beyond file bounds")
                break
            }

            switch chunkID {
            case "COMM":
                // Common chunk contains sample rate
                if chunkSize >= 18 {
                    sampleRate = data.readExtended80(at: chunkDataStart + 8)
                    print("📖 [AIFFMarker] Found sample rate: \(sampleRate)")
                }

            case "MARK":
                // Marker chunk
                if chunkSize >= 2 {
                    let numMarkers = data.readUInt16BE(at: chunkDataStart)
                    print("📖 [AIFFMarker] Found MARK chunk with \(numMarkers) markers")

                    var markerOffset = chunkDataStart + 2

                    for _ in 0..<numMarkers {
                        guard markerOffset + 6 <= chunkDataEnd else { break }

                        let markerID = data.readUInt16BE(at: markerOffset)
                        let position = data.readUInt32BE(at: markerOffset + 2)

                        // Read Pascal string (first byte is length)
                        let nameLength = Int(data[markerOffset + 6])
                        let nameStart = markerOffset + 7
                        let nameEnd = min(nameStart + nameLength, chunkDataEnd)

                        let name: String
                        if nameEnd > nameStart {
                            name = String(data: data[nameStart..<nameEnd], encoding: .utf8)
                                ?? String(data: data[nameStart..<nameEnd], encoding: .isoLatin1)
                                ?? "Marker \(markerID)"
                        } else {
                            name = "Marker \(markerID)"
                        }

                        markers.append(AIFFMarker(id: markerID, position: position, name: name))

                        // Move to next marker (account for Pascal string padding)
                        // Pascal strings are padded to even length
                        let stringSize = 1 + nameLength + (nameLength % 2 == 0 ? 1 : 0)
                        markerOffset += 6 + stringSize
                    }
                }

            default:
                break
            }

            // Move to next chunk (chunks are padded to even byte boundaries)
            offset = chunkDataEnd + (Int(chunkSize) % 2)
        }

        guard !markers.isEmpty else {
            print("📖 [AIFFMarker] No markers found in file")
            return []
        }

        // Convert markers to chapters
        let chapters = markers
            .sorted { $0.position < $1.position }
            .map { marker in
                let startTime = Double(marker.position) / sampleRate
                return Chapter(startTime: startTime, title: marker.name)
            }

        print("📖 [AIFFMarker] Converted \(chapters.count) markers to chapters")
        return chapters
    }
}

// MARK: - Data Extensions for Big-Endian Reading

private extension Data {

    /// Read a big-endian UInt16 at the specified offset
    func readUInt16BE(at offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) << 8 | UInt16(self[offset + 1])
    }

    /// Read a big-endian UInt32 at the specified offset
    func readUInt32BE(at offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset]) << 24
            | UInt32(self[offset + 1]) << 16
            | UInt32(self[offset + 2]) << 8
            | UInt32(self[offset + 3])
    }

    /// Read an 80-bit extended precision float (used for AIFF sample rate)
    /// This is a simplified implementation that handles common sample rates
    func readExtended80(at offset: Int) -> Double {
        guard offset + 10 <= count else { return 44100 }

        // 80-bit extended format:
        // 1 bit sign, 15 bits exponent, 64 bits mantissa (with explicit integer bit)
        let exponentBits = readUInt16BE(at: offset)
        let sign = (exponentBits & 0x8000) != 0 ? -1.0 : 1.0
        let exponent = Int(exponentBits & 0x7FFF) - 16383

        // Read the 64-bit mantissa (big-endian)
        let mantissaHigh = readUInt32BE(at: offset + 2)
        let mantissaLow = readUInt32BE(at: offset + 6)
        let mantissa = (Double(mantissaHigh) * 4294967296.0) + Double(mantissaLow)

        // The mantissa has an explicit integer bit, so we divide by 2^63
        let normalized = mantissa / 9223372036854775808.0  // 2^63

        return sign * normalized * pow(2.0, Double(exponent))
    }
}
