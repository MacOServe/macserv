import Foundation
import Testing

struct AppsTests {
    private func request() -> WordPressRequest {
        var request = WordPressRequest()
        request.domain = "blog.example.com"
        request.title = "My Blog"
        request.adminUser = "alex"
        request.adminEmail = "alex@example.com"
        request.adminPassword = "a long enough password"
        request.folder = WordPressRequest.defaultFolder(for: request.domain)
        return request
    }

    @Test func validatesRequests() throws {
        try request().validate()
        #expect(request().folder == "/Users/Shared/Sites/blog.example.com")
        var r = request(); r.domain = "not a domain"
        #expect(throws: MacServError.self) { try r.validate() }
        r = request(); r.adminPassword = "short"
        #expect(throws: MacServError.self) { try r.validate() }
        r = request(); r.adminUser = "alex; drop"
        #expect(throws: MacServError.self) { try r.validate() }
        r = request(); r.folder = "/Library/WebServer/blog"
        #expect(throws: MacServError.self) { try r.validate() }
    }

    @Test func databaseNames() {
        #expect(WordPressRequest.databaseName(for: "blog.example.com", taken: []) == "wp_blog_example_com")
        #expect(WordPressRequest.databaseName(for: "blog.example.com", taken: ["wp_blog_example_com"]) == "wp_blog_example_com_2")
        let long = WordPressRequest.databaseName(for: String(repeating: "a", count: 200) + ".com", taken: [])
        #expect(long.count <= 64)
        try? MariaDBSQL.validate(database: long)
    }

    @Test func secretsAreRedacted() {
        // WP-CLI repeats the command with the passwords filled in.
        let output = "wp core install --title='Blog' --admin_password='a long enough password'\nError: something"
        let redacted = WordPressRequest.redact(output, secrets: ["a long enough password", ""])
        #expect(!redacted.contains("a long enough password"))
        #expect(redacted.contains("Error: something"))
    }

    @Test func htaccessWebsitesLoadRewrite() {
        var site = WebSite()
        site.allowOverrides = true
        #expect(site.requiredModules(processingModel: .event).contains("rewrite"))
    }

    @Test(.everyApp) func catalog() {
        #expect(AppDefinition.catalog.first { $0.id == "wordpress" }?.isAvailable == true)
        #expect(Set(AppDefinition.catalog.map(\.id)).count == AppDefinition.catalog.count)
    }
}
