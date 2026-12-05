import SwiftUI
import TwigCore

struct TagDetailsView: View {
    let tag: TagRef
    let directory: URL
    @State private var details: TagDetails?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(tag.name, systemImage: "tag").font(.title2.bold())
            if let details {
                LabeledContent("Kind", value: details.annotated ? "Annotated tag" : "Lightweight tag")
                LabeledContent("Target " + details.targetType, value: details.target)
                if details.annotated {
                    LabeledContent("Tag object", value: details.sha)
                    LabeledContent("Tagger", value: details.tagger + " <" + details.email + ">")
                    LabeledContent("Date", value: details.date)
                    if !details.message.isEmpty {
                        Divider()
                        ScrollView { Text(verbatim: details.message).frame(maxWidth: .infinity, alignment: .leading) }
                            .frame(maxHeight: 200)
                    }
                }
            } else if let failure { Text(failure).foregroundStyle(.secondary) }
            else { ProgressView().controlSize(.small) }
            Divider()
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .textSelection(.enabled)
        .padding(20)
        .frame(width: 570)
        .task(id: tag) {
            do { details = try await TagDetails.load(tag, in: directory) }
            catch { failure = error.localizedDescription }
        }
    }
}
