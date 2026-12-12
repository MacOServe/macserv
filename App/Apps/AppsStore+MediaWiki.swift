#if SYSTEM_SERVICES
import Foundation

/// Installs MediaWiki: like WordPress, a PHP website with its own MariaDB database, set up with
/// MediaWiki's command-line installer. If a step fails, what was made so far is removed again.
extension AppsStore {
    static let mediaWikiSteps = [
        "Check what MediaWiki needs",
        "Download MediaWiki and check its signature",
        "Unpack it into the website's folder",
        "Create its database",
        "Set up MediaWiki",
        "Create the website",
    ]

    func installMediaWiki(_ request: WordPressRequest, model: AppModel) async -> Bool {
        guard !isWorking, Edition.allows("mediawiki") else { return false }
        isWorking = true
        lastError = nil
        steps = Self.mediaWikiSteps.enumerated().map { Step(id: $0.offset, title: $0.element) }
        defer { isWorking = false }

        var createdFolder = false
        var database: (name: String, user: String)?
        var databasePassword = ""
        var release: MediaWikiRecipe.Release?

        do {
            guard let apache = model.controller(id: "apache"), let web = apache.module as? ApacheModule,
                  let phpController = model.controller(id: "php"), let php = phpController.module as? PHPModule,
                  let mariadbController = model.controller(id: "mariadb"), let mariadb = mariadbController.module as? MariaDBModule,
                  let prefix = model.homebrew.prefix else {
                throw MacServError("MacServ's Web, PHP and MariaDB are needed.")
            }
            let sqv = "\(prefix)/bin/sqv"
            var phpBinary = ""

            try await runStep(0) {
                try request.validate()
                guard apache.isPackageInstalled else { throw MacServError("Install Web first (Web › Install).") }
                guard phpController.isPackageInstalled, let version = php.settings.versions.first else { throw MacServError("Install PHP first (Web › PHP › Install).") }
                guard mariadbController.isRunning else { throw MacServError("Start MariaDB first: MediaWiki keeps its pages there.") }
                guard model.helper.isReady else { throw MacServError("MacServ's helper needs to be enabled.") }
                let names = ([web.settings.defaultSite] + web.settings.sites).flatMap { [$0.domainName] + $0.serverAliases }.map { $0.lowercased() }
                guard !names.contains(request.domain.lowercased()) else { throw MacServError("A website called \(request.domain) already exists.") }
                if FileManager.default.fileExists(atPath: request.folder),
                   !((try? FileManager.default.contentsOfDirectory(atPath: request.folder)) ?? []).filter({ !$0.hasPrefix(".") }).isEmpty {
                    throw MacServError("\(request.folder) already has files in it. Choose an empty or new folder.")
                }
                phpBinary = "\(prefix)/opt/\(version.formula)/bin/php"
                guard FileManager.default.isExecutableFile(atPath: phpBinary) else { throw MacServError("PHP (\(version.formula)) isn't installed properly: reinstall it in Web › PHP.") }
                // What MediaWiki can't run without.
                let modules = try await ProcessRunner.run(phpBinary, ["-m"], timeout: .seconds(30)).stdout.lowercased()
                    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                let missing = ["intl", "mbstring", "xml", "fileinfo", "iconv", "mysqli"].filter { !modules.contains($0) }
                guard missing.isEmpty else { throw MacServError("MediaWiki needs PHP's \(missing.joined(separator: ", ")) extension\(missing.count == 1 ? "" : "s"), which \(version.formula) doesn't have.") }
                if !FileManager.default.isExecutableFile(atPath: sqv) {
                    try await model.homebrew.install([MediaWikiRecipe.verifierFormula])
                }
            }

            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-mediawiki-\(UUID().uuidString.prefix(6))").path
            try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            defer { try? FileManager.default.removeItem(atPath: scratch) }
            let archive = "\(scratch)/mediawiki.tar.gz"

            try await runStep(1) {
                func fetch(_ url: String, to path: String? = nil, seconds: Int = 30) async throws -> String {
                    let arguments = ["-fsSL", "--proto", "=https", "--max-time", "\(seconds)"] + (path.map { ["-o", $0] } ?? []) + [url]
                    let result = try await ProcessRunner.run("/usr/bin/curl", arguments, timeout: .seconds(seconds + 10))
                    guard result.exitCode == 0 else { throw MacServError("Couldn't download \(url): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
                    return result.stdout
                }
                // The newest finished release, from the newest branch that has one.
                let branches = MediaWikiRecipe.branches(inIndex: try await fetch(MediaWikiRecipe.releasesURL))
                for branch in branches.prefix(3) where release == nil {
                    release = MediaWikiRecipe.newestRelease(inBranchIndex: try await fetch(MediaWikiRecipe.releasesURL + branch + "/"))
                }
                guard let release else { throw MacServError("Couldn't find MediaWiki's newest release.") }
                _ = try await fetch(release.archiveURL, to: archive, seconds: 900)
                _ = try await fetch(release.signatureURL, to: "\(scratch)/mediawiki.tar.gz.sig")
                _ = try await fetch(MediaWikiRecipe.keysURL, to: "\(scratch)/keys.txt")
                let check = try await ProcessRunner.run(sqv, ["--keyring", "\(scratch)/keys.txt", "--signature-file", "\(scratch)/mediawiki.tar.gz.sig", archive],
                                                        timeout: .seconds(120))
                let signer = check.stdout.split(separator: "\n").map(String.init).first(where: MediaWikiRecipe.isFingerprint)
                guard check.exitCode == 0, let signer else {
                    let reason = check.stderr.split(separator: "\n").prefix(3).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    throw MacServError("MediaWiki \(release.version) didn't pass the signature check, so it wasn't used. \(reason)")
                }
                activity.add("Apps", "MediaWiki \(release.version) is signed by MediaWiki release key \(signer).")
            }

            try await runStep(2) {
                if !FileManager.default.fileExists(atPath: request.folder) {
                    try FileManager.default.createDirectory(atPath: request.folder, withIntermediateDirectories: true)
                    createdFolder = true
                }
                let unpack = try await ProcessRunner.run("/usr/bin/tar", ["-xzf", archive, "-C", request.folder, "--strip-components=1"], timeout: .seconds(300))
                guard unpack.exitCode == 0 else { throw MacServError("Couldn't unpack MediaWiki: \(unpack.stderr)") }
            }

            try await runStep(3) {
                let taken = Set(((try? await mariadb.databases(in: model.context)) ?? []).map(\.name))
                let name = MediaWikiRecipe.databaseName(for: request.domain, taken: taken)
                guard let credentials = try await mariadb.createDatabase(name, withUser: true, in: model.context) else {
                    throw MacServError("The database user wasn't created.")
                }
                database = (name, credentials.user)
                databasePassword = credentials.password
            }

            let https = model.certificates.readyCertificates.first { model.certificates.info[$0.id]?.covers(request.domain) == true }
            let url = "\(https == nil ? "http" : "https")://\(request.domain)"
            try await runStep(4) {
                // The passwords go to the installer in files only you can read, deleted straight after.
                let databaseFile = "\(scratch)/db", adminFile = "\(scratch)/admin"
                for (path, secret) in [(databaseFile, databasePassword), (adminFile, request.adminPassword)] {
                    guard FileManager.default.createFile(atPath: path, contents: Data(secret.utf8), attributes: [.posixPermissions: 0o600]) else {
                        throw MacServError("Couldn't prepare MediaWiki's installer.")
                    }
                }
                defer { for path in [databaseFile, adminFile] { try? FileManager.default.removeItem(atPath: path) } }
                let arguments = MediaWikiRecipe.installArguments(folder: request.folder, request: request, siteURL: url, database: database!.name,
                                                                 user: database!.user, socket: MariaDBPaths.socket,
                                                                 databasePasswordFile: databaseFile, adminPasswordFile: adminFile)
                let install = try await ProcessRunner.run(phpBinary, arguments, environment: Homebrew.environment, timeout: .seconds(600))
                guard install.exitCode == 0, FileManager.default.fileExists(atPath: "\(request.folder)/LocalSettings.php") else {
                    let output = WordPressRequest.redact(install.combinedOutput, secrets: [request.adminPassword, databasePassword])
                    throw MacServError("MediaWiki couldn't be set up: \(output.suffix(800))")
                }
                // A wiki on the internet gets spam: only people with accounts edit, and only
                // administrators make accounts. Reading stays open.
                let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: "\(request.folder)/LocalSettings.php"))
                try handle.seekToEnd()
                try handle.write(contentsOf: Data(MediaWikiRecipe.localSettingsAdditions.utf8))
                try handle.close()
            }

            var site = WebSite()
            try await runStep(5) {
                if request.testOnThisMac { try await self.applyTestAddresses(adding: request.domain, model: model) }
                site.domainName = request.domain
                site.documentRoot = request.folder
                site.directoryIndex = ["index.php", "index.html"]
                site.phpVersion = php.settings.versions.first!.formula
                site.phpIsolated = true
                site.allowOverrides = true
                if let https {
                    site.https = true
                    site.certificateID = https.id
                    site.redirectToHTTPS = true
                }
                try await model.addWebsite(site)
            }

            let version = (try? String(contentsOfFile: "\(request.folder)/includes/Defines.php", encoding: .utf8))
                .flatMap(MediaWikiRecipe.installedVersion) ?? release?.version ?? ""
            installed.append(InstalledApp(appID: "mediawiki", name: request.title, domain: request.domain, folder: request.folder,
                                          websiteID: site.id, database: database?.name ?? "", databaseUser: database?.user ?? "",
                                          url: url + "/", adminURL: url + "/index.php?title=Special:SpecialPages", installedVersion: version,
                                          testOnThisMac: request.testOnThisMac ? true : nil))
            try save()
            activity.add("Apps", "Installed MediaWiki \(version) at \(url).")
            return true
        } catch {
            lastError = error.localizedDescription
            activity.add("Apps", "MediaWiki wasn't installed: \(error.localizedDescription)", isError: true)
            if let database, let mariadb = model.controller(id: "mariadb")?.module as? MariaDBModule {
                try? await mariadb.dropDatabase(database.name, in: model.context)
                if let user = (try? await mariadb.users(in: model.context))?.first(where: { $0.name == database.user }) {
                    try? await mariadb.dropUser(user, in: model.context)
                }
            }
            if createdFolder { try? FileManager.default.removeItem(atPath: request.folder) }
            if request.testOnThisMac { try? await applyTestAddresses(model: model) }
            return false
        }
    }
}
#endif
