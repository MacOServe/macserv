import Foundation

/// An app MacServ can set up, and how.
struct AppDefinition: Identifiable, Sendable {
    enum Kind: Sendable {
        /// Runs on this Mac with Web, PHP and MariaDB.
        case nativePHP
        /// A Homebrew package run as a service.
        case homebrewService
        /// A Linux container behind a proxy website.
        case container
        /// A Mac app (from Homebrew) that runs while you're logged in, behind a proxy website.
        case macApp
    }

    /// What the installer asks for, besides the address.
    enum Field: Sendable { case title, adminUser, adminEmail, adminPassword, dnsAddress }

    /// How MacServ looks after an installed copy: the small config behind every app's controls.
    struct Controls: Sendable {
        enum Updates: Sendable, Equatable {
            /// The app updates itself from its own dashboard.
            case ownDashboard
            case homebrewFormula(String)
            case homebrewCask(String)
            /// Download the newest image for its tag and recreate the container (data stays in its volume).
            case containerImage
            /// Updated by hand, following the instructions at this address.
            case instructions(String)
            #if DNS_SERVER
            /// MacServ downloads and checks AdGuard Home's newest release.
            case adGuardRelease
            #endif
        }
        /// A page on the app (on its local port, or its website) that answers when it's working.
        var healthPath = "/"
        var updates = Updates.containerImage
        /// False when stopping it isn't MacServ's job (a native PHP app is just its website).
        var canStop = true
    }

    /// Where an app's description comes from.
    enum Source: String, Sendable {
        /// Built into MacServ (apps that need their own installer).
        case builtIn
        /// A profile that comes with MacServ.
        case included
        /// A profile from the profiles repository.
        case community
        /// A newer version, from the profiles repository, of a profile MacServ comes with.
        case updated
        /// A profile you added (imported or written).
        case mine
    }

    let id: String
    let name: String
    let summary: String
    let symbol: String
    let kind: Kind
    /// False for apps planned but not installable yet.
    let isAvailable: Bool
    var fields: [Field] = []
    /// Shown once it's installed: what to do first.
    var nextSteps = ""
    /// Its web pages need HTTPS (or they refuse to work).
    var needsHTTPS = false
    var addressPrompt = "app.example.com"
    var controls = Controls()
    var source = Source.builtIn
    /// Folders the installer lets you choose (container apps' profiles).
    var choosableFolders: [ChoosableFolder] = []

    struct ChoosableFolder: Sendable, Equatable {
        /// The profile's folder name: by default, this folder inside the app's own folder.
        let name: String
        /// What it's for, such as Audiobooks.
        let label: String
        let readOnly: Bool
    }

    var kindTitle: String {
        switch kind {
        case .nativePHP: "Runs natively with Web, PHP and MariaDB"
        case .homebrewService: "Runs natively as a service"
        case .container: "Runs in a container behind a website"
        case .macApp: "Runs as a Mac app behind a website"
        }
    }

