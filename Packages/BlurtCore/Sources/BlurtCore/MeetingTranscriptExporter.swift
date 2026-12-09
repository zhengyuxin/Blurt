import Foundation

public enum MeetingExportFormat: String, CaseIterable, Sendable {
    case plainText, markdown, srt

    public var title: String {
        switch self {
        case .plainText: "Plain text (.txt)"
        case .markdown: "Markdown (.md)"
        case .srt: "SRT (.srt)"
        }
    }

    public var fileExtension: String {
        switch self {
        case .plainText: "txt"
        case .markdown: "md"
        case .srt: "srt"
        }
    }
}

public struct MeetingExportOptions: Sendable {
    public var format: MeetingExportFormat
    public var includeTimestamps: Bool
    public var includeAudioSources: Bool
    public var includeOriginalSegments: Bool

    public init(
        format: MeetingExportFormat = .plainText,
        includeTimestamps: Bool = true, includeAudioSources: Bool = true,
        includeOriginalSegments: Bool = false
    ) {
        self.format = format
        self.includeTimestamps = includeTimestamps
        self.includeAudioSources = includeAudioSources
        self.includeOriginalSegments = includeOriginalSegments
    }
}

public enum MeetingTranscriptExporter {
    public static func render(_ record: MeetingTranscript, options: MeetingExportOptions) throws -> String {
        guard !record.segments.isEmpty else { throw Failure.noText }
        for segment in record.segments {
            guard !segment.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.noText }
            guard segment.startSeconds.isFinite, segment.endSeconds.isFinite,
                  segment.startSeconds >= 0, segment.endSeconds >= segment.startSeconds else {
                throw Failure.invalidTiming
            }
            _ = try milliseconds(segment.startSeconds)
            _ = try milliseconds(segment.endSeconds)
        }
        let segments = record.presentationSegments(
            includeOriginals: options.includeOriginalSegments, grouped: options.format != .srt
        )
        if options.format == .srt {
            return try segments.enumerated().map { index, segment in
                let start = try milliseconds(segment.startSeconds)
                let end = try milliseconds(segment.endSeconds)
                guard end > start else { throw Failure.invalidTiming }
                let text = normalized(segment.text).components(separatedBy: "\n")
                    .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    .joined(separator: "\n")
                    .replacingOccurrences(of: "&", with: "&amp;")
                    .replacingOccurrences(of: "<", with: "&lt;")
                    .replacingOccurrences(of: ">", with: "&gt;")
                let source = options.includeAudioSources ? "[\(segment.source.title)] " : ""
                return "\(index + 1)\n\(timestamp(start, milliseconds: true)) --> \(timestamp(end, milliseconds: true))\n\(source)\(text)"
            }.joined(separator: "\n\n") + "\n\n"
        }
        let paragraphs = try segments.map { segment in
            var labels: [String] = []
            if options.includeTimestamps {
                labels.append("[\(timestamp(try milliseconds(segment.startSeconds), milliseconds: false))]")
            }
            if options.includeAudioSources { labels.append("[\(segment.source.title)]") }
            let text = normalized(segment.text)
            if options.format == .markdown {
                let heading = labels.isEmpty ? "" : "**\(escapeMarkdown(labels.joined(separator: " ")))**\n\n"
                return heading + text.components(separatedBy: "\n").map(escapeMarkdown).joined(separator: "  \n")
            }
            return (labels.isEmpty ? "" : labels.joined(separator: " ") + "\n") + text
        }
        return (options.format == .markdown ? "# Transcript\n\n" : "") + paragraphs.joined(separator: "\n\n") + "\n"
    }

    private static func normalized(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    private static func escapeMarkdown(_ text: String) -> String {
        text.reduce(into: "") { result, character in
            if "\\`*_{}[]<>()#+-.!|>&".contains(character) { result.append("\\") }
            result.append(character)
        }
    }

    private static func milliseconds(_ seconds: Double) throws -> Int64 {
        let value = (seconds * 1000).rounded()
        guard value.isFinite, value >= 0, value < Double(Int64.max) else { throw Failure.invalidTiming }
        return Int64(value)
    }

    private static func timestamp(_ value: Int64, milliseconds: Bool) -> String {
        let seconds = value / 1000
        let clock = String(format: "%02lld:%02lld:%02lld", seconds / 3600, seconds / 60 % 60, seconds % 60)
        return milliseconds ? clock + String(format: ",%03lld", value % 1000) : clock
    }

    public enum Failure: Error, LocalizedError, Equatable {
        case noText, invalidTiming

        public var errorDescription: String? {
            switch self {
            case .noText: "There is no transcribed text to export."
            case .invalidTiming:
                "The transcript contains invalid timing. SRT requires each segment to have a positive duration at millisecond precision."
            }
        }
    }
}
