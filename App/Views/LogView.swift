import SwiftUI

/// Shows the end of a log file and keeps it up to date.
struct LogView: View {
    let paths: [String]
    @State private var selectedPath: String?
    @State private var text = ""
    @State private var follow = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Log", selection: $selectedPath) {
                    ForEach(paths, id: \.self) { path in
                        Text((path as NSString).lastPathComponent).tag(Optional(path))
                    }
                }
                .frame(maxWidth: 420)
                Toggle("Follow", isOn: $follow)
                Spacer()
                Button("Show in Finder") {
                    if let selectedPath {
                        NSWorkspace.shared.selectFile(selectedPath, inFileViewerRootedAtPath: "")
                    }
                }
                .disabled(selectedPath.map { !FileManager.default.fileExists(atPath: $0) } ?? true)
            }
            .padding(8)
            Divider()
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    Text(text.isEmpty ? "No log entries yet." : text)
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .onChange(of: text) {
                    if follow { proxy.scrollTo("end", anchor: .bottomLeading) }
                }
            }
        }
        .onAppear {
            if selectedPath == nil { selectedPath = paths.first }
        }
        .task(id: selectedPath) {
            while !Task.isCancelled {
                if let selectedPath {
                    let latest = await Self.tail(selectedPath)
                    if latest != text { text = latest }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// The last `maxBytes` of the file, starting at a line boundary.
    nonisolated static func tail(_ path: String, maxBytes: UInt64 = 128 * 1024) async -> String {
        guard let handle = FileHandle(forReadingAtPath: path) else { return "" }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return "" }
        let start = size > maxBytes ? size - maxBytes : 0
        try? handle.seek(toOffset: start)
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let firstNewline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstNewline)...])
        }
        return text
    }
}
