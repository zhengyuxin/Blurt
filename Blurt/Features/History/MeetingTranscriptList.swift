import BlurtCore
import SwiftUI

struct MeetingTranscriptList: View {
    let record: MeetingTranscript
    let isActive: Bool
    var includeOriginalSegments = false

    private enum Anchor: Hashable { case latest }
    private struct FollowTarget: Equatable {
        let sessionID: MeetingTranscript.ID
        let segmentCount: Int
        let duplicateCount: Int
        let includeOriginalSegments: Bool
        let isActive: Bool
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if record.segments.isEmpty {
                            Text(isActive ? "Listening for speech…" : "No transcribed speech in this session.")
                                .foregroundStyle(.secondary).padding(.vertical, 30)
                        }
                        ForEach(record.presentationSegments(includeOriginals: includeOriginalSegments)) { segment in
                            VStack(alignment: .leading, spacing: 6) {
                                Text("\(sourceTime(segment.startSeconds)) · \(segment.source.title)")
                                    .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                Text(verbatim: segment.text).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.padding(12).blurtCard()
                        }
                    }
                    // Keep the bottom target out of the lazy rows' estimated geometry.
                    Color.clear.frame(height: 1).id(Anchor.latest)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: FollowTarget(
                sessionID: record.id, segmentCount: record.segments.count,
                duplicateCount: record.processing?.duplicates.count ?? 0,
                includeOriginalSegments: includeOriginalSegments, isActive: isActive
            ), initial: true) { previous, current in
                guard current.isActive || (previous.isActive && previous.sessionID == current.sessionID) else { return }
                scroll.scrollTo(Anchor.latest, anchor: .bottom)
            }
        }
        .id(record.id)
    }

    private func sourceTime(_ seconds: Double) -> String {
        let seconds = Int(seconds)
        return String(format: "%02d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}
