//
//  BirchcastTransfer.swift
//  ChapterPod
//
//  Sends a file's bytes to the presigned storage URLs a Birchcast upload
//  slot hands out. On iOS this is a background URLSession, so an upload the
//  system has been given keeps going while the phone is locked or the app is
//  suspended; the confirm call happens when the app is next running.
//
//  A file over 100 MB arrives as a multipart slot. Every part is written to
//  its own temp file and handed to the session up front, because a
//  background session can only upload from a file, and a part that waited
//  for the one before it would stall the moment the app was suspended.
//

import Foundation

nonisolated final class BirchcastTransfer: NSObject, URLSessionTaskDelegate, @unchecked Sendable {

    /// The app's one transfer session.
    static let shared: BirchcastTransfer = {
        #if os(iOS)
        let config = URLSessionConfiguration.background(withIdentifier: "birchtree.ChapterPod.birchcast-upload")
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = false
        #else
        let config = URLSessionConfiguration.ephemeral
        #endif
        config.timeoutIntervalForResource = 60 * 60
        return BirchcastTransfer(configuration: config)
    }()

    private struct Pending {
        var continuation: CheckedContinuation<HTTPURLResponse, Error>
        var progress: (@Sendable (Int64) -> Void)?
    }

    private let lock = NSLock()
    private var pending: [Int: Pending] = [:]
    private var session: URLSession!

    init(configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        // A background session outlives the process. Anything it still holds
        // from an earlier launch has nobody waiting for it: the send it
        // belonged to is gone, and sending again starts a fresh upload.
        session.getAllTasks { [weak self] tasks in
            guard let self else { return }
            self.lock.lock()
            let waitedFor = Set(self.pending.keys)
            self.lock.unlock()
            for task in tasks where !waitedFor.contains(task.taskIdentifier) { task.cancel() }
        }
    }

    /// Sends the file to a slot. Returns the parts' ETags for a multipart
    /// slot (the server needs them to assemble the file) and nothing for a
    /// single PUT.
    func send(
        _ file: URL,
        bytes: Int64,
        to slot: BirchcastUploadSlot,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws -> [(number: Int, etag: String)] {
        guard slot.multipart else {
            guard let text = slot.url, let url = URL(string: text) else { throw Self.badSlot }
            _ = try await put(file: file, to: url, headers: slot.headers ?? [:], progress: progress)
            return []
        }
        guard let parts = slot.parts, !parts.isEmpty, let partSize = slot.partSize, partSize > 0 else {
            throw Self.badSlot
        }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("birchcast-parts-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = try await Self.split(file, bytes: bytes, partSize: partSize, count: parts.count, into: folder)

        let sent = PartProgress(count: parts.count, report: progress)
        return try await withThrowingTaskGroup(of: (number: Int, etag: String).self) { group in
            for (index, part) in parts.enumerated() {
                guard let url = URL(string: part.url) else { throw Self.badSlot }
                group.addTask {
                    let response = try await self.put(file: files[index], to: url, headers: [:]) { bytes in
                        sent.update(part: index, bytes: bytes)
                    }
                    guard let etag = response.value(forHTTPHeaderField: "ETag"), !etag.isEmpty else {
                        throw BirchcastError(code: "upload_failed",
                                             message: "Storage accepted part \(part.partNumber) but sent no receipt for it.",
                                             hint: "Try sending again.")
                    }
                    return (part.partNumber, etag)
                }
            }
            var done: [(number: Int, etag: String)] = []
            for try await part in group { done.append(part) }
            return done.sorted { $0.number < $1.number }
        }
    }

    /// The byte range each part of a multipart upload covers.
    static func partRanges(bytes: Int64, partSize: Int64, count: Int) -> [Range<Int64>] {
        (0..<count).compactMap { index in
            let start = Int64(index) * partSize
            let end = min(start + partSize, bytes)
            return start < end ? start..<end : nil
        }
    }

    @concurrent
    private static func split(_ file: URL, bytes: Int64, partSize: Int64, count: Int,
                              into folder: URL) async throws -> [URL] {
        let ranges = partRanges(bytes: bytes, partSize: partSize, count: count)
        guard ranges.count == count else { throw badSlot }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var urls: [URL] = []
        for (index, range) in ranges.enumerated() {
            try Task.checkCancellation()
            try handle.seek(toOffset: UInt64(range.lowerBound))
            let data = try handle.read(upToCount: Int(range.upperBound - range.lowerBound)) ?? Data()
            guard data.count == Int(range.upperBound - range.lowerBound) else { throw badSlot }
            let url = folder.appendingPathComponent("part-\(index + 1)")
            try data.write(to: url)
            urls.append(url)
        }
        return urls
    }

    private static let badSlot = BirchcastError(
        code: "bad_slot",
        message: "Birchcast's upload instructions didn't match the file.",
        hint: "Try sending again."
    )

    // MARK: - One PUT

    func put(file: URL, to url: URL, headers: [String: String],
             progress: (@Sendable (Int64) -> Void)?) async throws -> HTTPURLResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        let task = session.uploadTask(with: request, fromFile: file)
        let response = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<HTTPURLResponse, Error>) in
                lock.lock()
                pending[task.taskIdentifier] = Pending(continuation: continuation, progress: progress)
                lock.unlock()
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        guard (200..<300).contains(response.statusCode) else {
            throw BirchcastError(code: "upload_failed",
                                 message: "The upload to storage failed (status \(response.statusCode)).",
                                 hint: "The upload link may have expired. Try sending again.",
                                 status: response.statusCode)
        }
        return response
    }

    // MARK: - URLSessionTaskDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock()
        let progress = pending[task.taskIdentifier]?.progress
        lock.unlock()
        progress?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let entry = pending.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
        guard let entry else { return }
        if let error = error as? URLError, error.code == .cancelled {
            entry.continuation.resume(throwing: CancellationError())
        } else if let error {
            entry.continuation.resume(throwing: BirchcastError(
                code: "network",
                message: "The upload stopped: \(error.localizedDescription)",
                hint: "Check your connection and send again."
            ))
        } else if let response = task.response as? HTTPURLResponse {
            entry.continuation.resume(returning: response)
        } else {
            entry.continuation.resume(throwing: BirchcastError(
                code: "upload_failed", message: "The upload ended without an answer from storage.",
                hint: "Try sending again."
            ))
        }
    }
}

/// Adds up what each part of a multipart upload has sent.
private nonisolated final class PartProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var sent: [Int64]
    private let report: @Sendable (Int64) -> Void

    init(count: Int, report: @escaping @Sendable (Int64) -> Void) {
        sent = Array(repeating: 0, count: count)
        self.report = report
    }

    func update(part: Int, bytes: Int64) {
        lock.lock()
        sent[part] = bytes
        let total = sent.reduce(0, +)
        lock.unlock()
        report(total)
    }
}
