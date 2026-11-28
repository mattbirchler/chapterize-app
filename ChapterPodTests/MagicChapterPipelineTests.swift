//
//  MagicChapterPipelineTests.swift
//  ChapterPodTests
//
//  The model-free half of Magic Chapters: transcript chunking and proposal
//  merging. Both must behave the same on any machine, model or not.
//

import Testing
import Foundation
@testable import Chapterize

@Suite("Magic Chapters pipeline")
struct MagicChapterPipelineTests {

    /// One short subtitle every 5 seconds for `minutes` minutes.
    private func subtitles(minutes: Int, wordsPerSegment: Int = 8) -> [Subtitle] {
        let word = "chapter"
        let text = Array(repeating: word, count: wordsPerSegment).joined(separator: " ")
        return (0..<(minutes * 12)).map { index in
            let start = TimeInterval(index * 5)
            return Subtitle(startTime: start, endTime: start + 5, text: text)
        }
    }

    // MARK: Blocks

    @Test("Segments fold into 30 second blocks that keep their first timestamp")
    func blocksFoldSegments() {
        let blocks = TranscriptChunker.blocks(from: subtitles(minutes: 1))
        #expect(blocks.count == 2)
        #expect(blocks[0].startTime == 0)
        #expect(blocks[0].endTime == 30)
        #expect(blocks[1].startTime == 30)
        #expect(blocks[1].endTime == 60)
        #expect(blocks[0].line.hasPrefix("[0:00] chapter"))
        #expect(blocks[1].line.hasPrefix("[0:30] chapter"))
    }

    @Test("Blank segments are ignored and out-of-order segments are sorted")
    func blocksSkipBlanksAndSort() {
        let subs = [
            Subtitle(startTime: 40, endTime: 45, text: "later"),
            Subtitle(startTime: 0, endTime: 5, text: "   "),
            Subtitle(startTime: 5, endTime: 10, text: "first")
        ]
        let blocks = TranscriptChunker.blocks(from: subs)
        #expect(blocks.count == 2)
        #expect(blocks[0].text == "first")
        #expect(blocks[1].text == "later")
    }

    // MARK: Chunks

    @Test("Chunks respect the token budget and never split a block")
    func chunksRespectBudget() {
        let subs = subtitles(minutes: 20)
        let budget = 200 // tokens -> 600 characters
        let chunks = TranscriptChunker.chunks(from: subs, tokenBudget: budget)
        #expect(chunks.count > 1)
        for chunk in chunks {
            #expect(chunk.text.count <= budget * TranscriptChunker.charactersPerToken + 1)
            #expect(chunk.startTime <= chunk.endTime)
            for line in chunk.text.split(separator: "\n") {
                #expect(line.hasPrefix("["))
            }
        }
        // Chunks tile the transcript in order with no gaps.
        for (a, b) in zip(chunks, chunks.dropFirst()) {
            #expect(a.endTime == b.startTime)
        }
        #expect(chunks.first?.startTime == 0)
        #expect(chunks.last?.endTime == TimeInterval(20 * 60))
    }

    @Test("A budget too small for one block still yields one block per chunk")
    func tinyBudgetStillProgresses() {
        let chunks = TranscriptChunker.chunks(from: subtitles(minutes: 1), tokenBudget: 1)
        #expect(chunks.count == 2)
    }

    @Test("No subtitles means no chunks")
    func emptyTranscript() {
        #expect(TranscriptChunker.chunks(from: [], tokenBudget: 1000).isEmpty)
    }

    // MARK: Merge

    private func chunk(_ start: TimeInterval, _ end: TimeInterval) -> TranscriptChunk {
        TranscriptChunk(startTime: start, endTime: end, text: "")
    }

    @Test("Proposals merge across chunks in time order")
    func mergeOrdersAcrossChunks() {
        let merged = ChapterProposalMerger.merge([
            (chunk(0, 600), [ChapterProposal(timestamp: "0:05", title: "Welcome")]),
            (chunk(600, 1200), [
                ChapterProposal(timestamp: "15:00", title: "Second"),
                ChapterProposal(timestamp: "11:00", title: "First")
            ])
        ], duration: 1200)
        #expect(merged.map(\.title) == ["Welcome", "First", "Second"])
        #expect(merged.map(\.startTime) == [0, 660, 900])
    }

    @Test("Timestamps outside their chunk are dropped as hallucinated")
    func mergeDropsOutOfRange() {
        let merged = ChapterProposalMerger.merge([
            (chunk(600, 1200), [
                ChapterProposal(timestamp: "2:00", title: "Way before"),
                ChapterProposal(timestamp: "12:00", title: "Inside"),
                ChapterProposal(timestamp: "40:00", title: "Way after")
            ])
        ], duration: 3600)
        #expect(merged.map(\.title) == ["Introduction", "Inside"])
    }

