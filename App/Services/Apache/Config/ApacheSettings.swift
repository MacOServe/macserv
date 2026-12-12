import Foundation

/// Everything MacServ lets you set for Apache. The real httpd.conf is generated from this.
struct ApacheSettings: Codable, Equatable, Sendable {
    struct ListenAddress: Codable, Equatable, Hashable, Sendable, Identifiable {
        var id = UUID()
        /// Empty means every address on this Mac.
        var address = ""
        var port = 80

        var directive: String {
            if address.isEmpty { return "\(port)" }
            return address.contains(":") ? "[\(address)]:\(port)" : "\(address):\(port)"
        }
    }

    /// The addresses to listen on for one that a website or Listen entry names. "This Mac only"
    /// (127.0.0.1) also needs ::1: names ending in .localhost resolve to it first, so a website
    /// listening only on the IPv4 address looks switched off in the browser.
    static func addresses(for address: String) -> [String] {
        address == "127.0.0.1" ? ["127.0.0.1", "::1"] : [address]
    }

    enum ProcessingModel: String, Codable, CaseIterable, Sendable, Identifiable {
        case event, worker, prefork
        var id: Self { self }

        var title: String {
            switch self {
            case .event: "Event (recommended)"
            case .worker: "Worker"
            case .prefork: "Prefork"
            }
        }

        var summary: String {
            switch self {
            case .event: "Threads, with idle persistent connections handled separately. Best for most sites, and for PHP through PHP-FPM."
            case .worker: "Threads, one per connection."
            case .prefork: "One process per connection. Only needed for modules that aren't thread-safe."
            }
        }
    }

    enum LogLevel: String, Codable, CaseIterable, Sendable, Identifiable {
        case emerg, alert, crit, error, warn, notice, info, debug
        var id: Self { self }
    }

    static let defaultDocumentRoot = "/opt/homebrew/var/www"

    /// Homebrew's default set, minus the processing-model module (chosen separately).
    static let defaultModules: Set<String> = [
        "authn_file", "authn_core", "authz_host", "authz_groupfile", "authz_user", "authz_core",
        "access_compat", "auth_basic", "reqtimeout", "filter", "mime", "log_config", "env",
        "headers", "setenvif", "version", "unixd", "status", "autoindex", "dir", "alias",
    ]

    /// Modules the generated configuration can't do without.
    static let requiredModules: Set<String> = ["authz_core", "unixd"]

    // General
    var listen: [ListenAddress] = [ListenAddress()]
    var serverAdmin = ""

    /// The website that answers requests matching no other website. It has every website
    /// setting except its own address, port and logs: it answers on every port Apache listens
    /// on, and logs to the main logs.
    var defaultSite: WebSite = {
        var site = WebSite()
        site.domainName = "localhost"
        return site
    }()

    /// The server's name is the default website's domain name.
    var serverName: String {
        get { defaultSite.domainName }
        set { defaultSite.domainName = newValue }
    }

    var documentRoot: String {
        get { defaultSite.documentRoot }
        set { defaultSite.documentRoot = newValue }
    }

    // Connections (named as in Server Admin's General pane)
    var maxSimultaneousConnections = 500
    var connectionTimeout = 300
    var persistentConnections = true
    var maxPersistentRequests = 500
    var persistentConnectionTimeout = 15

    // Advanced
    var processingModel = ProcessingModel.event
    var logLevel = LogLevel.warn
    var hideServerVersion = true

    // Modules (names as in mod_<name>.so)
    var enabledModules = defaultModules

    // Websites (virtual hosts) and the users who can log in to their realms
    var sites: [WebSite] = []
    var webUsers: [WebUser] = []

    // Caching
    var caching = CachingSettings()

    init() {}

    /// Modules switched on because a website (or the default website) uses a feature that needs them.
    var modulesNeededBySites: Set<String> {
        var modules = defaultSite.requiredModules(processingModel: processingModel)
        for site in sites where site.isEnabled {
            modules.formUnion(site.requiredModules(processingModel: processingModel))
        }
        return modules
    }

    /// Always loaded: MacServ's graphs and health checks read Apache's status page (authz_host provides "Require local").
    static let monitoringModules: Set<String> = ["status", "authz_host"]

    /// What actually gets loaded.
    var effectiveModules: Set<String> {
        enabledModules.union(modulesNeededBySites).union(Self.monitoringModules).union(caching.requiredModules)
    }

