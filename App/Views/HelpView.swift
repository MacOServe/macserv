import SwiftUI

struct HelpView: View {
    @State private var selection: HelpTopic.ID? = HelpContent.topics.first?.id
    @State private var search = ""

    private var shown: [HelpTopic] {
        guard !search.isEmpty else { return HelpContent.topics }
        return HelpContent.topics.filter { topic in
            ([topic.title, topic.intro] + topic.steps + topic.tips).contains { $0.localizedCaseInsensitiveContains(search) }
        }
    }

    var body: some View {
        NavigationSplitView {
            List(shown, selection: $selection) { topic in
                Label(topic.title, systemImage: topic.symbol).tag(topic.id)
            }
            .searchable(text: $search, placement: .sidebar, prompt: "Search help")
            .navigationSplitViewColumnWidth(min: 220, ideal: 240)
        } detail: {
            if let topic = HelpContent.topics.first(where: { $0.id == selection }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Label(topic.title, systemImage: topic.symbol).font(.largeTitle.bold())
                        Text(markdown(topic.intro)).font(.title3).foregroundStyle(.secondary)
                        if let url = topic.imageURL, let picture = NSImage(contentsOf: url) {
                            Image(nsImage: picture)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .shadow(radius: 3, y: 1)
                                .accessibilityLabel("\(topic.title) in MacServ")
                        }
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(topic.steps.enumerated()), id: \.offset) { index, step in
                                HStack(alignment: .firstTextBaseline, spacing: 10) {
                                    Text("\(index + 1)").font(.headline.monospacedDigit()).frame(width: 22, alignment: .trailing)
                                    Text(markdown(step))
                                }
                            }
                        }
                        if !topic.tips.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Tips").font(.headline)
                                ForEach(topic.tips, id: \.self) { tip in
                                    Label { Text(markdown(tip)) } icon: { Image(systemName: "lightbulb").foregroundStyle(.secondary) }
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
                        }
                    }
                    .padding(28)
                    .frame(maxWidth: 680, alignment: .leading)
                    .textSelection(.enabled)
                }
            } else {
                ContentUnavailableView("Choose a topic", systemImage: "questionmark.circle")
            }
        }
        .frame(minWidth: 760, minHeight: 520)
    }

    private func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
