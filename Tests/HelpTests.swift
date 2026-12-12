import Foundation
import Testing

struct HelpTests {
    static var files: [(String, String)] {
        let folder = Bundle(for: ProfileCatalog.self).resourceURL!.appendingPathComponent("Help")
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }
            .map { ($0.deletingPathExtension().lastPathComponent, (try? String(contentsOf: $0, encoding: .utf8)) ?? "") }
    }

    @Test func everyTopicReads() {
        let all: Set<String> = ["SYSTEM_SERVICES", "SIGN_IN", "TEST_ADDRESSES", "DNS_SERVER", "DASHBOARD", "ALL_APPS", "COMMUNITY_APPS"]
        #expect(Self.files.count >= (Edition.approvedApps == nil ? 18 : 10))
        for (name, text) in Self.files {
            let topic = HelpContent.parse(text, id: name, conditions: all)
            #expect(topic != nil && topic?.steps.isEmpty == false && topic?.intro.isEmpty == false && topic?.title != topic?.id, "\(name)")
        }
        #expect(HelpContent.topics.first?.id == "start")
        // Every screenshot a topic names is there.
        for topic in HelpContent.topics where topic.image != nil {
            #expect(topic.imageURL.map { FileManager.default.fileExists(atPath: $0.path) } == true, "\(topic.id)")
        }
    }

    @Test func fencesFollowTheEdition() {
        let text = "a\n#if X\nb\n#if Y\nc\n#else\nd\n#endif\n#else\ne\n#endif\nf"
        #expect(HelpContent.filter(text, conditions: ["X", "Y"]) == ["a", "b", "c", "f"])
        #expect(HelpContent.filter(text, conditions: ["X"]) == ["a", "b", "d", "f"])
        #expect(HelpContent.filter(text, conditions: []) == ["a", "e", "f"])
    }

    /// An edition with just the shared features says nothing about the ones it doesn't have.
    @Test func cutDownHelpLeavesOutRemovedFeatures() {
        var shown: [String] = []
        for (name, text) in Self.files {
            guard let topic = HelpContent.parse(text, id: name, conditions: [], allows: { $0 == "docmost" }) else { continue }
            shown += [topic.title, topic.intro] + topic.steps + topic.tips
        }
        #expect(!shown.isEmpty)
        for word in ["Sign-in", "Authelia", "AdGuard", "home.localhost", "Just on this Mac", "Community", "docker-compose", "Jellyfin", "Immich", "Install WordPress"] {
            #expect(!shown.contains { $0.contains(word) }, "\(word)")
        }
    }
}