    /// Apps built into MacServ: ones that need their own installer. Container apps come from
    /// app profiles (see AppProfile and the Profiles folder).
    static let builtIn: [AppDefinition] = [
        AppDefinition(id: "wordpress", name: "WordPress", summary: "Websites and blogs: the most popular way to build a website.",
                      symbol: "doc.richtext", kind: .nativePHP, isAvailable: true,
                      controls: Controls(healthPath: "/wp-login.php", updates: .ownDashboard, canStop: false)),
        AppDefinition(id: "forgejo", name: "Forgejo", summary: "Git hosting for your code, with issues and pull requests, like a small GitHub.",
                      symbol: "point.3.connected.trianglepath.dotted", kind: .homebrewService, isAvailable: true, fields: [.adminUser, .adminEmail],
                      nextSteps: "Log in with the administrator name and the one-time password shown here, then choose your own password. Sign-ups are off: add people in Site Administration › User Accounts. Clone over HTTPS.",
                      addressPrompt: "git.example.com", controls: Controls(healthPath: "/api/healthz", updates: .homebrewFormula("forgejo"))),
        AppDefinition(id: "sftpgo", name: "SFTPGo", summary: "File transfer with SFTP, plus a web page for uploading and sharing files.",
                      symbol: "arrow.up.arrow.down.square", kind: .homebrewService, isAvailable: true, fields: [.adminUser, .adminPassword],
                      nextSteps: "Log in to the website's /web/admin page with the administrator you chose, and add people under Users. They connect with an SFTP app (such as Cyberduck or FileZilla) to this Mac on port 2022, or use the website. If your router forwards a port for it, forward 2022.",
                      addressPrompt: "files.example.com", controls: Controls(healthPath: "/healthz", updates: .homebrewFormula("sftpgo"))),
        AppDefinition(id: "jellyfin", name: "Jellyfin", summary: "Stream your films, TV, music and photos to your devices.",
                      symbol: "play.rectangle", kind: .macApp, isAvailable: true,
                      nextSteps: "Open the site to run Jellyfin's setup: create its administrator, then add your media folders. It runs while you're logged in, so for a server turn on automatic login (This Mac › Power).",
                      addressPrompt: "media.example.com", controls: Controls(healthPath: "/health", updates: .homebrewCask("jellyfin"))),
        AppDefinition(id: "mediawiki", name: "MediaWiki", summary: "A wiki, like Wikipedia, for shared notes and documentation.",
                      symbol: "books.vertical", kind: .nativePHP, isAvailable: true,
                      controls: Controls(healthPath: "/index.php?title=Special:Version", updates: .instructions(MediaWikiRecipe.upgradeHelpURL), canStop: false)),
    ]

    #if DNS_SERVER
    static let dnsServer = [
        AppDefinition(id: "adguard", name: "AdGuard Home", summary: "Blocks ads and trackers for every device on your network.",
                      symbol: "shield.lefthalf.filled", kind: .homebrewService, isAvailable: true, fields: [.adminUser, .adminPassword, .dnsAddress],
                      nextSteps: "Log in to the website with the administrator you chose. To use it, set your router's DHCP DNS server to this Mac's address (so every device uses it), or set DNS on each device. Give this Mac a fixed address first (a DHCP reservation on your router): if its address changes, AdGuard Home stops answering.",
                      addressPrompt: "dns.example.com", controls: Controls(healthPath: "/", updates: .adGuardRelease)),
    ]
    #else
    static let dnsServer: [AppDefinition] = []
    #endif

    /// Every app this edition offers, by name.
    static var catalog: [AppDefinition] {
        ((builtIn + dnsServer).filter { Edition.allows($0.id) } + ProfileCatalog.shared.all.map { $0.profile.definition(source: $0.source) })
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    static func named(_ id: String) -> AppDefinition? { catalog.first { $0.id == id } }
}

/// An app MacServ installed.
struct InstalledApp: Codable, Equatable, Sendable, Identifiable {
    var id = UUID()
    var appID = ""
    var name = ""
    var domain = ""
    var folder = ""
    var websiteID: UUID?
    var database = ""
    var databaseUser = ""
    var url = ""
    var adminURL = ""
    var installedVersion = ""
    var installedAt = Date()
    /// Its address is a test address in /etc/hosts, so it only works on this Mac.
    var testOnThisMac: Bool?
    /// It has next steps (such as finishing its own installer) not yet marked done. Missing for
    /// apps installed before MacServ kept track, which count as set up.
    var setupPending: Bool?
    /// Container apps: the container MacServ made for it.
    var containerID: UUID?
    /// Service apps: launchd jobs (daemons) MacServ installed for it.
    var daemonLabels: [String]?
    /// Mac apps: the launch agent in your Library that opens it at login.
    var launchAgentLabel: String?
    /// The hidden account it runs as, if any.
    var account: String?
    /// The port on this Mac its website passes requests to.
    var port: Int?
    /// A self-signed certificate MacServ made for its test address.
    var testCertificateID: UUID?
    /// Container apps: its database in this Mac's PostgreSQL (owned by a role of the same name).
    var postgresDatabase: String?
    /// Container apps: the numbered Valkey database it keeps its keys in.
    var valkeyDatabase: Int?
    /// A folder of its data on this Mac (such as Immich's photos), kept when it's removed.
    var dataFolder: String?
    /// A root-owned folder the helper made for it (AdGuard Home), deleted when it's removed.
    var rootFolder: String?
    /// Container apps: the version of the profile it was installed (or last updated) from.
    var profileVersion: Int?
}

/// What the installer asks for (apps other than WordPress).
struct AppRequest: Equatable, Sendable {
    var appID = ""
    var domain = ""
    var testOnThisMac = false
    var adminUser = "admin"
    var adminEmail = ""
    var adminPassword = ""
    /// AdGuard Home: the network address of this Mac its DNS answers on.
    var dnsAddress = ""
    /// Folders chosen in the installer, by the profile's folder name. Ones not here are made in
    /// the app's own folder.
    var folders: [String: String] = [:]