    @Test("Chapters closer than the minimum gap collapse into the first")
    func mergeCollapsesNeighbours() {
        let merged = ChapterProposalMerger.merge([
            (chunk(0, 900), [
                ChapterProposal(timestamp: "0:00", title: "Intro"),
                ChapterProposal(timestamp: "0:45", title: "Too close"),
                ChapterProposal(timestamp: "5:00", title: "Far enough")
            ])
        ], duration: 900)
        #expect(merged.map(\.title) == ["Intro", "Far enough"])
    }

    @Test("An intro is added when the first chapter starts late, and snapped when it starts early")
    func mergeHandlesIntro() {
        let late = ChapterProposalMerger.merge([
            (chunk(0, 900), [ChapterProposal(timestamp: "3:00", title: "Topic")])
        ], duration: 900)
        #expect(late.map(\.title) == ["Introduction", "Topic"])
        #expect(late[0].startTime == 0)

        let early = ChapterProposalMerger.merge([
            (chunk(0, 900), [ChapterProposal(timestamp: "0:12", title: "Hello")])
        ], duration: 900)
        #expect(early.map(\.title) == ["Hello"])
        #expect(early[0].startTime == 0)
    }

    @Test("Unparseable timestamps, empty titles and past-the-end times are dropped")
    func mergeDropsGarbage() {
        let merged = ChapterProposalMerger.merge([
            (chunk(0, 4000), [
                ChapterProposal(timestamp: "soon", title: "Nope"),
                ChapterProposal(timestamp: "1:00", title: "  \"\"  "),
                ChapterProposal(timestamp: "1:05:00", title: "Past the end")
            ])
        ], duration: 3600)
        #expect(merged.isEmpty)
    }

    @Test("Titles lose quotes, leading timestamps and trailing periods")
    func cleanTitle() {
        #expect(ChapterProposalMerger.cleanTitle("\"The Big Reveal.\"") == "The Big Reveal")
        #expect(ChapterProposalMerger.cleanTitle("[12:30] - Listener Mail") == "Listener Mail")
        #expect(ChapterProposalMerger.cleanTitle("1:02:03 Outro") == "Outro")
        #expect(ChapterProposalMerger.cleanTitle("   ") == nil)
        let long = String(repeating: "a", count: 200)
        #expect(ChapterProposalMerger.cleanTitle(long)?.count == ChapterProposalMerger.maximumTitleLength)
    }
}

@Suite("Magic Chapters providers")
struct MagicChapterProviderTests {
    private func availability(
        cloud: Bool = true, entitled: Bool = true, suspended: Bool = false,
        quotaReached: Bool = false, onDevice: Bool = true
    ) -> MagicChapterProviderChain.Availability {
        MagicChapterProviderChain.Availability(
            cloudAvailable: cloud, cloudEntitled: entitled, cloudSuspended: suspended,
            cloudQuotaReached: quotaReached, onDeviceAvailable: onDevice
        )
    }

    @Test("The cloud model comes first when it is available")
    func cloudFirst() {
        #expect(MagicChapterProviderChain.providers(for: availability()) == [.privateCloudCompute, .onDevice])
    }

    @Test("A used-up cloud allowance falls through to the on-device model")
    func quotaReached() {
        #expect(MagicChapterProviderChain.providers(for: availability(quotaReached: true)) == [.onDevice])
    }

    @Test("Without the entitlement the cloud model is never tried, whatever it reports")
    func unentitled() {
        #expect(MagicChapterProviderChain.providers(for: availability(entitled: false)) == [.onDevice])
    }

    @Test("A suspended cloud model is skipped until the build changes")
    func suspended() {
        #expect(MagicChapterProviderChain.providers(for: availability(suspended: true)) == [.onDevice])
    }

    @Test("The cloud model alone is enough to offer the feature")
    func cloudOnly() {
        #expect(MagicChapterProviderChain.providers(for: availability(onDevice: false)) == [.privateCloudCompute])
    }

    @Test("No model at all means the feature is not offered")
    func nothing() {
        #expect(MagicChapterProviderChain.providers(for: availability(cloud: false, onDevice: false)).isEmpty)
        #expect(MagicChapterProviderChain.providers(for: availability(entitled: false, onDevice: false)).isEmpty)
    }

    @Test("Chunk budgets come from the context size, capped per provider")
    func budgets() {
        // A small window: the context size minus the reserve.
        #expect(MagicChapterBudget.chunkTokens(contextSize: 3000, provider: .onDevice) == 3000 - 700)
        // iOS 26's 4096 window already reaches the on-device cap.
        #expect(MagicChapterBudget.chunkTokens(contextSize: 4096, provider: .onDevice) == 3000)
        // A roomier on-device model still stops at the on-device cap.
        #expect(MagicChapterBudget.chunkTokens(contextSize: 32_000, provider: .onDevice) == 3000)
        // The cloud cap is much higher and its reserve larger.
        #expect(MagicChapterBudget.chunkTokens(contextSize: 8000, provider: .privateCloudCompute) == 8000 - 1500)
        #expect(MagicChapterBudget.chunkTokens(contextSize: 200_000, provider: .privateCloudCompute) == 12_000)
        // A misreported tiny context never drops below the floor.
        #expect(MagicChapterBudget.chunkTokens(contextSize: 100, provider: .privateCloudCompute) == MagicChapterBudget.minimumChunkTokens)
    }

