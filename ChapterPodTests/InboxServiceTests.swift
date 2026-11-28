#if os(macOS)
import XCTest
@testable import Chapterize

@MainActor
final class InboxServiceTests: XCTestCase {
    private var root: URL!
    private var service: InboxService!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("inbox-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("Inbox"), withIntermediateDirectories: true)
        service = InboxService(rootURL: root)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func manifestJSON(audio: String = "ep.mp3", subtitle: String? = nil,
                              showName: String? = nil,
                              createdAt: String = "2026-07-17T10:00:00Z") -> String {
        let subtitleField = subtitle.map { "\"\($0)\"" } ?? "null"
        // Only emit the showName key when provided, so the default call still
        // produces a pre-showName manifest (backward-compat coverage).
        let showField = showName.map { ",\"showName\":\"\($0)\"" } ?? ""
        return """
        {"schemaVersion":1,"audioFilename":"\(audio)","subtitleFilename":\(subtitleField),
        "sourcePath":"/tmp/\(audio)","cliVersion":"1.0.0","createdAt":"\(createdAt)"\(showField)}
        """
    }

    @discardableResult
    private func makeDrop(named name: String = UUID().uuidString,
                          files: [String],
                          manifest: String?) throws -> URL {
        let folder = root.appendingPathComponent("Inbox/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files {
            try Data("x".utf8).write(to: folder.appendingPathComponent(file))
        }
        if let manifest {
            try Data(manifest.utf8).write(to: folder.appendingPathComponent("manifest.json"))
        }
        return folder
    }

    func testCollectsCompleteDrop() throws {
        let folder = try makeDrop(files: ["ep.mp3", "ep.srt"],
                                  manifest: manifestJSON(subtitle: "ep.srt"))
        let drops = service.collectDrops()
        XCTAssertEqual(drops.count, 1)
        XCTAssertEqual(drops[0].folderURL.lastPathComponent, folder.lastPathComponent)
        XCTAssertEqual(drops[0].audioURL.lastPathComponent, "ep.mp3")
        XCTAssertEqual(drops[0].subtitleURL?.lastPathComponent, "ep.srt")
    }

    func testDecodesShowNameFromManifest() throws {
        try makeDrop(files: ["ep.mp3"], manifest: manifestJSON(showName: "Cortex"))
        let drops = service.collectDrops()
        XCTAssertEqual(drops.count, 1)
        XCTAssertEqual(drops[0].manifest.showName, "Cortex")
    }

    func testManifestWithoutShowNameDecodesToNil() throws {
        try makeDrop(files: ["ep.mp3"], manifest: manifestJSON())
        let drops = service.collectDrops()
        XCTAssertEqual(drops.count, 1)
        XCTAssertNil(drops[0].manifest.showName)
    }

    func testDecodesTitleAndChaptersFromManifest() throws {
        let manifest = """
        {"schemaVersion":1,"audioFilename":"ep.mp3","subtitleFilename":null,"sourcePath":"/tmp/ep.mp3",
        "cliVersion":"1.2.0","createdAt":"2026-11-25T10:00:00Z","title":"Episode 12","chaptersFilename":"chapters.txt"}
        """
        try makeDrop(files: ["ep.mp3", "chapters.txt"], manifest: manifest)
        let drops = service.collectDrops()
        XCTAssertEqual(drops.count, 1)
        XCTAssertEqual(drops[0].manifest.title, "Episode 12")
        XCTAssertEqual(drops[0].chaptersURL?.lastPathComponent, "chapters.txt")
    }

    func testOlderManifestHasNoTitleOrChapters() throws {
        try makeDrop(files: ["ep.mp3"], manifest: manifestJSON())
        let drop = try XCTUnwrap(service.collectDrops().first)
        XCTAssertNil(drop.manifest.title)
        XCTAssertNil(drop.chaptersURL)
    }

    func testMissingChaptersFileIsMalformedAndGetsAFailedReceipt() throws {
        let manifest = """
        {"schemaVersion":1,"audioFilename":"ep.mp3","subtitleFilename":null,"sourcePath":"/tmp/ep.mp3",
        "cliVersion":"1.2.0","createdAt":"2026-11-25T10:00:00Z","chaptersFilename":"chapters.txt"}
        """
        let folder = try makeDrop(named: "DROP-1", files: ["ep.mp3"], manifest: manifest)
        XCTAssertTrue(service.collectDrops().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
        let data = try Data(contentsOf: InboxReceiptStore.receiptURL(dropID: "DROP-1", root: root))
        let receipt = try JSONDecoder().decode(InboxReceipt.self, from: data)
        XCTAssertEqual(receipt.status, .failed)
        XCTAssertNotNil(receipt.error)
    }

    func testReceiptRoundTripsAndPrunes() throws {
        let receipt = InboxReceipt.failed(dropID: "OLD", error: "x")
        try InboxReceiptStore.write(receipt, root: root)
        let url = InboxReceiptStore.receiptURL(dropID: "OLD", root: root)
        let decoded = try JSONDecoder().decode(InboxReceipt.self, from: Data(contentsOf: url))
        XCTAssertEqual(decoded, receipt)

        InboxReceiptStore.prune(root: root, olderThan: 86_400)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        InboxReceiptStore.prune(root: root, olderThan: 86_400, now: Date().addingTimeInterval(2 * 86_400))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testReceiptKeysArePinned() throws {
        // The CLI decodes these names; renaming one breaks `chapterize --wait`.
        let data = try JSONEncoder().encode(InboxReceipt.failed(dropID: "X", error: "e"))
        let keys = Set(try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]).keys)
        XCTAssertTrue(keys.isSuperset(of: [
            "schemaVersion", "dropID", "status", "chapterCount", "chaptersSource", "showMatched",
            "transcriptLines", "transcribing", "warnings", "appVersion", "finishedAt",
        ]))
    }

    func testChapterLoaderReadsTextAndJSON() async throws {
        let text = root.appendingPathComponent("chapters.txt")
        try Data("0:00 - Intro\n12:30 - Main topic\n1:02:03 - Outro\n".utf8).write(to: text)
        let fromText = try await InboxChapterLoader.load(from: text)
        XCTAssertEqual(fromText.map(\.title), ["Intro", "Main topic", "Outro"])
        XCTAssertEqual(fromText.map(\.startTime), [0, 750, 3723])

        let json = root.appendingPathComponent("chapters.json")
        try Data(#"{"version":"1.2.0","chapters":[{"startTime":0,"title":"Intro"},{"startTime":95.5,"title":"News","url":"https://example.com"}]}"#.utf8).write(to: json)
        let fromJSON = try await InboxChapterLoader.load(from: json)
        XCTAssertEqual(fromJSON.map(\.title), ["Intro", "News"])
        XCTAssertEqual(fromJSON.last?.linkURL?.absoluteString, "https://example.com")

        let junk = root.appendingPathComponent("junk.txt")
        try Data("no chapters here".utf8).write(to: junk)
        do {
            _ = try await InboxChapterLoader.load(from: junk)
            XCTFail("expected a parse error")
        } catch {}
    }

    func testIgnoresFolderWithoutManifest() throws {
        let folder = try makeDrop(files: ["ep.mp3"], manifest: nil)
        XCTAssertTrue(service.collectDrops().isEmpty)
        // Folder is left alone; a copy may still be in progress.
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeletesDropWithMalformedManifest() throws {
        let folder = try makeDrop(files: ["ep.mp3"], manifest: "not json at all")
        XCTAssertTrue(service.collectDrops().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDeletesDropWhoseAudioIsMissing() throws {
        let folder = try makeDrop(files: [], manifest: manifestJSON())
        XCTAssertTrue(service.collectDrops().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testDropsSortByCreatedAt() throws {
        try makeDrop(named: "b", files: ["ep.mp3"],
                     manifest: manifestJSON(createdAt: "2026-07-17T11:00:00Z"))
        try makeDrop(named: "a", files: ["ep.mp3"],
                     manifest: manifestJSON(createdAt: "2026-07-17T09:00:00Z"))
        let drops = service.collectDrops()
        XCTAssertEqual(drops.map { $0.folderURL.lastPathComponent }, ["a", "b"])
    }

    func testPruneStaleStagingRemovesOldEntriesOnly() throws {
        let staging = root.appendingPathComponent("Staging", isDirectory: true)
        let old = staging.appendingPathComponent("old", isDirectory: true)
        let fresh = staging.appendingPathComponent("fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fresh, withIntermediateDirectories: true)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path)

        service.pruneStaleStaging(olderThan: 3600)
        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path))
    }
}
#endif