    var enabledSites: [WebSite] { sites.filter(\.isEnabled) }

    /// Enabled websites using HTTPS, the default website first if it does.
    var httpsSites: [WebSite] { ([defaultSite] + enabledSites).filter(\.https) }

    var usesHTTPS: Bool { !httpsSites.isEmpty }

    /// PHP pools for websites whose PHP runs as their own account.
    var sitePools: [PHPSitePool] {
        ([defaultSite] + enabledSites).filter(\.usesIsolatedPHP)
            .map { PHPSitePool(siteID: $0.id, formula: $0.phpVersion, account: $0.phpAccount) }
    }

    /// Certificates in use, by website name.
    var certificateUsage: [UUID: [String]] {
        var usage: [UUID: [String]] = [:]
        for site in [defaultSite] + sites where site.https {
            if let id = site.certificateID { usage[id, default: []].append(site.displayName) }
        }
        return usage
    }

    /// The website that answers an address: one with that name and port, otherwise the default.
    func websiteID(for url: URL) -> UUID {
        let host = url.host()?.lowercased() ?? ""
        let port = url.port ?? (url.scheme == "https" ? 443 : 80)
        let site = enabledSites.first { site in
            let names = ([site.domainName] + site.serverAliases).map { $0.lowercased() }
            return names.contains(host) && (port == site.port || (site.https && port == site.httpsPort))
        }
        return site?.id ?? defaultSite.id
    }

    /// Deletes a web user and takes them out of every realm, including the default website's.
    mutating func removeWebUser(named name: String) {
        webUsers.removeAll { $0.name == name }
        defaultSite.removeFromRealms(user: name)
        for index in sites.indices { sites[index].removeFromRealms(user: name) }
    }

    /// How many realms, on any website, name this user.
    func realmCount(forUser name: String) -> Int {
        ([defaultSite] + sites).flatMap(\.realms)
            .filter { $0.browseUsers.contains(name) || $0.authorUsers.contains(name) }
            .count
    }

    /// Keys used before the default website became a full `WebSite`.
    private enum LegacyKeys: String, CodingKey {
        case serverName, documentRoot, directoryIndex, allowFolderListing
    }

