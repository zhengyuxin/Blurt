import SwiftUI

struct LiveTranscriptPreview: View {
    @Bindable var model: BlurtModel
    var compact = false

    private let explanation = "Read-only preview. Earlier words may be revised; editing and Copy become available after final recognition."

    var body: some View {
        if model.isShowingLiveDraft {
            Group {
                VStack(alignment: .leading, spacing: compact ? 6 : 10) {
                    HStack(spacing: 4) {
                        Label(compact ? "Live draft" : "Live draft - may change", systemImage: "waveform")
                            .font(compact ? .subheadline.weight(.semibold) : .headline)
                        if compact {
                            SettingsInfoButton(title: "Live draft", message: explanation)
                        }
                    }
                    ScrollViewReader { scroll in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: model.liveDraft ?? placeholder)
                                    .foregroundStyle(model.liveDraft == nil ? Color.secondary : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Color.clear.frame(height: 1).id("draftEnd")
                            }
                            .padding(compact ? 2 : 6)
                        }
                        .frame(minHeight: compact ? 60 : 100, maxHeight: compact ? 120 : 220)
                        .onChange(of: model.liveDraft) {
                            scroll.scrollTo("draftEnd", anchor: .bottom)
                        }
                    }
                    .accessibilityIdentifier("liveTranscriptPreview")
                    if let warning = model.livePreviewNotice {
                        Text(warning).font(.caption).foregroundStyle(.orange)
                    }
                    if !compact {
                        Text(explanation)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(compact ? 10 : 12)
                .blurtCard()
            }
        }
    }

    private var placeholder: String {
        if compact { return model.isRecording ? "Listening..." : "Finishing recognition..." }
        return model.isRecording ? "Listening and preparing the first draft..."
            : "Finishing recognition; no draft is available yet."
    }
}