    func validate(_ definition: AppDefinition) throws {
        guard WebSite.isHostName(domain) else {
            #if TEST_ADDRESSES
            if testOnThisMac { throw MacServError("Enter a test address, such as \(LocalHostNames.suggestion(for: definition.id)).") }
            #endif
            throw MacServError("Enter the website's address, such as \(definition.addressPrompt).")
        }
        #if TEST_ADDRESSES
        if testOnThisMac { try LocalHostNames.validate(domain) }
        #else
        if testOnThisMac { throw MacServError("Test addresses aren't part of this edition of MacServ.") }
        #endif
        if definition.fields.contains(.adminUser) {
            guard adminUser.range(of: #"^[A-Za-z0-9_.-]{1,40}$"#, options: .regularExpression) != nil, adminUser.lowercased() != "admin" || definition.id != "forgejo" else {
                throw MacServError(definition.id == "forgejo"
                                   ? "Choose an administrator name of letters, numbers, dots, dashes or underscores (Forgejo doesn't allow “admin”)."
                                   : "Use letters, numbers, dots, dashes or underscores for the administrator's name.")
            }
        }
        if definition.fields.contains(.adminEmail) {
            guard adminEmail.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil else {
                throw MacServError("Enter an email address for the administrator.")
            }
        }
        #if DNS_SERVER
        if definition.fields.contains(.dnsAddress) {
            guard AdGuardRecipe.isIPv4(dnsAddress) else { throw MacServError("Enter this Mac's network address for DNS, such as 192.168.1.10.") }
        }
        #endif
        if definition.fields.contains(.adminPassword) {
            guard adminPassword.count >= 10, !adminPassword.contains(where: \.isNewline) else {
                throw MacServError("Use an administrator password of at least 10 characters.")
            }
        }
        for (name, path) in folders {
            guard let folder = definition.choosableFolders.first(where: { $0.name == name }) else {
                throw MacServError("\(definition.name) doesn't have a folder called \(name) to choose.")
            }
            try Self.checkChosenFolder(path, label: folder.label)
        }
    }

    /// True if the path is on a different disk from the start-up disk.
    static func isAnotherDisk(_ path: String) -> Bool {
        var info = stat(), root = stat()
        return stat(path, &info) == 0 && stat("/", &root) == 0 && info.st_dev != root.st_dev
    }

    /// /Users/Shared/Apps/<address>: where service apps keep their files.
    static func folder(for domain: String) -> String { "/Users/Shared/Apps/\(domain)" }

    /// A folder you chose for an app to use: an existing folder in someone's home folder, in
    /// /Users/Shared, or on another disk, and not in a Library (where apps keep their settings).
    static func checkChosenFolder(_ path: String, label: String, fileManager: FileManager = .default) throws {
        guard PathPolicy.isCleanAbsolutePath(path), !path.contains(where: { $0 == "," || $0 == "=" || $0.isNewline }) else {
            throw MacServError("The folder for \(label) can't be used: its path has a comma, an equals sign or a line break in it. Rename it, or choose another.")
        }
        // Where it really is: a link could lead anywhere, such as /Volumes/Macintosh HD (the
        // start-up disk) or a Library folder. (APFS usually ignores case, so compare without it.)
        let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let parts = real.split(separator: "/").map { $0.lowercased() }
        let inUsers = parts.first == "users" && parts.count >= 3
        let onDisk = parts.first == "volumes" && parts.count >= 2 && Self.isAnotherDisk(real)
        let hidden = parts.contains { $0.hasPrefix(".") }
        guard inUsers || onDisk, !parts.contains("library"), !hidden else {
            throw MacServError("Choose a folder for \(label) in a home folder, in /Users/Shared, or on another disk (not the whole home folder, a Library folder or a hidden folder).")
        }
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw MacServError("The folder for \(label) (\(path)) isn't there any more. Choose it again.")
        }
    }
}

