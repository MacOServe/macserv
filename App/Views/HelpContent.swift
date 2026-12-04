import Foundation

/// One help topic: a common task, as numbered steps with a few tips.
struct HelpTopic: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let intro: String
    let steps: [String]
    var tips: [String] = []
    var order = 0
    /// A screenshot in Help/images.
    var image: String?

    var imageURL: URL? {
        image.flatMap { HelpContent.folder?.appendingPathComponent("images/" + $0) }
    }
}

/// MacServ Help: the common tasks, written for people setting up a home or small-office server.
///
/// Each topic is a Markdown file in Help/ (the same files make the website's help pages):
/// front matter (title, symbol, order, and optionally requires: a feature, or app: the app it is about), an introduction,
/// numbered steps, and a "## Tips" list. Lines between `#if NAME` and `#endif` (with an optional
/// `#else`) are only for editions with that feature; see `Edition.conditions`.
enum HelpContent {
    static var folder: URL? { Bundle(for: ProfileCatalog.self).resourceURL?.appendingPathComponent("Help") }

    static let topics: [HelpTopic] = {
        guard let folder,
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return [] }
        return files.filter { $0.pathExtension == "md" }
            .compactMap { file in (try? String(contentsOf: file, encoding: .utf8)).flatMap { parse($0, id: file.deletingPathExtension().lastPathComponent) } }
            .sorted { $0.order < $1.order }
    }()

    /// Keeps the lines whose `#if` conditions hold.
    static func filter(_ text: String, conditions: Set<String>) -> [String] {
        var stack: [Bool] = []   // whether each open block's current branch is kept
        var kept: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("#if ") {
                stack.append(conditions.contains(String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespaces)))
            } else if trimmed == "#else", !stack.isEmpty {
                stack[stack.count - 1].toggle()
            } else if trimmed == "#endif", !stack.isEmpty {
                stack.removeLast()
            } else if !stack.contains(false) {
                kept.append(line)
            }
        }
        return kept
    }

    /// A topic from its Markdown file ("08-apps" → id "apps"), or nil if this edition doesn't have it.
    static func parse(_ text: String, id fileName: String, conditions: Set<String> = Edition.conditions,
                      allows: (String) -> Bool = Edition.allows) -> HelpTopic? {
        var lines = filter(text, conditions: conditions)
        var front: [String: String] = [:]
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") {
            for line in lines[1..<end] {
                guard let colon = line.firstIndex(of: ":") else { continue }
                front[String(line[..<colon])] = line[line.index(after: colon)...].trimmingCharacters(in: CharacterSet(charactersIn: " \""))
            }
            lines = Array(lines[(end + 1)...])
        }
        if let requires = front["requires"], !conditions.contains(requires) { return nil }
        if let app = front["app"], !allows(app) { return nil }
        var intro: [String] = [], steps: [String] = [], tips: [String] = []
        var inTips = false
        for line in lines {
            if line.hasPrefix("## ") { inTips = line.dropFirst(3).trimmingCharacters(in: .whitespaces) == "Tips"; continue }
            if let range = line.range(of: #"^[0-9]+\. "#, options: .regularExpression) {
                steps.append(String(line[range.upperBound...]))
            } else if line.hasPrefix("- ") {
                if inTips { tips.append(String(line.dropFirst(2))) }
            } else if !line.trimmingCharacters(in: .whitespaces).isEmpty, steps.isEmpty, !inTips {
                intro.append(line)
            }
        }
        let id = fileName.replacingOccurrences(of: #"^[0-9]+-"#, with: "", options: .regularExpression)
        return HelpTopic(id: id, title: front["title"] ?? id, symbol: front["symbol"] ?? "questionmark.circle",
                         intro: intro.joined(separator: "\n\n"), steps: steps, tips: tips, order: Int(front["order"] ?? "") ?? 99,
                         image: front["image"].flatMap { $0.range(of: #"^[a-z0-9-]+\.png$"#, options: .regularExpression) != nil ? $0 : nil })
    }
}
