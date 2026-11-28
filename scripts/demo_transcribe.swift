// On-device transcription for scripts/make_demo_library.py: SpeechTranscriber
// (the engine the app uses) over an audio file, written as JSON rows of
// start, end and text. Usage: transcribe <audio> <out.json>

import Foundation
import Speech
import AVFoundation
let url = URL(fileURLWithPath: CommandLine.arguments[1])
let out = URL(fileURLWithPath: CommandLine.arguments[2])
let sem = DispatchSemaphore(value: 0)
Task {
    do {
        let t = SpeechTranscriber(locale: Locale(identifier: "en-US"), transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        let a = SpeechAnalyzer(modules: [t])
        let collect = Task { () -> [[String: Any]] in
            var rows: [[String: Any]] = []
            for try await r in t.results where r.isFinal {
                let text = String(r.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                for run in r.text.runs { if let tr = run.audioTimeRange { rows.append(["start": tr.start.seconds, "end": tr.end.seconds, "text": text]); break } }
            }
            return rows
        }
        let f = try AVAudioFile(forReading: url)
        if let last = try await a.analyzeSequence(from: f) { try await a.finalizeAndFinish(through: last) }
        let rows = try await collect.value
        try JSONSerialization.data(withJSONObject: rows, options: [.prettyPrinted]).write(to: out)
        print("segments: \(rows.count)")
    } catch { print("ERROR \(error)") }
    sem.signal()
}
sem.wait()