/// What the WordPress and MediaWiki installers ask for.
struct WordPressRequest: Equatable, Sendable {
    /// "wordpress" or "mediawiki".
    var appID = "wordpress"
    var domain = ""
    var title = ""
    var adminUser = "admin"
    var adminEmail = ""
    var adminPassword = ""
    var folder = ""
    /// Point the address at this Mac in /etc/hosts, to try it out without a real domain.
    var testOnThisMac = false

    static let sitesFolder = "/Users/Shared/Sites"

    var isMediaWiki: Bool { appID == "mediawiki" }

    static func defaultFolder(for domain: String, appID: String = "wordpress") -> String {
        "\(sitesFolder)/\(domain.isEmpty ? appID : domain)"
    }

    /// A MariaDB database name made from the domain: "wp_blog_example_com", up to 64 characters.
    static func databaseName(for domain: String, taken: Set<String>, prefix: String = "wp_") -> String {
        let base = prefix + String(domain.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "_" }).prefix(50)
        var name = String(base)
        var counter = 2
        while taken.contains(name) { name = "\(base)_\(counter)"; counter += 1 }
        return name
    }

    func validate() throws {
        guard WebSite.isHostName(domain) else {
            #if TEST_ADDRESSES
            if testOnThisMac { throw MacServError("Enter a test address, such as \(LocalHostNames.suggestion(for: "blog")).") }
            #endif
            throw MacServError("Enter the website's domain name, such as blog.example.com.")
        }
        #if TEST_ADDRESSES
        if testOnThisMac { try LocalHostNames.validate(domain) }
        #else
        if testOnThisMac { throw MacServError("Test addresses aren't part of this edition of MacServ.") }
        #endif
        let name = isMediaWiki ? "MediaWiki" : "WordPress"
        guard (1...100).contains(title.count), !title.contains(where: \.isNewline) else {
            throw MacServError(isMediaWiki ? "Give the wiki a name of up to 100 characters." : "Give the site a title of up to 100 characters.")
        }
        if isMediaWiki {
            // MediaWiki's user names can't contain # < > [ ] | { } / @ : and start with a capital
            // (MediaWiki capitalises the first letter itself). Kept to simple ones.
            guard adminUser.range(of: #"^[A-Za-z][A-Za-z0-9_. -]{0,59}$"#, options: .regularExpression) != nil, !adminUser.hasSuffix(" ") else {
                throw MacServError("Start the wiki administrator's name with a letter, then use letters, numbers, spaces, dots, dashes or underscores.")
            }
            // A wiki name ending "Wiki" or similar is fine, but MediaWiki refuses one that's the same as the administrator's.
            guard title.lowercased() != adminUser.lowercased() else { throw MacServError("The wiki's name and its administrator's name must be different.") }
        } else {
            guard adminUser.range(of: #"^[A-Za-z0-9_.@-]{1,60}$"#, options: .regularExpression) != nil else {
                throw MacServError("Use letters, numbers, dots, dashes, underscores or @ for the WordPress user name.")
            }
            guard adminEmail.range(of: #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#, options: .regularExpression) != nil else {
                throw MacServError("Enter an email address for the WordPress administrator.")
            }
        }
        guard adminPassword.count >= 10, !adminPassword.contains(where: \.isNewline) else {
            throw MacServError("Use a \(name) password of at least 10 characters.")
        }
        try SiteAccounts.validate(folder: folder)
    }

    /// Removes secrets from text before it's shown or logged (WP-CLI repeats them in its output).
    static func redact(_ text: String, secrets: [String]) -> String {
        secrets.filter { !$0.isEmpty }.reduce(text) { $0.replacingOccurrences(of: $1, with: "••••••") }
    }
}
