import Foundation
import Testing
@testable import BlurtCore

@Suite("Bounded bilingual streaming")
struct CloudTextStreamingTests {
    @Test func modelDiagnosticsDoNotChangeContentOrRequireModelMetadata() throws {
        var stream = ChatCompletionStreamDecoder()
        _ = try stream.consume(#"data: {"choices":[],"model":""}"#)
        #expect(stream.modelIdentifier == nil)
        let delta = try stream.consume(#"data: {"model":"fixture-model-2026-01-01","choices":[{"index":0,"delta":{"content":"hello"},"finish_reason":null}]}"#)
        #expect(delta == "hello")
        #expect(stream.modelIdentifier == "fixture-model-2026-01-01")
        _ = try stream.consume(#"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#)
        _ = try stream.consume("data: [DONE]")
        #expect(try stream.finish() == "hello")
    }

    @Test(arguments: [
        "42", "null", #""not a model\nprivate content""#,
        "\"" + String(repeating: "x", count: 129) + "\""
    ])
    func invalidOptionalModelMetadataIsNotExposedOrTreatedAsAContentFailure(model: String) throws {
        var stream = ChatCompletionStreamDecoder()
        let event = #"data: {"model":"# + model
            + #","choices":[{"index":0,"delta":{"content":"hello"},"finish_reason":null}]}"#
        #expect(try stream.consume(event) == "hello")
        #expect(stream.modelIdentifier == nil)
    }

    @Test func foundationLinesWithoutEmptySeparatorsStillCompleteTheStream() throws {
        var stream = ChatCompletionStreamDecoder()
        _ = try stream.consume(#"data: {"choices":[{"index":0,"delta":{"content":"{\"english\":\"hello\",\"chinese\":\"你好\"}"},"finish_reason":null}]}"#)
        _ = try stream.consume(#"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#)
        _ = try stream.consume("data: [DONE]")
        #expect(try stream.finish() == #"{"english":"hello","chinese":"你好"}"#)
    }

    @Test func partialJSONDecodesEscapesWithoutInventingCompletion() {
        let preview = BilingualJSONPreview.parse(#"{"english":"A \"quote\" and \u4e2d\u6587","chinese":"未完"#)
        #expect(preview.english == "A \"quote\" and 中文")
        #expect(preview.chinese == "未完")
        #expect(BilingualJSONPreview.parse(#"{"english":"hi \uD83D"#).english == "hi ")
        #expect(BilingualJSONPreview.parse(#"{"english":"hi \uD83D\uDE03"#).english == "hi 😃")
        #expect(BilingualJSONPreview.parse(#"{"english":"hi \"#).english == "hi ")
    }

    @Test func streamRequiresAStopAndDoneMarker() throws {
        var stream = ChatCompletionStreamDecoder()
        let delta = try stream.consume(#"data: {"choices":[{"index":0,"delta":{"content":"{\"english\":\"hello\",\"chinese\":\"你好\"}"},"finish_reason":null}]}"#)
        #expect(try stream.consume("") == nil)
        #expect(delta == #"{"english":"hello","chinese":"你好"}"#)
        #expect(throws: CloudTextError.response) { try stream.finish() }
        _ = try stream.consume(#"data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}"#)
        _ = try stream.consume("")
        _ = try stream.consume("data: [DONE]")
        _ = try stream.consume("")
        #expect(try stream.finish() == #"{"english":"hello","chinese":"你好"}"#)
    }

    @Test(arguments: ["length", "content_filter", "tool_calls"])
    func incompleteAndFilteredStreamsAreNeverSuccessful(reason: String) throws {
        var stream = ChatCompletionStreamDecoder()
        let event = #"data: {"choices":[{"index":0,"delta":{},"finish_reason":""# + reason + #""}]}"#
        #expect(throws: CloudTextError.response) { try stream.consume(event) }
    }

    @Test func promptAnnotationsAndCommentsDoNotBecomeText() throws {
        var stream = ChatCompletionStreamDecoder()
        #expect(try stream.consume(": keepalive") == nil)
        _ = try stream.consume(#"data: {"choices":[],"prompt_filter_results":[]}"#)
        #expect(try stream.consume("") == nil)
        #expect(throws: CloudTextError.response) { try stream.consume("data: [DONE]") }
    }

    @Test func previewArrivesBeforeTheFullResponseAndUsesOneRequest() async throws {
        let gate = QwenModelTestGate()
        let transport = StreamingFixture(gate: gate)
        let previews = PreviewRecorder()
        var settings = CloudTextSettings()
        settings.enabled = true
        settings.openAIEndpoint = "https://test.openai.azure.com"
        settings.deployment = "fast-model"
        let job = Task {
            try await CloudTextService(transport: transport).process(
                "hello", settings: settings, openAIKey: "test-key", translatorKey: "",
                preferredLanguage: .english, onPreview: { await previews.record($0) }
            )
        }
        await gate.waitUntilEntered()
        #expect(await previews.values.first?.english == "Hello")
        #expect(await transport.requests == 1)
        await gate.open()
        let result = try await job.value
        #expect(result.english == "Hello world")
        #expect(result.chinese == "你好")
    }

    @Test func everyIncompleteEscapeRemainsAValidPreviewPrefix() {
        let json = #"{"english":"A \"quote\", \\ slash and \uD83D\uDE03","chinese":"中文\n下一行"}"#
        let complete = BilingualJSONPreview.parse(json)
        for count in 0...json.count {
            let preview = BilingualJSONPreview.parse(String(json.prefix(count)))
            #expect(complete.english.hasPrefix(preview.english))
            #expect(complete.chinese.hasPrefix(preview.chinese))
        }
    }

    @Test func excessiveStreamEventsFailRatherThanGrowWithoutBound() {
        var stream = ChatCompletionStreamDecoder()
        #expect(throws: CloudTextError.response) {
            try stream.consume("data: " + String(repeating: "x", count: 1_048_576))
        }
    }

    @Test func cancellationCannotReturnACompletedResult() async throws {
        let gate = QwenModelTestGate()
        let transport = StreamingFixture(gate: gate)
        var settings = CloudTextSettings()
        settings.enabled = true
        settings.openAIEndpoint = "https://test.openai.azure.com"
        settings.deployment = "fast-model"
        let task = Task {
            try await CloudTextService(transport: transport).process(
                "hello", settings: settings, openAIKey: "test-key", translatorKey: "",
                onPreview: { _ in }
            )
        }
        await gate.waitUntilEntered()
        task.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func qualityModeSelectsItsOwnDeployment() throws {
        var settings = CloudTextSettings()
        settings.openAIEndpoint = "https://test.openai.azure.com"
        settings.deployment = "speed-model"
        settings.qualityDeployment = "quality-model"
        settings.performanceMode = .quality
        let request = try CloudTextService().openAIRequest(input: "hello", settings: settings, key: "test-key")
        let data = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(payload["model"] as? String == "quality-model")
        settings.qualityDeployment = ""
        #expect(throws: (any Error).self) {
            try CloudTextService().openAIRequest(input: "hello", settings: settings, key: "test-key")
        }
    }

    @Test func oldSettingsDecodeWithoutChangingTheExistingDeployment() throws {
        var settings = CloudTextSettings()
        settings.deployment = "existing-model"
        let encoded = try JSONEncoder().encode(settings)
        var legacy = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy.removeValue(forKey: "performanceMode")
        legacy.removeValue(forKey: "qualityDeployment")
        let restored = try JSONDecoder().decode(
            CloudTextSettings.self, from: JSONSerialization.data(withJSONObject: legacy)
        )
        #expect(restored.performanceMode == .speed)
        #expect(restored.selectedDeployment == "existing-model")
        settings.qualityDeployment = "quality-model"
        settings.performanceMode = .quality
        #expect(settings.selectedDeployment == "quality-model")
    }
}

private actor PreviewRecorder {
    private(set) var values: [BilingualTextPreview] = []
    func record(_ value: BilingualTextPreview) { values.append(value) }
}

private actor StreamingFixture: CloudTextTransport {
    let gate: QwenModelTestGate
    private(set) var requests = 0
    init(gate: QwenModelTestGate) { self.gate = gate }
    func send(_ request: URLRequest) async throws -> Data {
        Issue.record("A streaming operation issued an extra non-streaming request.")
        throw CloudTextError.response
    }
    func stream(
        _ request: URLRequest, onDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        requests += 1
        let body = try #require(request.httpBody)
        let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(payload["stream"] as? Bool == true)
        await onDelta(#"{"english":"Hello"#)
        await gate.pause()
        await onDelta(#" world","chinese":"你好"}"#)
        return #"{"english":"Hello world","chinese":"你好"}"#
    }
}
