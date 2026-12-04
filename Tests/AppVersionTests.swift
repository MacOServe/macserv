import Testing
import Foundation

struct AppVersionTests {
    private func v(_ text: String) -> AppVersion { AppVersion(text)! }

    @Test func parsesVersionsAndTags() {
        #expect(v("v0.9.0-beta.1").numbers == [0, 9, 0])
        #expect(v("0.9.0-beta.1").prerelease == ["beta", "1"])
        #expect(v("1.2").numbers == [1, 2])
        #expect(v("0.9.0-beta.2").description == "0.9.0 beta 2")
        for bad in ["", "beta", "1..2", "1.2-", "1.2-beta..1", "1.x", "1.2-be ta"] {
            #expect(AppVersion(bad) == nil, "\(bad)")
        }
    }

    @Test func ordersLikeSemanticVersions() {
        #expect(v("0.9.0-beta.1") < v("0.9.0-beta.2"))
        #expect(v("0.9.0-beta.9") < v("0.9.0-beta.10"))
        #expect(v("0.9.0-beta.2") < v("0.9.0"))
        #expect(v("0.9.0-alpha") < v("0.9.0-beta"))
        #expect(v("0.9.0-beta") < v("0.9.0-beta.1"))
        #expect(v("0.9.0") < v("0.9.1-beta.1"))
        #expect(v("0.9.10") > v("0.9.9"))
        #expect(v("1.0") == v("1.0.0"))
        #expect(!(v("0.9.0") < v("0.9.0")))
    }

    private func release(_ tag: String, prerelease: Bool = false, draft: Bool = false) -> AppRelease {
        AppRelease(tagName: tag, htmlURL: "https://github.com/MacOServe/macserv/releases/tag/\(tag)", isPrerelease: prerelease, isDraft: draft)
    }

    @Test func offersTheNewestSuitableRelease() {
        let releases = [
            release("v0.9.0-beta.1", prerelease: true),
            release("v0.9.0-beta.2", prerelease: true),
            release("v0.9.0-beta.3", prerelease: true, draft: true),
            release("not-a-version"),
        ]
        #expect(AppRelease.newest(in: releases, after: v("0.9.0-beta.1"))?.tagName == "v0.9.0-beta.2")
        #expect(AppRelease.newest(in: releases, after: v("0.9.0-beta.2")) == nil)
        // Someone on a release isn't offered betas.
        #expect(AppRelease.newest(in: releases + [release("v0.9.1-beta.1", prerelease: true)], after: v("0.9.0")) == nil)
        #expect(AppRelease.newest(in: releases + [release("v0.9.0")], after: v("0.9.0-beta.2"))?.tagName == "v0.9.0")
        #expect(AppRelease.newest(in: releases + [release("v1.0.0"), release("v0.9.5")], after: v("0.9.0"))?.tagName == "v1.0.0")
    }

    @Test func readsGitHubsReleases() throws {
        let json = #"[{"tag_name":"v0.9.0-beta.1","html_url":"https://github.com/MacOServe/macserv/releases/tag/v0.9.0-beta.1","prerelease":true,"draft":false,"name":"MacServ 0.9.0 beta 1"}]"#
        let releases = try JSONDecoder().decode([AppRelease].self, from: Data(json.utf8))
        #expect(releases == [release("v0.9.0-beta.1", prerelease: true)])
    }
}