    @Test("A full cloud chunk can still hold a chapter every few minutes")
    func chaptersPerChunk() {
        // 12,000 tokens is roughly 36,000 characters, about 40 minutes of
        // speech; twelve chapters keeps the ceiling above the merger's
        // two-minute minimum gap without inviting one per paragraph.
        #expect(MagicChapterBudget.maximumChaptersPerChunk(for: .privateCloudCompute) == 12)
        #expect(MagicChapterBudget.maximumChaptersPerChunk(for: .onDevice) == 4)
        #expect(MagicChapterProvider.privateCloudCompute.rawValue == "apple_private_cloud_compute")
        #expect(MagicChapterProvider.onDevice.rawValue == "apple_on_device")
    }
}

@Suite("Cloud model crash guard")
struct CloudModelCrashGuardTests {
    private func makeGuard(environment: String = "100/26.0") -> CloudModelCrashGuard {
        let defaults = UserDefaults(suiteName: "CloudModelCrashGuardTests-\(UUID().uuidString)")!
        return CloudModelCrashGuard(defaults: defaults, environment: environment)
    }

    @Test("A fresh install is not suspended")
    func fresh() {
        let guardian = makeGuard()
        #expect(guardian.noteLaunch() == false)
        #expect(guardian.isSuspended == false)
    }

    @Test("A call that returned leaves nothing behind")
    func completedCall() {
        let guardian = makeGuard()
        guardian.beginCall()
        guardian.endCall()
        #expect(guardian.noteLaunch() == false)
        #expect(guardian.isSuspended == false)
    }

    @Test("A call still in flight at the next launch suspends the cloud model for this build")
    func crashedCall() {
        let guardian = makeGuard()
        guardian.beginCall()
        // The process dies here. Next launch, same build:
        let relaunch = CloudModelCrashGuard(defaults: guardian.defaults, environment: guardian.environment)
        #expect(relaunch.noteLaunch() == true)
        #expect(relaunch.isSuspended == true)
        // And the launch after that stays suspended without a new marker.
        let later = CloudModelCrashGuard(defaults: guardian.defaults, environment: guardian.environment)
        #expect(later.noteLaunch() == false)
        #expect(later.isSuspended == true)
    }

    @Test("A new app build or OS gets a fresh try")
    func newEnvironment() {
        let guardian = makeGuard(environment: "100/26.0")
        guardian.beginCall()
        let updated = CloudModelCrashGuard(defaults: guardian.defaults, environment: "101/26.0")
        #expect(updated.noteLaunch() == false)
        #expect(updated.isSuspended == false)

        // A suspension recorded for the old build does not carry over either.
        let old = makeGuard(environment: "100/26.0")
        old.beginCall()
        CloudModelCrashGuard(defaults: old.defaults, environment: "100/26.0").noteLaunch()
        #expect(CloudModelCrashGuard(defaults: old.defaults, environment: "100/27.0").isSuspended == false)
    }
}

@Suite("App entitlements")
struct AppEntitlementsTests {
    /// A provisioning profile is a CMS envelope around an XML plist; the
    /// reader only needs the plist between the envelope bytes.
    private func profile(entitlements: String) -> Data {
        let plist = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0"><dict>
            <key>Name</key><string>Fixture</string>
            <key>Entitlements</key><dict>\(entitlements)</dict>
            </dict></plist>
            """
        var data = Data([0x30, 0x82, 0x1A, 0x2B, 0x06, 0x09, 0xFF, 0x00])
        data.append(Data(plist.utf8))
        data.append(Data([0x00, 0xA0, 0x82, 0x0B, 0xFF]))
        return data
    }

    @Test("A true entitlement in the embedded profile is found")
    func present() {
        let data = profile(entitlements: "<key>com.apple.developer.private-cloud-compute</key><true/>")
        let entitlements = AppEntitlements.entitlements(inProvisioningProfile: data)
        #expect(AppEntitlements.isGranted(entitlements?["com.apple.developer.private-cloud-compute"]))
    }

    @Test("A missing or false entitlement is not granted")
    func absent() {
        let data = profile(entitlements: "<key>aps-environment</key><string>development</string><key>other</key><false/>")
        let entitlements = AppEntitlements.entitlements(inProvisioningProfile: data)
        #expect(entitlements != nil)
        #expect(AppEntitlements.isGranted(entitlements?["com.apple.developer.private-cloud-compute"]) == false)
        #expect(AppEntitlements.isGranted(entitlements?["other"]) == false)
        #expect(AppEntitlements.isGranted(entitlements?["aps-environment"]) == false)
    }

    @Test("Garbage is not a profile")
    func garbage() {
        #expect(AppEntitlements.entitlements(inProvisioningProfile: Data([1, 2, 3])) == nil)
    }
}
