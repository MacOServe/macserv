import Foundation

/// MediaWiki: which release to download, how it's checked, and how its installer is run.
///
/// MediaWiki publishes OpenPGP signatures (no checksums), so a download is checked with Sequoia's
/// `sqv` against the release keys mediawiki.org lists. `sqv` keeps no keyring of its own and uses
/// Sequoia's standard policy, which refuses keys and signatures made with SHA-1 or DSA-1024: some
/// older releases are signed that way, and MacServ won't install those.
enum MediaWikiRecipe {
    static let releasesURL = "https://releases.wikimedia.org/mediawiki/"
    static let keysURL = "https://www.mediawiki.org/keys/keys.txt"
    static let verifierFormula = "sequoia-sqv"
    static let upgradeHelpURL = "https://www.mediawiki.org/wiki/Manual:Upgrading"

    struct Release: Equatable, Comparable, Sendable {
        let major: Int
        let minor: Int
        let patch: Int

        var branch: String { "\(major).\(minor)" }
        var version: String { "\(major).\(minor).\(patch)" }
        var archiveName: String { "mediawiki-\(version).tar.gz" }
        var archiveURL: String { MediaWikiRecipe.releasesURL + branch + "/" + archiveName }
        var signatureURL: String { archiveURL + ".sig" }

        static func < (a: Release, b: Release) -> Bool { (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch) }

        init(major: Int, minor: Int, patch: Int) {
            self.major = major
            self.minor = minor
            self.patch = patch
        }

        /// "1.47.0" (not release candidates).
        init?(_ text: String) {
            let parts = text.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 3, let a = Int(parts[0]), let b = Int(parts[1]), let c = Int(parts[2]), a >= 1, b >= 0, c >= 0 else { return nil }
            self.init(major: a, minor: b, patch: c)
        }
    }

    /// Branches ("1.47") from the releases index page, newest first.
    static func branches(inIndex html: String) -> [String] {
        let pattern = #"href="(1\.[0-9]{1,3})/""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        let found = regex.matches(in: html, range: range).compactMap { Range($0.range(at: 1), in: html).map { String(html[$0]) } }
        return Array(Set(found)).sorted { a, b in
            let x = a.split(separator: ".").compactMap { Int($0) }, y = b.split(separator: ".").compactMap { Int($0) }
            return y.lexicographicallyPrecedes(x)
        }
    }

    /// The newest finished release in a branch's index page (release candidates aren't counted).
    static func newestRelease(inBranchIndex html: String) -> Release? {
        let pattern = #"href="mediawiki-([0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3})\.tar\.gz""#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range)
            .compactMap { Range($0.range(at: 1), in: html).flatMap { Release(String(html[$0])) } }
            .max()
    }

    /// The version in an installed copy's includes/Defines.php (`define( 'MW_VERSION', '1.47.0' );`).
    static func installedVersion(definesPHP text: String) -> String? {
        guard let start = text.range(of: "'MW_VERSION', '") else { return nil }
        let rest = text[start.upperBound...]
        guard let end = rest.firstIndex(of: "'") else { return nil }
        let version = String(rest[..<end])
        return version.isEmpty ? nil : version
    }

    /// A key fingerprint printed by sqv for a good signature.
    static func isFingerprint(_ line: String) -> Bool {
        line.range(of: "^[0-9A-F]{40}$|^[0-9A-F]{64}$", options: .regularExpression) != nil
    }

    /// Added to the end of LocalSettings.php after installing. A wiki on the internet attracts
    /// spam, so only people with accounts edit, and only administrators make accounts; reading
    /// stays open. Uploads go in its images folder, which its website's account can write to.
    static let localSettingsAdditions = """

        # Added by MacServ.
        $wgGroupPermissions['*']['edit'] = false;
        $wgGroupPermissions['*']['createaccount'] = false;
        $wgEnableUploads = true;

        """

    /// Database name: "mw_wiki_example_com".
    static func databaseName(for domain: String, taken: Set<String>) -> String {
        WordPressRequest.databaseName(for: domain, taken: taken, prefix: "mw_")
    }

    /// MediaWiki's command-line installer. Passwords are read from files (never the command line).
    static func installArguments(folder: String, request: WordPressRequest, siteURL: String, database: String, user: String,
                                 socket: String, databasePasswordFile: String, adminPasswordFile: String) -> [String] {
        ["\(folder)/maintenance/run.php", "install",
         "--dbtype=mysql", "--dbserver=localhost:\(socket)", "--dbname=\(database)", "--dbuser=\(user)", "--dbpassfile=\(databasePasswordFile)",
         "--passfile=\(adminPasswordFile)", "--server=\(siteURL)", "--scriptpath=", "--lang=en", "--confpath=\(folder)",
         // The extensions that come with MediaWiki (such as the visual editor), switched on.
         "--with-extensions",
         request.title, request.adminUser]
    }
}
