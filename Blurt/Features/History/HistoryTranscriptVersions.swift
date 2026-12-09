import BlurtCore
import SwiftUI

struct HistoryTranscriptVersions: View {
    let record: TranscriptRecord
    let onCopy: (DictationResultVariant) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(DictationResultVariant.allCases, id: \.self) { variant in
                if let text = record.text(for: variant) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(variant.preferenceTitle).font(.headline)
                            Spacer()
                            Button { onCopy(variant) } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                            }
                            .accessibilityLabel("Copy \(variant.preferenceTitle)")
                        }
                        Text(verbatim: text)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .padding(14)
                    .blurtCard()
                }
            }
            if record.polished == nil {
                Text("No polished or translated versions were saved for this record.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
