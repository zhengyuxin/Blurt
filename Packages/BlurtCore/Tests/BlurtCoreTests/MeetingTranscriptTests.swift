import Foundation
import Testing
@testable import BlurtCore

@Suite("Continuous transcription text and chunks")
struct MeetingTranscriptTests {
    @Test func textExportsSelectedSnapshotInTimeOrderWithoutChangingStoredText() throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        record.segments = [
            .init(source: .microphone, startSeconds: 8, endSeconds: 16, text: "你好\r\n第二行"),
            .init(source: .system, startSeconds: 0, endSeconds: 8, text: "Original words.")
        ]
        let before = record
        #expect(try MeetingTranscriptExporter.render(record, options: .init()) ==
                "[00:00:00] [System audio]\nOriginal words.\n\n[00:00:08] [Microphone]\n你好\n第二行\n")
        #expect(try MeetingTranscriptExporter.render(
            record, options: .init(includeTimestamps: false, includeAudioSources: false)
        ) == "Original words.\n\n你好\n第二行\n")
        let sourcesOnly = try MeetingTranscriptExporter.render(record, options: .init(includeTimestamps: false))
        #expect(!sourcesOnly.contains("00:00:") && sourcesOnly.contains("[Microphone]"))
        let timesOnly = try MeetingTranscriptExporter.render(record, options: .init(includeAudioSources: false))
        #expect(timesOnly.contains("[00:00:08]") && !timesOnly.contains("Microphone"))
        #expect(record == before)
    }

    @Test func markdownKeepsLiteralUnicodeAndDoesNotInterpretTranscribedMarkup() throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        record.segments = [.init(source: .microphone, startSeconds: 0, endSeconds: 2,
                                 text: "# 标题 [link](url) *word* <tag> &copy;\r\n`code` \\path")]
        let text = try MeetingTranscriptExporter.render(
            record, options: .init(format: .markdown, includeTimestamps: false, includeAudioSources: false)
        )
        #expect(text == "# Transcript\n\n\\# 标题 \\[link\\]\\(url\\) \\*word\\* \\<tag\\> \\&copy;  \n\\`code\\` \\\\path\n")
        let labeled = try MeetingTranscriptExporter.render(record, options: .init(format: .markdown))
        #expect(labeled.contains("**\\[00:00:00\\] \\[Microphone\\]**"))
        #expect(!text.contains("Microphone") && !text.contains("Speaker"))
    }

    @Test func srtAlwaysHasMillisecondTimingAndPreservesOverlappingSources() throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        record.segments = [
            .init(source: .system, startSeconds: 60, endSeconds: 61, text: "System"),
            .init(source: .microphone, startSeconds: 59.9996, endSeconds: 62, text: "你好\r\n\r\n<b> & text"),
            .init(source: .system, startSeconds: 3599.9996, endSeconds: 3601.125, text: "Later")
        ]
        let text = try MeetingTranscriptExporter.render(record, options: .init(format: .srt, includeTimestamps: false))
        #expect(text == """
        1
        00:01:00,000 --> 00:01:02,000
        [Microphone] 你好
        &lt;b&gt; &amp; text

        2
        00:01:00,000 --> 00:01:01,000
        [System audio] System

        3
        01:00:00,000 --> 01:00:01,125
        [System audio] Later


        """)
        let withoutSources = try MeetingTranscriptExporter.render(
            record, options: .init(format: .srt, includeAudioSources: false)
        )
        #expect(!withoutSources.contains("Microphone") && !withoutSources.contains("System audio"))
        #expect(withoutSources.contains("00:01:00,000 --> 00:01:02,000"))
    }

    @Test(arguments: [
        (-1.0, 1.0), (Double.nan, 1.0), (1.0, Double.infinity),
        (2.0, 1.0), (0.0, Double.greatestFiniteMagnitude)
    ])
    func exportRejectsInvalidTimesWithoutTrapping(start: Double, end: Double) throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        record.segments = [.init(source: .system, startSeconds: start, endSeconds: end, text: "Text")]
        for format in MeetingExportFormat.allCases {
            #expect(throws: MeetingTranscriptExporter.Failure.invalidTiming) {
                try MeetingTranscriptExporter.render(record, options: .init(format: format))
            }
        }
    }

    @Test func exportRejectsBlankTextAndSRTWithNoRepresentableDuration() throws {
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "en-US")
        #expect(throws: MeetingTranscriptExporter.Failure.noText) {
            try MeetingTranscriptExporter.render(record, options: .init())
        }
        record.segments = [.init(source: .system, startSeconds: 1, endSeconds: 1.0001, text: "Text")]
        #expect(throws: MeetingTranscriptExporter.Failure.invalidTiming) {
            try MeetingTranscriptExporter.render(record, options: .init(format: .srt))
        }
        record.segments = [.init(source: .system, startSeconds: 1, endSeconds: 2, text: " \r\n ")]
        #expect(throws: MeetingTranscriptExporter.Failure.noText) {
            try MeetingTranscriptExporter.render(record, options: .init())
        }
    }

    @Test func pauseBoundaryPublishesSoonerWithoutRemovingSilenceOrSpeech() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let samples = [Float](repeating: 0.5, count: 32_000) + [Float](repeating: 0, count: 6_400)
        let chunks = try chunker.append(samples, at: 0)
        #expect(chunks.count == 1 && chunks[0].samples == samples)
        #expect(chunker.bufferedSampleCount == 0)
    }

    @Test(arguments: [MeetingAudioSource.microphone, .system])
    func shortSentencePublishesAfterBriefPause(source: MeetingAudioSource) throws {
        var chunker = MeetingAudioChunker(source: source)
        let speech = [Float](repeating: 0.05, count: 9_600)
        let pause = [Float](repeating: 0, count: 6_400)
        #expect(try chunker.append(speech, at: 0).isEmpty)
        let chunks = try chunker.append(pause, at: 0.6)
        try #require(chunks.count == 1, "A short sentence must not wait for the two-second minimum or eight-second cap.")
        #expect(chunks.flatMap(\.samples) == speech + pause)
    }

    @Test func quietPauseWithIsolatedPeaksDoesNotWaitForEightSecondCap() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let speech = [Float](repeating: 0.05, count: 32_000)
        var pause = [Float](repeating: 0.001, count: 6_400)
        for index in stride(from: 0, to: pause.count, by: 160) { pause[index] = 0.01 }
        #expect(try chunker.append(speech, at: 0).isEmpty)
        var chunks: [MeetingAudioChunk] = []
        for offset in stride(from: 0, to: pause.count, by: 320) {
            chunks += try chunker.append(Array(pause[offset..<(offset + 320)]), at: 2 + Double(offset) / 16_000)
        }
        try #require(chunks.count == 1, "Quiet background peaks must not defer a finished sentence until the maximum chunk.")
        #expect(chunks.flatMap(\.samples) == speech + pause)
    }

    @Test func briefPauseAndQuietSpeechDoNotSplitAnUnfinishedSentence() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let speech = [Float](repeating: 0.004, count: 9_600)
        let pause = [Float](repeating: 0, count: 3_200)
        #expect(try chunker.append(speech, at: 0).isEmpty)
        #expect(try chunker.append(pause, at: 0.6).isEmpty)
        #expect(try chunker.append(speech, at: 0.8).isEmpty)
        #expect(chunker.finish()?.samples == speech + pause + speech)
    }

    @Test(arguments: [false, true])
    func quietInputDoesNotFloodTheRecognitionQueue(afterSpeech: Bool) throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let start = afterSpeech ? 1.0 : 0.0
        if afterSpeech {
            let sentence = [Float](repeating: 0.05, count: 9_600) + [Float](repeating: 0, count: 6_400)
            #expect(try chunker.append(sentence, at: 0).count == 1)
        }
        var quiet = [Float](repeating: 0.001, count: 160_000)
        for index in stride(from: 0, to: quiet.count, by: 160) { quiet[index] = 0.01 }
        var chunks: [MeetingAudioChunk] = []
        for offset in stride(from: 0, to: quiet.count, by: 256) {
            let end = min(offset + 256, quiet.count)
            chunks += try chunker.append(Array(quiet[offset..<end]), at: start + Double(offset) / 16_000)
            #expect(chunker.bufferedSampleCount < MeetingAudioChunker.maximumSamples)
        }
        #expect(chunks.count == 1, "Quiet input should fill the eight-second chunk, not emit a new pause every half second.")
        if let tail = chunker.finish() { chunks.append(tail) }
        #expect(chunks.flatMap(\.samples) == quiet, "Batching quiet audio must not discard possible quiet speech.")
        #expect(chunks.first?.startSeconds == start)
        #expect(chunks.last?.endSeconds == start + 10)
    }

    @Test func speechAfterQuietInputStillPublishesAtItsPause() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        let quiet = [Float](repeating: 0.001, count: 16_000)
        #expect(try chunker.append(quiet, at: 0).isEmpty)
        let speech = [Float](repeating: 0.004, count: 9_600)
        #expect(try chunker.append(speech, at: 1).isEmpty)
        let pause = [Float](repeating: 0, count: 6_400)
        let chunks = try chunker.append(pause, at: 1.6)
        try #require(chunks.count == 1)
        #expect(chunks[0].samples == quiet + speech + pause)
        #expect(chunks[0].startSeconds == 0)
        #expect(chunks[0].endSeconds == 2)
    }

    @Test func longCaptureKeepsBoundedPCMAndEverySampleExactlyOnce() throws {
        var chunker = MeetingAudioChunker(source: .system)
        var emitted = 0
        for second in 0..<600 {
            for chunk in try chunker.append([Float](repeating: 0.25, count: 16_000), at: Double(second)) {
                #expect(chunk.samples.count == MeetingAudioChunker.maximumSamples)
                #expect(chunk.startSeconds == Double(emitted) / 16_000)
                emitted += chunk.samples.count
            }
            #expect(chunker.bufferedSampleCount < MeetingAudioChunker.maximumSamples)
        }
        if let tail = chunker.finish() { emitted += tail.samples.count }
        #expect(emitted == 600 * 16_000)
        #expect(chunker.finish() == nil)
    }

    @Test func continuousSpeechSplitsAtLowEnergyValleyInsteadOfMidSyllable() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        var samples = [Float](repeating: 0.3, count: 136_000)
        // Carve a brief quiet valley around 7.0s (112_000 ..< 112_640) inside the 6.0s-7.8s search window.
        for index in 112_000..<112_640 { samples[index] = 0.005 }
        var emitted: [MeetingAudioChunk] = []
        for offset in stride(from: 0, to: samples.count, by: 16_000) {
            let end = min(offset + 16_000, samples.count)
            emitted += try chunker.append(Array(samples[offset..<end]), at: Double(offset) / 16_000)
        }
        try #require(emitted.count == 1)
        #expect(emitted[0].samples.count < MeetingAudioChunker.maximumSamples)
        #expect(emitted[0].samples.count.isMultiple(of: 320))
        #expect(emitted[0].samples.count == 112_320)
        let finalChunk = chunker.finish()
        let tail = try #require(finalChunk)
        #expect(emitted[0].samples + tail.samples == samples)
        #expect(tail.startSeconds == Double(112_320) / 16_000)
    }

    @Test func gapDoesNotBecomeFabricatedContinuousSpeechAndTailIsPreserved() throws {
        var chunker = MeetingAudioChunker(source: .microphone)
        #expect(try chunker.append([1, 2], at: 1).isEmpty)
        let chunks = try chunker.append([3, 4], at: 5)
        #expect(chunks.count == 1 && chunks[0].samples == [1, 2])
        #expect(chunker.finish()?.startSeconds == 5)
        #expect(throws: MeetingAudioChunker.Failure.self) { try chunker.append([.nan], at: 6) }
    }

    @Test func checkpointsRecoverAndKeepBothSourcesWithoutChangingText() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(modelIdentifier: "qwen", localeIdentifier: "zh-CN")
        _ = try await store.save(record)
        record.segments.append(.init(source: .microphone, startSeconds: 8, endSeconds: 16, text: " Original. "))
        record.segments.append(.init(source: .system, startSeconds: 0, endSeconds: 8, text: "System text."))
        _ = try await store.save(record)
        let recovered = try await MeetingTranscriptStore(fileURL: files.file).load(recoverInterrupted: true)
        #expect(recovered.count == 1 && recovered[0].state == .interrupted)
        #expect(recovered[0].segments == record.segments)
        #expect(recovered[0].orderedSegments.first?.source == .system)
        let before = try Data(contentsOf: files.file)
        record.segments.removeFirst()
        await #expect(throws: MeetingTranscriptStore.Failure.conflict) { try await store.save(record) }
        #expect(try Data(contentsOf: files.file) == before)
    }

    @Test func nextExpirationUsesEachSessionsOwnRetention() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        var short = MeetingTranscript(createdAt: now, modelIdentifier: "qwen", localeIdentifier: "en-US")
        short.recording = MeetingRecording(retentionDays: 1)
        let plain = MeetingTranscript(
            createdAt: now.addingTimeInterval(-3_600), modelIdentifier: "qwen", localeIdentifier: "en-US"
        )
        #expect(MeetingTranscript.nextExpiration(in: []) == nil)
        #expect(MeetingTranscript.nextExpiration(in: [plain]) == plain.createdAt.addingTimeInterval(7 * 86_400))
        #expect(MeetingTranscript.nextExpiration(in: [plain, short]) == now.addingTimeInterval(86_400))
    }

    @Test func sevenDayRetentionAndInvalidSnapshotsAreExplicit() async throws {
        let files = try StoreTestFiles()
        defer { files.remove() }
        let now = Date()
        let store = MeetingTranscriptStore(fileURL: files.file)
        var record = MeetingTranscript(createdAt: now, modelIdentifier: "qwen", localeIdentifier: "en-US")
        _ = try await store.save(record, now: now)
        record.segments.append(.init(source: .system, startSeconds: -1, endSeconds: 1, text: "Wrong"))
        await #expect(throws: MeetingTranscriptStore.Failure.invalid) { try await store.save(record, now: now) }
        #expect(try await store.load(now: now.addingTimeInterval(7 * 24 * 60 * 60)).isEmpty)
    }
}
