import SwiftUI

struct ActivityView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            List(model.activity.entries) { entry in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(entry.date.formatted(date: .omitted, time: .standard))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Text(entry.source)
                        .foregroundStyle(.secondary)
                        .frame(width: 110, alignment: .leading)
                        .lineLimit(1)
                    Text(entry.text)
                        .foregroundStyle(entry.isError ? .red : .primary)
                        .textSelection(.enabled)
                }
                .font(.system(.callout, design: .monospaced))
                .id(entry.id)
            }
            .onChange(of: model.activity.entries.last?.id) { _, last in
                if let last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
        .navigationTitle("Activity")
        .toolbar {
            Button("Clear") { model.activity.clear() }
        }
    }
}