    /// Decodes leniently so settings saved by an older MacServ still load.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = ApacheSettings()
        listen = try c.decodeIfPresent([ListenAddress].self, forKey: .listen) ?? d.listen
        serverAdmin = try c.decodeIfPresent(String.self, forKey: .serverAdmin) ?? d.serverAdmin
        if let site = try c.decodeIfPresent(WebSite.self, forKey: .defaultSite) {
            defaultSite = site
        } else {
            let legacy = try decoder.container(keyedBy: LegacyKeys.self)
            defaultSite = d.defaultSite
            defaultSite.domainName = try legacy.decodeIfPresent(String.self, forKey: .serverName) ?? d.serverName
            defaultSite.documentRoot = try legacy.decodeIfPresent(String.self, forKey: .documentRoot) ?? d.documentRoot
            defaultSite.directoryIndex = try legacy.decodeIfPresent([String].self, forKey: .directoryIndex) ?? d.defaultSite.directoryIndex
            defaultSite.folderListing = try legacy.decodeIfPresent(Bool.self, forKey: .allowFolderListing) ?? false
        }
        // The default website always answers and always uses the main logs.
        defaultSite.isEnabled = true
        maxSimultaneousConnections = try c.decodeIfPresent(Int.self, forKey: .maxSimultaneousConnections) ?? d.maxSimultaneousConnections
        connectionTimeout = try c.decodeIfPresent(Int.self, forKey: .connectionTimeout) ?? d.connectionTimeout
        persistentConnections = try c.decodeIfPresent(Bool.self, forKey: .persistentConnections) ?? d.persistentConnections
        maxPersistentRequests = try c.decodeIfPresent(Int.self, forKey: .maxPersistentRequests) ?? d.maxPersistentRequests
        persistentConnectionTimeout = try c.decodeIfPresent(Int.self, forKey: .persistentConnectionTimeout) ?? d.persistentConnectionTimeout
        processingModel = try c.decodeIfPresent(ProcessingModel.self, forKey: .processingModel) ?? d.processingModel
        logLevel = try c.decodeIfPresent(LogLevel.self, forKey: .logLevel) ?? d.logLevel
        hideServerVersion = try c.decodeIfPresent(Bool.self, forKey: .hideServerVersion) ?? d.hideServerVersion
        enabledModules = try c.decodeIfPresent(Set<String>.self, forKey: .enabledModules) ?? d.enabledModules
        sites = try c.decodeIfPresent([WebSite].self, forKey: .sites) ?? d.sites
        webUsers = try c.decodeIfPresent([WebUser].self, forKey: .webUsers) ?? d.webUsers
        caching = try c.decodeIfPresent(CachingSettings.self, forKey: .caching) ?? d.caching
    }

    /// Checks everything that ends up in httpd.conf, so nothing can break out of its directive.
    func validate() throws {
        guard !listen.isEmpty else { throw MacServError("Add at least one port for Apache to listen on in General.") }
        var seen = Set<String>()
        for entry in listen {
            guard (1...65_535).contains(entry.port) else {
                throw MacServError("Port \(entry.port) isn't valid. Use a number from 1 to 65535.")
            }
            if !entry.address.isEmpty, !Self.isIPAddress(entry.address) {
                throw MacServError("“\(entry.address)” isn't an IP address. Leave it empty to listen on every address.")
            }
            guard seen.insert(entry.directive).inserted else {
                throw MacServError("\(entry.directive) is listed more than once.")
            }
        }
        if !serverAdmin.isEmpty,
           serverAdmin.range(of: #"^[^\s"<>\\]+@[A-Za-z0-9.-]+$"#, options: .regularExpression) == nil {
            throw MacServError("“\(serverAdmin)” isn't a valid email address.")
        }
        try Self.check(maxSimultaneousConnections, in: 1...2048, "Maximum simultaneous connections")
        try Self.check(connectionTimeout, in: 1...9999, "Connection timeout")
        try Self.check(maxPersistentRequests, in: 1...2048, "Maximum requests per persistent connection")
        try Self.check(persistentConnectionTimeout, in: 1...300, "Persistent connection timeout")
        for name in enabledModules {
            guard name.range(of: #"^[a-z0-9_]+$"#, options: .regularExpression) != nil, !name.hasPrefix("mpm_") else {
                throw MacServError("“\(name)” isn't a valid module name.")
            }
        }
        try caching.validate()
        for name in Self.requiredModules where !enabledModules.contains(name) {
            throw MacServError("The \(name) module is required.")
        }
        try validateUsersAndSites()
    }

    private func validateUsersAndSites() throws {
        var userNames = Set<String>()
        for user in webUsers {
            try WebUser.validateName(user.name)
            guard user.passwordHash.hasPrefix("$"), !user.passwordHash.contains(":"),
                  !user.passwordHash.contains(where: \.isWhitespace) else {
                throw MacServError("The password for \(user.name) is damaged. Set it again in Users.")
            }
            guard userNames.insert(user.name).inserted else {
                throw MacServError("There's more than one web user called \(user.name).")
            }
        }
        try defaultSite.validate(userNames: userNames)
        var siteKeys = Set<String>()
        for site in sites {
            try site.validate(userNames: userNames)
            guard site.isEnabled else { continue }
            guard site.domainName.lowercased() != serverName.lowercased() else {
                throw MacServError("\(site.domainName) is also the default website's name. Give one of them a different name in Sites.")
            }
            guard siteKeys.insert("\(site.domainName.lowercased())|\(site.virtualHostAddress)").inserted else {
                throw MacServError("Two websites are both called \(site.domainName) on \(site.virtualHostAddress). Each website needs a unique name, address and port.")
            }
            if site.https, !siteKeys.insert("\(site.domainName.lowercased())|\(site.httpsVirtualHostAddress)").inserted {
                throw MacServError("Two websites are both called \(site.domainName) on \(site.httpsVirtualHostAddress). Each website needs a unique name, address and port.")
            }
        }
        // A port speaks either plain HTTP or HTTPS, not both.
        let httpPorts = Set(listen.map(\.port) + enabledSites.map(\.port))
        if let clash = Set(httpsSites.map(\.httpsPort)).intersection(httpPorts).sorted().first {
            throw MacServError("Port \(clash) is used for both HTTP and HTTPS. Use a different HTTPS port (normally 443).")
        }
    }

    private static func check(_ value: Int, in range: ClosedRange<Int>, _ name: String) throws {
        guard range.contains(value) else {
            throw MacServError("\(name) must be between \(range.lowerBound) and \(range.upperBound).")
        }
    }

    static func containsUnsafeCharacters(_ text: String) -> Bool {
        text.contains { $0 == "\"" || $0 == "\\" || $0.isNewline || $0.unicodeScalars.contains { $0.properties.generalCategory == .control } }
    }

    static func isIPAddress(_ text: String) -> Bool {
        var v4 = in_addr()
        var v6 = in6_addr()
        return inet_pton(AF_INET, text, &v4) == 1 || inet_pton(AF_INET6, text, &v6) == 1
    }
}

