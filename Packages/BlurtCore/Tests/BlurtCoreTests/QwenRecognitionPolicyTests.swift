import Testing
@testable import BlurtCore

@Suite("Qwen recognition boundaries")
struct QwenRecognitionPolicyTests {
    @Test func longRecordingPreviewsSlowDownWithoutChangingRecordedSamples() throws {
        var audio = QwenAudioBuffer()
        var next = QwenAudioBuffer.firstPreviewSampleCount
        var checkpoints: [Int] = []
        for second in 1...44 {
            try audio.append(Array(repeating: Float(second) / 100, count: QwenAudioBuffer.sampleRate))
            if audio.sampleCount >= next {
                checkpoints.append(second)
                next = audio.nextPreviewSampleCount
            }
        }
        #expect(checkpoints == [1, 2, 4, 6, 8, 12, 16, 20, 24, 28, 32, 38, 44])
        let samples = try audio.finish()
        #expect(samples.count == 44 * QwenAudioBuffer.sampleRate)
        #expect(samples.first == 0.01 && samples.last == 0.44)
    }

    @Test func delayedCaptureOffersAdvanceToAFutureCheckpoint() throws {
        var audio = QwenAudioBuffer()
        try audio.append(Array(repeating: 0.1, count: QwenAudioBuffer.sampleRate * 9 + 1))
        #expect(audio.nextPreviewSampleCount == QwenAudioBuffer.sampleRate * 12)
        try audio.append(Array(repeating: 0.2, count: QwenAudioBuffer.sampleRate * 24))
        #expect(audio.nextPreviewSampleCount == QwenAudioBuffer.sampleRate * 38)
    }

    @Test func audioPreservesEverySampleInOrder() throws {
        var audio = QwenAudioBuffer()
        try audio.append(Array(repeating: 0.25, count: 250))
        try audio.append(Array(repeating: -0.5, count: 200))
        let samples = try audio.finish()
        #expect(samples == Array(repeating: 0.25, count: 250) + Array(repeating: -0.5, count: 200))
    }

    @Test func nonFiniteAudioDoesNotPartiallyAppend() throws {
        var audio = QwenAudioBuffer()
        try audio.append(Array(repeating: 0.25, count: 400))
        #expect(throws: QwenRecognitionError.invalidAudio) {
            try audio.append([0.5, .nan])
        }
        #expect(try audio.finish().count == 400)
    }

    @Test func theAudioLimitRejectsRatherThanTruncates() throws {
        var audio = QwenAudioBuffer()
        try audio.append(Array(repeating: 0, count: QwenAudioBuffer.maximumSampleCount))
        #expect(throws: QwenRecognitionError.audioTooLong) {
            try audio.append([0])
        }
        #expect(try audio.finish().count == QwenAudioBuffer.maximumSampleCount)
    }

    @Test func tooLittleAudioIsNotACompletedRecording() throws {
        var audio = QwenAudioBuffer()
        try audio.append(Array(repeating: 0, count: 399))
        #expect(throws: QwenRecognitionError.audioTooShort) {
            try audio.finish()
        }
    }

    @Test func validateMatchesAudioBufferBoundariesWithoutCopying() throws {
        try QwenAudioBuffer.validate(Array(repeating: 0.1, count: 400))
        #expect(throws: QwenRecognitionError.audioTooShort) {
            try QwenAudioBuffer.validate(Array(repeating: 0.1, count: 399))
        }
        #expect(throws: QwenRecognitionError.invalidAudio) {
            try QwenAudioBuffer.validate([0.1, .nan])
        }
        #expect(throws: QwenRecognitionError.audioTooLong) {
            try QwenAudioBuffer.validate(Array(repeating: 0, count: QwenAudioBuffer.maximumSampleCount + 1))
        }
    }

    @Test func tokenBudgetScalesWithDurationAndCapsAtFourThousandNinetySix() {
        #expect(QwenTokenBuffer.maximumTokens(forSampleCount: 0) == 256)
        #expect(QwenTokenBuffer.maximumTokens(forSampleCount: QwenAudioBuffer.sampleRate * 5) == 256)
        #expect(QwenTokenBuffer.maximumTokens(forSampleCount: QwenAudioBuffer.sampleRate * 20) == 480)
        #expect(QwenTokenBuffer.maximumTokens(forSampleCount: QwenAudioBuffer.maximumSampleCount) == 4096)
    }

    @Test func autoLanguageOutputStripsHeaderAndMapsDetectedLocale() {
        let zh = QwenLanguageOutput.parse("language Chinese<asr_text>你好 Kubernetes", forcedLanguage: nil)
        #expect(zh.text == "你好 Kubernetes")
        #expect(zh.detectedLocale == "zh-CN")

        let en = QwenLanguageOutput.parse("language English<asr_text>Hello world", forcedLanguage: nil)
        #expect(en.text == "Hello world")
        #expect(en.detectedLocale == "en-US")

        let incomplete = QwenLanguageOutput.parse("language Chinese", forcedLanguage: nil)
        #expect(incomplete.text.isEmpty)
        #expect(incomplete.detectedLocale == nil)

        let forced = QwenLanguageOutput.parse("language Chinese<asr_text>literal", forcedLanguage: "Chinese")
        #expect(forced.text == "language Chinese<asr_text>literal")
        #expect(forced.detectedLocale == nil)
    }

    @Test func tokensAreNotFinalWithoutAnEndToken() throws {
        var tokens = try QwenTokenBuffer(maximumTokens: 2)
        let ended = try tokens.consume(123)
        #expect(!ended)
        #expect(throws: QwenRecognitionError.incompleteGeneration) {
            try tokens.finish()
        }
    }

    @Test func anEndTokenIsAcceptedAtTheExactTokenBudget() throws {
        var tokens = try QwenTokenBuffer(maximumTokens: 2)
        _ = try tokens.consume(123)
        _ = try tokens.consume(456)
        let ended = try tokens.consume(151645)
        #expect(ended)
        #expect(try tokens.finish() == [123, 456])
    }

    @Test func aTokenBudgetExitIsNotSuccessfulTranscription() throws {
        var tokens = try QwenTokenBuffer(maximumTokens: 1)
        _ = try tokens.consume(123)
        #expect(throws: QwenRecognitionError.generationLimit) {
            try tokens.consume(456)
        }
        #expect(tokens.tokens == [123])
        #expect(throws: QwenRecognitionError.incompleteGeneration) {
            try tokens.finish()
        }
    }

    @Test func invalidLimitsAndPostCompletionTokensAreRejected() throws {
        #expect(throws: QwenRecognitionError.invalidConfiguration) {
            try QwenTokenBuffer(maximumTokens: 0)
        }
        var tokens = try QwenTokenBuffer()
        _ = try tokens.consume(151643)
        #expect(throws: QwenRecognitionError.invalidGeneration) {
            try tokens.consume(12)
        }
    }
}
