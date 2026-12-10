import Foundation
import Testing

/// Folders chosen in the installer, and values read from an app's log.
struct ProfileFolderTests {
    static let library = """
        schema: 1
        id: shelf
        name: Shelf
        summary: Audiobooks.
        container:
          image: docker.io/example/shelf:1
          port: 80
          folders:
            - { name: config, path: /config }
            - { name: books, path: /books, choose: Audiobooks, read_only: true }
          log_value: { label: Temporary password, pattern: "temporary password[^:]*: (\\\\S+)" }
        """

    @Test func decodesChoosableFoldersAndLogValue() throws {
        let profile = try AppProfile.decode(Self.library)
        #expect(try AppProfile.decode(profile.encoded()) == profile)
        let definition = profile.definition(source: .mine)
        #expect(definition.choosableFolders == [.init(name: "books", label: "Audiobooks", readOnly: true)])
        #expect(profile.recipe.logValue?.label == "Temporary password")
        #expect(profile.recipe.logValue?.seconds == 60)
    }

    @Test func mountsAChosenFolderOrTheAppsOwn() throws {
        let recipe = try AppProfile.decode(Self.library).recipe
        var services = AppRecipes.ContainerServices()
        services.folder = "/Users/Shared/Apps/books.test"
        var request = AppRequest()
        let fresh = AppRecipes.container(appID: "shelf", recipe: recipe, siteURL: "https://books.test", request: request,
                                         others: [], excludingPorts: [], services: services)
        let books = try #require(fresh.mounts.first { $0.containerPath == "/books" })
        #expect(books.hostPath == "/Users/Shared/Apps/books.test/books" && !books.readOnly)

        request.folders = ["books": "/Volumes/Media/Audiobooks"]
        let chosen = AppRecipes.container(appID: "shelf", recipe: recipe, siteURL: "https://books.test", request: request,
                                          others: [], excludingPorts: [], services: services)
        let mount = try #require(chosen.mounts.first { $0.containerPath == "/books" })
        #expect(mount.hostPath == "/Volumes/Media/Audiobooks" && mount.readOnly)
        #expect(chosen.mounts.first { $0.containerPath == "/config" }?.hostPath == "/Users/Shared/Apps/books.test/config")
        #expect(chosen.createArguments(envFile: nil).contains("type=bind,source=/Volumes/Media/Audiobooks,target=/books,readonly"))
    }

    @Test func checksChosenFolders() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let made = home + "/macserv-folder-test-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: made, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: made) }
        #expect(throws: Never.self) { try AppRequest.checkChosenFolder(made, label: "Books") }
        for bad in ["/", "/etc", "/Users", "/Users/Shared", home + "/Library/Mail", "/System/Library", home + "/a,b", "relative/path", made + "/missing"] {
            #expect(throws: MacServError.self, "\(bad)") { try AppRequest.checkChosenFolder(bad, label: "Books") }
        }
    }

    @Test func refusesFoldersAndLogValuesItCantUse() {
        func refused(_ change: (inout String) -> Void) -> Bool {
            var text = Self.library
            change(&text)
            return (try? AppProfile.decode(text)) == nil
        }
        #expect(refused { $0 = $0.replacingOccurrences(of: "name: books", with: "name: \"\"") })
        #expect(refused { $0 = $0.replacingOccurrences(of: "choose: Audiobooks, ", with: "") })   // read_only without choose
        #expect(refused { $0 = $0.replacingOccurrences(of: "(\\\\S+)", with: "\\\\S+") })        // no group
        #expect(refused { $0 = $0.replacingOccurrences(of: "(\\\\S+)", with: "([") })            // not a regex
        #expect(refused { $0 += "\n  volumes:\n    - { name: data, path: /data, choose: Data }" })
    }

    @Test func findsTheNewestValueInALog() {
        let log = """
            [init] starting
            The WebUI administrator username is: admin
            The WebUI administrator password was not set. A temporary password is provided for this session: OLDone1
            restarting
            A temporary password is provided for this session: Ab3dEf9h
            """
        #expect(AppRecipes.logValue("temporary password[^:]*: (\\S+)", in: log) == "Ab3dEf9h")
        #expect(AppRecipes.logValue("missing: (\\S+)", in: log) == nil)
        #expect(AppRecipes.logValue("(", in: log) == nil)
    }

    @Test func validatesChosenFoldersAgainstTheApp() throws {
        let definition = try AppProfile.decode(Self.library).definition(source: .mine)
        var request = AppRequest()
        request.appID = "shelf"
        request.domain = "books.example.com"
        request.folders = ["config": "/Users/Shared"]
        #expect(throws: MacServError.self) { try request.validate(definition) }
    }
}
