import Testing
import BlurtCore
@testable import BlurtSpeech

@Suite("System model identity")
struct ModelIdentityTests {
    @Test func eachEngineHasAnExplicitStableIdentity() {
        let identities = LocalSpeechEngine.allCases.map(\.modelIdentifier)
        #expect(Set(identities).count == LocalSpeechEngine.allCases.count)
        #expect(LocalSpeechEngine.standard.modelName == "Apple SpeechTranscriber")
        #expect(LocalSpeechEngine.vocabulary.modelName == "Apple DictationTranscriber")
    }

    @Test func oldOrUnknownTranscriptsDoNotInheritTheCurrentModel() {
        #expect(LocalSpeechEngine.modelName(for: nil) == "Not recorded (older transcript)")
        #expect(LocalSpeechEngine.modelName(for: "custom.model.v1") == "custom.model.v1")
        #expect(LocalSpeechEngine.modelName(for: LocalSpeechEngine.vocabulary.modelIdentifier)
                == "Apple DictationTranscriber")
    }

    @Test func opaqueWeightsAreNotPresentedAsKnownVersions() {
        for engine in [LocalSpeechEngine.standard, .vocabulary] {
            #expect(engine.modelRevisionDescription.contains("not exposed"))
            #expect(!engine.modelIdentifier.lowercased().contains("qwen"))
        }
    }

    @Test func qwenChoicesAreRealPinnedLocalModels() throws {
        for engine in [LocalSpeechEngine.qwen06B, .qwen17B] {
            let model = try #require(engine.qwenModel)
            #expect(engine.supportsVocabulary)
            #expect(engine.modelName.contains("Qwen3-ASR"))
            #expect(engine.modelRevisionDescription.contains(model.definition.revision))
            #expect(engine.providerName.contains("MLX"))
            #expect(engine.modelIdentifier != LocalSpeechEngine.standard.modelIdentifier)
        }
    }
}
