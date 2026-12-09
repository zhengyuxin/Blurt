import Foundation
import Testing
@testable import BlurtCore

@Suite("Pinned Qwen model catalog")
struct QwenModelDefinitionTests {
    @Test func catalogContainsOnlyTheApprovedCommunityConversions() throws {
        #expect(QwenModelID.allCases == [.qwen06B, .qwen17B])
        for model in QwenModelID.allCases {
            let definition = model.definition
            #expect(model.id == model.rawValue)
            #expect(definition.id == model)
            #expect(definition.name.contains("MLX 4-bit"))
            #expect(definition.repository.hasPrefix("mlx-community/Qwen3-ASR-"))
            #expect(definition.revision.count == 40)
            #expect(definition.modelIdentifier
                    == "qwen3-asr:mlx-4bit:\(definition.repository)@\(definition.revision)")
            #expect(try JSONDecoder().decode(
                QwenModelID.self, from: JSONEncoder().encode(model)
            ) == model)
        }
        #expect(QwenModelID.qwen06B.definition.modelIdentifier
                != QwenModelID.qwen17B.definition.modelIdentifier)
    }

    @Test func everyRequiredFileHasPinnedSizeAndSHA256() {
        let shared: [String: (Int64, String)] = [
            "tokenizer_config.json": (
                12_487, "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"
            ),
            "vocab.json": (
                2_776_833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"
            ),
            "merges.txt": (
                1_671_853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"
            ),
            "preprocessor_config.json": (
                330, "45e120a4eda2c20c5d7f2ea9354e63536bf35e27aa573fb7cdf78017b378770d"
            ),
            "generation_config.json": (
                142, "1da527824d81e07118facff437e03f2e24a23311e3bdeb2368973fe77e5f275c"
            ),
            "chat_template.json": (
                1_161, "75a8cfca24f00de72d796fbfed6858fc9614ef3dabd8696684cc3bc03a9c58ff"
            )
        ]
        for model in QwenModelID.allCases {
            let definition = model.definition
            var expected = shared
            switch model {
            case .qwen06B:
                #expect(definition.revision == "313d850181767edf09f00a9c289becca70e58cd0")
                #expect(definition.downloadBytes == 712_778_752)
                expected["config.json"] = (
                    7_187, "923618cf5ca452fda0253a6be5c1a17f94a2e4851d3b98beb45848565587bd72"
                )
                expected["model.safetensors.index.json"] = (
                    71_814, "e3bb80ef0fd42a5be07b04e90c97d60460bbde8af3531e0bfe9100a61404d81a"
                )
                expected["model.safetensors"] = (
                    708_236_945, "70c7e67e588062adce4f10796e47ad42ead51c6671eda61a0987eae38ca95ddf"
                )
            case .qwen17B:
                #expect(definition.revision == "78a389c776a5483b2d0d4ea5494e11012e0d6159")
                #expect(definition.downloadBytes == 1_607_630_579)
                expected["config.json"] = (
                    7_188, "539c6c9d482349066e2e740241e39896f3bf4de0866c245f6539c85dbb19d93c"
                )
                expected["model.safetensors.index.json"] = (
                    78_968, "2612ab715223843b3dec0742737bc85f50914ca1484ade45955f99b4e012f2bb"
                )
                expected["model.safetensors"] = (
                    1_603_081_617, "9848eaf7a5c1589c671b35035ac27b72e248dd0c604eacae547e7e403d29db45"
                )
            }
            #expect(definition.files.count == 9)
            #expect(Set(definition.files.map(\.name)) == Set(expected.keys))
            #expect(!definition.files.contains { $0.name == "tokenizer.json" })
            #expect(definition.downloadBytes == definition.files.reduce(0) { $0 + $1.byteCount })
            for file in definition.files {
                #expect(file.byteCount == expected[file.name]?.0)
                #expect(file.sha256 == expected[file.name]?.1)
                #expect(file.sha256.count == 64)
                #expect(file.sha256.allSatisfy { $0.isHexDigit && !$0.isUppercase })
            }
        }
    }

    @Test func readinessRequiresBothInstalledStateAndDirectory() {
        for state in [
            QwenModelAvailability.State.missing, .preparing, .invalid
        ] {
            #expect(!QwenModelAvailability(state: state, detail: "", directory: nil).isReady)
        }
        #expect(!QwenModelAvailability(
            state: .installed, detail: "", directory: nil
        ).isReady)
        #expect(QwenModelAvailability(
            state: .installed, detail: "", directory: URL(fileURLWithPath: "/models/qwen06B")
        ).isReady)
    }
}
