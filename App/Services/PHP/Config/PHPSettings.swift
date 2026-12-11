import Foundation

/// Identifies one PHP version by its Homebrew formula: "php" (Homebrew's current PHP, which moves
/// to each new release when upgraded) or a versioned formula such as "php@8.4".
enum PHPVersionID {
    static let pattern = #"^php(@[0-9]{1,2}\.[0-9]{1,2})?$"#

    static func isValid(_ formula: String) -> Bool {
        formula.range(of: pattern, options: .regularExpression) != nil
    }

    /// File- and label-safe name: "php" → "php", "php@8.4" → "php84".
    static func slug(_ formula: String) -> String {
        formula.replacingOccurrences(of: "@", with: "").replacingOccurrences(of: ".", with: "")
    }

    /// "8.4" for "php@8.4"; for "php", the installed (or latest) version's major.minor.
    static func shortVersion(_ formula: String, fullVersion: String?) -> String? {
        if let at = formula.firstIndex(of: "@") { return String(formula[formula.index(after: at)...]) }
        guard let fullVersion else { return nil }
        return fullVersion.split(separator: ".").prefix(2).joined(separator: ".")
    }

    static func title(_ formula: String, fullVersion: String?) -> String {
        let version = shortVersion(formula, fullVersion: fullVersion).map { "PHP \($0)" } ?? "PHP"
        return formula == "php" ? "\(version) (current)" : version
    }

    /// Versioned formulae sort newest first, after "php" itself.
    static func sortKey(_ formula: String) -> [Int] {
        guard let at = formula.firstIndex(of: "@") else { return [Int.max] }
        return formula[formula.index(after: at)...].split(separator: ".").compactMap { Int($0) }
    }
}

/// Where everything for one PHP version lives. Sockets have a 104-character path limit, so
/// these stay short.
struct PHPPaths: Equatable, Sendable {
    var formula: String
    var homebrewPrefix: String
    /// /Library/Application Support/MacServ/php/<slug>
    var directory: String
    var logsDirectory: String

    static func standard(formula: String, homebrewPrefix: String) -> PHPPaths {
        PHPPaths(
            formula: formula,
            homebrewPrefix: homebrewPrefix,
            directory: "\(MSConstants.rootConfigDirectory)/php/\(PHPVersionID.slug(formula))",
            logsDirectory: MSConstants.logsDirectory
        )
    }

    /// The PHP-FPM that runs as _www: websites without their own PHP account.
    static let sharedAccount = "_www"

    /// Where an account's PHP-FPM keeps its socket and pid: a folder that account owns, inside
    /// the version's root-only folder.
    static func runDirectory(formula: String, account: String) -> String {
        "\(MSConstants.rootConfigDirectory)/php/\(PHPVersionID.slug(formula))/\(account)"
    }

    /// The launchd job of a version's PHP-FPM for an account: "com.macserv.service.php84-fpm"
    /// for the shared one, "com.macserv.service.php84-ms1a2b3c4d-fpm" for a website's.
    static func jobLabel(formula: String, account: String) -> String {
        let owner = account == sharedAccount ? "" : "-" + account.dropFirst()
        return MSConstants.managedLabelPrefix + PHPVersionID.slug(formula) + owner + "-fpm"
    }

    /// Apache sends a website's .php requests here.
    static func socket(for formula: String) -> String {
        runDirectory(formula: formula, account: sharedAccount) + "/fpm.sock"
    }

    var slug: String { PHPVersionID.slug(formula) }
    var optDirectory: String { "\(homebrewPrefix)/opt/\(formula)" }
    var phpFPM: String { "\(optDirectory)/sbin/php-fpm" }
    var php: String { "\(optDirectory)/bin/php" }
    var pecl: String { "\(optDirectory)/bin/pecl" }

    /// The shared (_www) PHP-FPM's configuration; each website account's is php-fpm-<account>.conf.
    var fpmConfig: String { fpmConfig(account: Self.sharedAccount) }
    func fpmConfig(account: String) -> String {
        account == Self.sharedAccount ? "\(directory)/php-fpm.conf" : "\(directory)/php-fpm-\(account).conf"
    }
    func runDirectory(account: String) -> String { "\(directory)/\(account)" }
    func socket(account: String) -> String { runDirectory(account: account) + "/fpm.sock" }
    func pidFile(account: String) -> String { runDirectory(account: account) + "/php-fpm.pid" }
    var socket: String { socket(account: Self.sharedAccount) }
    /// MacServ's own ini folder, scanned after Homebrew's conf.d (through PHP_INI_SCAN_DIR).
    var iniDirectory: String { "\(directory)/conf.d" }
    var extensionsIni: String { "\(iniDirectory)/macserv-extensions.ini" }
    /// Before 1.1, the root PHP-FPM's own log. Each PHP-FPM now logs to its launchd job's log.
    var errorLog: String { "\(logsDirectory)/\(slug)-fpm.log" }
}

/// One installed PHP version and how its PHP-FPM service is set up.
struct PHPVersionSettings: Codable, Equatable, Sendable, Identifiable {
    var formula = "php"
    var id: String { formula }

