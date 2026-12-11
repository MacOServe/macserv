import Foundation

/// What's in an export (its manifest.json), and the rules for what's exported and how it's
/// brought back. Everything here is plain data, so it's tested; `MigrationStore` does the work.
///
/// An export is a folder, archived with tar, then encrypted with a passphrase (ExportCrypto):
///
///     manifest.json
///     settings/<name>.json, settings/Profiles/…   MacServ's settings, and your own app profiles
///     keychain.json                               the passwords MacServ keeps in your keychain
///     databases/mariadb/…, databases/postgresql/… a fresh backup, as each one's Back Up Now makes
///     folders/<n>.tar                             websites' and apps' folders
///     volumes/<name>.tar                          container volumes
struct ExportManifest: Codable, Equatable, Sendable {
    static let currentVersion = 1

    struct Folder: Codable, Equatable, Sendable {
        var archive: String
        var path: String
        /// "website" or "app".
        var kind: String
    }

    struct Database: Codable, Equatable, Sendable {
        /// "mariadb" or "postgresql".
        var engine: String
        /// The backup's folder inside databases/<engine>.
        var folder: String
        var names: [String]
    }

    struct Certificate: Codable, Equatable, Sendable {
        var name: String
        var domains: [String]
        var kind: String
        var email: String
    }

    struct Share: Codable, Equatable, Sendable {
        var spec: ShareSpec
        var access: [ShareAccess]
    }

    var version = currentVersion
    var created = Date()
    var macName = ""
    var macServVersion = ""
    /// Services to install and start (by ID: apache, php, mariadb, postgresql, valkey).
    var services: [String] = []
    /// Components switched on (Settings › Components).
    var components: [String] = []
    var settingsFiles: [String] = []
    var folders: [Folder] = []
    var volumes: [String] = []
    var databases: [Database] = []
    var certificates: [Certificate] = []
    var shares: [Share] = []
    /// Accounts for file sharing only: their passwords can't be exported.
    var accounts: [String] = []
    /// Things it leaves out, in words.
    var notes: [String] = []
}

enum MigrationPlan {
    /// Settings files brought back straight away, as they are.
    static let importedSettings: Set<String> = ["apache", "php", "mariadb", "postgresql", "valkey", "mail", "container-defaults"]
    /// Brought back by the finishing steps, once what they depend on is there (containers
    /// need their volumes, apps their containers, tasks and backups their launchd jobs).
    static let laterSettings: Set<String> = ["containers", "apps", "tasks", "backups"]
    /// Not brought back: they depend on things only root keeps on this Mac (private keys, the
    /// sign-in service's keys), or on a launchd job set up by turning them on.
    static let leftOut: [String: String] = [
        "certificates": "Certificates: their private keys never leave this Mac's protected folder. Get Let's Encrypt certificates again in Certificates once the addresses point at the new Mac (websites use HTTP until then), and import others from their original files.",
        "dashboard": "The dashboard: turn it on again in Settings › Dashboard.",
        "signin": "Sign-in: set it up again in Sign-in. Websites that needed it are open until you do, so they're switched off.",
        "power-schedule": "Power's schedule: set it again in Power, for the new Mac.",
    ]

    /// Folders to export: websites' folders and apps' own folders, without ones inside another,
    /// and without folders of yours an app was only given access to (they're yours to move).
    static func folders(sites: [WebSite], apps: [InstalledApp], defaultDocumentRoot: String) -> [ExportManifest.Folder] {
        var candidates: [(String, String)] = sites.map { ($0.documentRoot, "website") }
        for app in apps {
            for path in [app.folder, app.dataFolder ?? ""] where !path.isEmpty { candidates.append((path, "app")) }
        }
        let cleaned = candidates
            .map { (path: $0.0.hasSuffix("/") ? String($0.0.dropLast()) : $0.0, kind: $0.1) }
            .filter { PathPolicy.isCleanAbsolutePath($0.path) && $0.path != defaultDocumentRoot && $0.path.split(separator: "/").count >= 2 }
        var kept: [(path: String, kind: String)] = []
        for item in cleaned.sorted(by: { $0.path.count < $1.path.count }) where !kept.contains(where: { item.path == $0.path || item.path.hasPrefix($0.path + "/") }) {
            kept.append(item)
        }
        return kept.sorted { $0.path < $1.path }.enumerated().map { ExportManifest.Folder(archive: "folders/\($0.offset).tar", path: $0.element.path, kind: $0.element.kind) }
    }

    /// Web's settings as they're brought back: websites whose certificate doesn't come with the
    /// export use HTTP until it's there again, and sign-in protection is switched off with the
    /// website (sign-in isn't brought back, and a site that needed it shouldn't open up). Returns
    /// the addresses to give HTTPS again, and the websites switched off.
    static func prepareWeb(_ settings: ApacheSettings) -> (settings: ApacheSettings, needHTTPS: [String], switchedOff: [String]) {
        var settings = settings
        var needHTTPS: [String] = [], switchedOff: [String] = []
        func prepare(_ site: inout WebSite) {
            if site.https || site.certificateID != nil {
                if !site.domainName.isEmpty { needHTTPS.append(site.domainName) }
                site.https = false
                site.certificateID = nil
                site.redirectToHTTPS = false
            }
            #if SIGN_IN
            if site.signIn != nil {
                site.signIn = nil
                if site.isEnabled { site.isEnabled = false; switchedOff.append(site.domainName) }
            }
            #endif
        }
        prepare(&settings.defaultSite)
        for index in settings.sites.indices { prepare(&settings.sites[index]) }
        return (settings, needHTTPS, switchedOff)
    }

    /// Why this MacServ can't take an import, or nil. An import sets up a new Mac: merging it
    /// into one that already has websites or apps could overwrite them.
    static func refusal(sites: [WebSite], apps: [InstalledApp], containers: [ManagedContainer]) -> String? {
        if !sites.isEmpty || !apps.isEmpty || !containers.isEmpty {
            return "This MacServ already has websites, apps or containers. Import into a MacServ that hasn't been used yet, so nothing here is overwritten."
        }
        return nil
    }

    /// A folder can be brought back if it isn't there, or is empty.
    static func canRestore(folder path: String, contents: [String]?) -> Bool {
        guard let contents else { return true }
        return contents.allSatisfy { $0.hasPrefix(".") }
    }

    /// The export's name: "MacServ export 2026-12-11 Studio Mac.macserv-export".
    static func fileName(macName: String, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        let name = macName.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" }.prefix(40)
        return "MacServ export \(formatter.string(from: date))\(name.isEmpty ? "" : " \(name)").macserv-export"
    }

    /// A path inside an export that's safe to read: relative, with no "..", "." or empty parts.
    static func isSafeMember(_ path: String) -> Bool {
        !path.isEmpty && !path.hasPrefix("/")
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0 == ".." || $0 == "." || $0.isEmpty }
    }
}
