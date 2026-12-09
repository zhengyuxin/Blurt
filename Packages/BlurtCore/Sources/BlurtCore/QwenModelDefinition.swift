import Foundation

public enum QwenModelID: String, CaseIterable, Identifiable, Codable, Sendable {
    case qwen06B
    case qwen17B

    public var id: String { rawValue }

    public var definition: QwenModelDefinition {
        switch self {
        case .qwen06B: QwenModelDefinition.small
        case .qwen17B: QwenModelDefinition.large
        }
    }
}

public struct QwenModelDefinition: Sendable {
    public let id: QwenModelID
    public let name: String
    public let repository: String
    public let revision: String
    public let files: [QwenModelFile]

    public var downloadBytes: Int64 {
        files.reduce(0) { $0 + $1.byteCount }
    }

    public var modelIdentifier: String {
        "qwen3-asr:mlx-4bit:\(repository)@\(revision)"
    }

    private static let tokenizerFiles = [
        QwenModelFile(
            name: "tokenizer_config.json", byteCount: 12_487,
            sha256: "4942d005604266809309cabc9f4e9cb89ce855d59b14681fdc0e1cc62ea26c4c"
        ),
        QwenModelFile(
            name: "vocab.json", byteCount: 2_776_833,
            sha256: "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"
        ),
        QwenModelFile(
            name: "merges.txt", byteCount: 1_671_853,
            sha256: "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"
        ),
        QwenModelFile(
            name: "preprocessor_config.json", byteCount: 330,
            sha256: "45e120a4eda2c20c5d7f2ea9354e63536bf35e27aa573fb7cdf78017b378770d"
        ),
        QwenModelFile(
            name: "generation_config.json", byteCount: 142,
            sha256: "1da527824d81e07118facff437e03f2e24a23311e3bdeb2368973fe77e5f275c"
        ),
        QwenModelFile(
            name: "chat_template.json", byteCount: 1_161,
            sha256: "75a8cfca24f00de72d796fbfed6858fc9614ef3dabd8696684cc3bc03a9c58ff"
        )
    ]

    fileprivate static let small = Self(
        id: .qwen06B,
        name: "Qwen3-ASR-0.6B (MLX 4-bit)",
        repository: "mlx-community/Qwen3-ASR-0.6B-4bit",
        revision: "313d850181767edf09f00a9c289becca70e58cd0",
        files: [
            QwenModelFile(
                name: "config.json", byteCount: 7_187,
                sha256: "923618cf5ca452fda0253a6be5c1a17f94a2e4851d3b98beb45848565587bd72"
            )
        ] + tokenizerFiles + [
            QwenModelFile(
                name: "model.safetensors.index.json", byteCount: 71_814,
                sha256: "e3bb80ef0fd42a5be07b04e90c97d60460bbde8af3531e0bfe9100a61404d81a"
            ),
            QwenModelFile(
                name: "model.safetensors", byteCount: 708_236_945,
                sha256: "70c7e67e588062adce4f10796e47ad42ead51c6671eda61a0987eae38ca95ddf"
            )
        ]
    )

    fileprivate static let large = Self(
        id: .qwen17B,
        name: "Qwen3-ASR-1.7B (MLX 4-bit)",
        repository: "mlx-community/Qwen3-ASR-1.7B-4bit",
        revision: "78a389c776a5483b2d0d4ea5494e11012e0d6159",
        files: [
            QwenModelFile(
                name: "config.json", byteCount: 7_188,
                sha256: "539c6c9d482349066e2e740241e39896f3bf4de0866c245f6539c85dbb19d93c"
            )
        ] + tokenizerFiles + [
            QwenModelFile(
                name: "model.safetensors.index.json", byteCount: 78_968,
                sha256: "2612ab715223843b3dec0742737bc85f50914ca1484ade45955f99b4e012f2bb"
            ),
            QwenModelFile(
                name: "model.safetensors", byteCount: 1_603_081_617,
                sha256: "9848eaf7a5c1589c671b35035ac27b72e248dd0c604eacae547e7e403d29db45"
            )
        ]
    )
}

public struct QwenModelFile: Sendable {
    public let name: String
    public let byteCount: Int64
    public let sha256: String
}

public struct QwenModelAvailability: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case missing
        case preparing
        case installed
        case invalid
    }

    public let state: State
    public let detail: String
    public let directory: URL?

    public init(state: State, detail: String, directory: URL?) {
        self.state = state
        self.detail = detail
        self.directory = directory
    }

    public var isReady: Bool { state == .installed && directory != nil }
}

public enum QwenModelStoreError: Error, Equatable, Sendable, LocalizedError {
    case invalidRoot
    case unsafePath
    case notInstalled
    case invalidInstallation
    case preparationInProgress
    case sizeMismatch(String)
    case checksumMismatch(String)
    case storageFailure
    case cleanupFailed
    case downloadFailed
    case untrustedDownloadURL
    case unexpectedResponse
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidRoot:
            "Qwen models require a local, non-root application-owned directory."
        case .unsafePath:
            "The Qwen model location contains a link, an unexpected file, or an unsafe directory."
        case .notInstalled:
            "This Qwen model is not installed. Explicitly download it from Models before use."
        case .invalidInstallation:
            "The Qwen installation is incomplete, changed, or from a different pinned revision. Download it again."
        case .preparationInProgress:
            "Another Qwen model preparation is still active. Cancel it or wait for it to finish."
        case .sizeMismatch(let name):
            "The downloaded Qwen file \(name) has an incorrect byte count. Retry the download explicitly."
        case .checksumMismatch(let name):
            "The Qwen file \(name) failed its SHA-256 integrity check. Retry the download explicitly."
        case .storageFailure:
            "The local Qwen model files could not be read or written. Check available storage and the model directory."
        case .cleanupFailed:
            "Qwen preparation stopped, but its staging files could not be completely removed."
        case .downloadFailed:
            "The public Qwen model download failed. Check the connection and retry explicitly."
        case .untrustedDownloadURL:
            "The Qwen download was blocked because its destination was not a trusted public HTTPS host."
        case .unexpectedResponse:
            "The public Qwen download returned an unexpected response."
        case .httpStatus(let status):
            "The public Qwen download failed with HTTP status \(status). Retry explicitly."
        }
    }
}