    // php.ini settings, applied per PHP-FPM pool. Scripts may raise the first few themselves
    // (WordPress raises memory_limit, for example).
    var memoryLimitMB = 256
    var uploadMaxMB = 64
    var maxExecutionSeconds = 60
    var displayErrors = false
    var timezone = TimeZone.current.identifier
    var opcache = true

    /// How many requests PHP can work on at once. Workers start on demand and stop when idle.
    var maxWorkers = 10

    /// PECL extensions MacServ loads for this version (installed with `pecl`).
    var extensions: [String] = []

    init(formula: String = "php") {
        self.formula = formula
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PHPVersionSettings()
        formula = try c.decodeIfPresent(String.self, forKey: .formula) ?? d.formula
        memoryLimitMB = try c.decodeIfPresent(Int.self, forKey: .memoryLimitMB) ?? d.memoryLimitMB
        uploadMaxMB = try c.decodeIfPresent(Int.self, forKey: .uploadMaxMB) ?? d.uploadMaxMB
        maxExecutionSeconds = try c.decodeIfPresent(Int.self, forKey: .maxExecutionSeconds) ?? d.maxExecutionSeconds
        displayErrors = try c.decodeIfPresent(Bool.self, forKey: .displayErrors) ?? d.displayErrors
        timezone = try c.decodeIfPresent(String.self, forKey: .timezone) ?? d.timezone
        opcache = try c.decodeIfPresent(Bool.self, forKey: .opcache) ?? d.opcache
        maxWorkers = try c.decodeIfPresent(Int.self, forKey: .maxWorkers) ?? d.maxWorkers
        extensions = try c.decodeIfPresent([String].self, forKey: .extensions) ?? d.extensions
    }

    private enum CodingKeys: String, CodingKey {
        case formula, memoryLimitMB, uploadMaxMB, maxExecutionSeconds, displayErrors, timezone, opcache, maxWorkers, extensions
    }

    func validate() throws {
        guard PHPVersionID.isValid(formula) else { throw MacServError("“\(formula)” isn't a PHP version MacServ knows.") }
        let name = PHPVersionID.title(formula, fullVersion: nil)
        guard (16...16_384).contains(memoryLimitMB) else { throw MacServError("\(name): the memory limit must be 16 to 16384 MB.") }
        guard (1...16_384).contains(uploadMaxMB) else { throw MacServError("\(name): the upload limit must be 1 to 16384 MB.") }
        guard (0...86_400).contains(maxExecutionSeconds) else {
            throw MacServError("\(name): the time limit must be 0 (no limit) to 86400 seconds.")
        }
        guard TimeZone.knownTimeZoneIdentifiers.contains(timezone) else {
            throw MacServError("\(name): “\(timezone)” isn't a time zone.")
        }
        guard (1...500).contains(maxWorkers) else { throw MacServError("\(name): simultaneous requests must be 1 to 500.") }
        for name in extensions where PECLExtension.named(name) == nil {
            throw MacServError("“\(name)” isn't an extension MacServ can load.")
        }
    }
}

struct PHPSettings: Codable, Equatable, Sendable {
    var versions: [PHPVersionSettings] = [PHPVersionSettings(formula: "php")]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        versions = try c.decodeIfPresent([PHPVersionSettings].self, forKey: .versions) ?? PHPSettings().versions
    }

    private enum CodingKeys: String, CodingKey { case versions }

    func version(_ formula: String) -> PHPVersionSettings? {
        versions.first { $0.formula == formula }
    }

    func validate() throws {
        guard !versions.isEmpty else { throw MacServError("Keep at least one PHP version.") }
        var seen = Set<String>()
        for version in versions {
            try version.validate()
            guard seen.insert(version.formula).inserted else {
                throw MacServError("\(version.formula) is in the list twice.")
            }
        }
    }
}

/// PECL extensions MacServ offers to build and load. PECL compiles them from source, so each
/// needs Xcode's command line tools, and new PHP versions sometimes aren't supported yet.
struct PECLExtension: Identifiable, Sendable {
    let name: String
    let summary: String
    /// Debuggers and profilers load as Zend extensions.
    var isZendExtension = false

    var id: String { name }

    static let all = [
        PECLExtension(name: "apcu", summary: "In-memory cache for PHP applications"),
        PECLExtension(name: "redis", summary: "Client for the Redis data store"),
        PECLExtension(name: "imagick", summary: "Image processing with ImageMagick (needs Homebrew's imagemagick)"),
        PECLExtension(name: "mongodb", summary: "Client for the MongoDB database"),
        PECLExtension(name: "xdebug", summary: "Step debugger and profiler (slows PHP down; for development)", isZendExtension: true),
    ]

    static func named(_ name: String) -> PECLExtension? {
        all.first { $0.name == name }
    }
}

/// A PHP-FPM pool for one website, running as its own account.
struct PHPSitePool: Equatable, Sendable {
    let siteID: UUID
    let formula: String
    let account: String

    var name: String { Self.poolName(account: account) }
    static func poolName(account: String) -> String { "site-" + String(account.dropFirst(3)) }
}

extension PHPPaths {
    /// A website's own PHP-FPM socket, in its account's folder next to the shared one.
    static func siteSocket(formula: String, siteID: UUID) -> String {
        runDirectory(formula: formula, account: SiteAccounts.name(for: siteID)) + "/fpm.sock"
    }
}