/// Web › Settings › Caching: compression, how long browsers keep files, and Apache's own cache.
struct CachingSettings: Codable, Equatable, Sendable {
    enum Lifetime: Int, Codable, CaseIterable, Identifiable, Sendable {
        case hour = 3600, day = 86_400, week = 604_800, month = 2_592_000, year = 31_536_000
        var id: Self { self }
        var title: String {
            switch self {
            case .hour: "1 hour"
            case .day: "1 day"
            case .week: "1 week"
            case .month: "1 month"
            case .year: "1 year"
            }
        }
    }

    enum PageLifetime: Int, Codable, CaseIterable, Identifiable, Sendable {
        case minute = 60, fiveMinutes = 300, fifteenMinutes = 900, hour = 3600
        var id: Self { self }
        var title: String {
            switch self {
            case .minute: "1 minute"
            case .fiveMinutes: "5 minutes"
            case .fifteenMinutes: "15 minutes"
            case .hour: "1 hour"
            }
        }
    }

    /// Brotli where the browser supports it, otherwise gzip.
    var compression = true
    /// Lets browsers keep images, fonts, CSS and JavaScript instead of asking again.
    var browserCaching = true
    var browserLifetime = Lifetime.week
    /// Apache keeps copies of pages (mainly PHP and, later, proxied apps) and serves them again.
    var serverCache = false
    var pageLifetime = PageLifetime.fiveMinutes
    var serverCacheLimitMB = 512

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = CachingSettings()
        compression = try c.decodeIfPresent(Bool.self, forKey: .compression) ?? d.compression
        browserCaching = try c.decodeIfPresent(Bool.self, forKey: .browserCaching) ?? d.browserCaching
        browserLifetime = try c.decodeIfPresent(Lifetime.self, forKey: .browserLifetime) ?? d.browserLifetime
        serverCache = try c.decodeIfPresent(Bool.self, forKey: .serverCache) ?? d.serverCache
        pageLifetime = try c.decodeIfPresent(PageLifetime.self, forKey: .pageLifetime) ?? d.pageLifetime
        serverCacheLimitMB = try c.decodeIfPresent(Int.self, forKey: .serverCacheLimitMB) ?? d.serverCacheLimitMB
    }

    private enum CodingKeys: String, CodingKey {
        case compression, browserCaching, browserLifetime, serverCache, pageLifetime, serverCacheLimitMB
    }

    var requiredModules: Set<String> {
        var modules = Set<String>()
        if compression { modules.formUnion(["filter", "deflate", "brotli"]) }
        if browserCaching { modules.insert("expires") }
        if serverCache { modules.formUnion(["cache", "cache_disk", "setenvif"]) }
        return modules
    }

    func validate() throws {
        guard (16...102_400).contains(serverCacheLimitMB) else {
            throw MacServError("The server cache limit must be 16 MB to 100 GB.")
        }
    }

    /// Text-like types worth compressing (images, video and archives are compressed already).
    static let compressibleTypes = [
        "text/html", "text/plain", "text/css", "text/xml", "text/javascript", "text/csv", "text/markdown",
        "application/javascript", "application/json", "application/ld+json", "application/manifest+json",
        "application/xml", "application/rss+xml", "application/atom+xml", "application/xhtml+xml",
        "application/wasm", "image/svg+xml", "image/x-icon", "font/ttf", "font/otf",
    ]

    /// Files browsers may keep (HTML is left alone, so page changes show straight away).
    static let browserCacheableTypes = [
        "image/jpeg", "image/png", "image/gif", "image/webp", "image/avif", "image/svg+xml", "image/x-icon",
        "font/woff", "font/woff2", "font/ttf", "font/otf",
        "text/css", "text/javascript", "application/javascript",
        "video/mp4", "video/webm", "audio/mpeg",
    ]
}
