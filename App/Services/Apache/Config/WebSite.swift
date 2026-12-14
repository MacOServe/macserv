import Foundation

/// Someone who can log in to a website's password-protected areas (realms).
/// Until MacServ has its own directory (Stage 7), web users are kept here.
struct WebUser: Codable, Equatable, Hashable, Sendable, Identifiable {
    var id = UUID()
    var name: String
    /// bcrypt hash made by Apache's htpasswd. The password itself is never stored.
    var passwordHash: String

    static func validateName(_ name: String) throws {
        guard name.range(of: #"^[A-Za-z0-9._@-]{1,64}$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(name)” isn't a valid user name. Use letters, numbers, dots, dashes, underscores or @.")
        }
    }
}

/// One website (an Apache virtual host), with the panes Server Admin had for each site.
struct WebSite: Codable, Equatable, Sendable, Identifiable {
    struct Alias: Codable, Equatable, Sendable, Identifiable {
        var id = UUID()
        var urlPath = "/"
        var folder = ""
    }

    struct Redirect: Codable, Equatable, Sendable, Identifiable {
        var id = UUID()
        var urlPath = "/"
        var target = "https://"
        var permanent = true
    }

    /// A password-protected part of the site.
    struct Realm: Codable, Equatable, Sendable, Identifiable {
        enum Access: String, Codable, CaseIterable, Sendable, Identifiable {
            case everyone, anyUser, selectedUsers, nobody
            var id: Self { self }

            var title: String {
                switch self {
                case .everyone: "Everyone (no password)"
                case .anyUser: "Any web user"
                case .selectedUsers: "Selected users"
                case .nobody: "Nobody"
                }
            }
        }

        var id = UUID()
        var name = "Private"
        var urlPath = "/"
        /// Who can view (and, with WebDAV, list) the area.
        var browse = Access.anyUser
        /// Who can change it through WebDAV.
        var author = Access.nobody
        var browseUsers: [String] = []
        var authorUsers: [String] = []

        init() {}

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let d = Realm()
            id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
            name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
            urlPath = try c.decodeIfPresent(String.self, forKey: .urlPath) ?? d.urlPath
            browse = try c.decodeIfPresent(Access.self, forKey: .browse) ?? d.browse
            author = try c.decodeIfPresent(Access.self, forKey: .author) ?? d.author
            browseUsers = try c.decodeIfPresent([String].self, forKey: .browseUsers) ?? d.browseUsers
            authorUsers = try c.decodeIfPresent([String].self, forKey: .authorUsers) ?? d.authorUsers
        }
    }

    var id = UUID()
    var isEnabled = true

    // General
    var domainName = ""
    var serverAliases: [String] = []
    /// Empty means every address on this Mac.
    var address = ""
    var port = 80
    var documentRoot = ApacheSettings.defaultDocumentRoot
    var directoryIndex = ["index.html", "index.php"]
    var serverAdmin = ""
    /// URL path of a custom "not found" page, e.g. /404.html. Empty for Apache's own.
    var notFoundPage = ""
    /// Homebrew formula of the PHP version that runs this site's .php files ("php", "php@8.4"),
    /// or empty for no PHP.
    var phpVersion = ""
    /// The website's PHP runs as its own hidden account (SiteAccounts), which owns its folder.
    var phpIsolated = false
    /// The folder last handed to that account, so it's only redone when the folder changes.
    var phpPreparedFolder = ""
    /// Which access entries that folder was given: 0 let the user _www read it (as the shared
    /// PHP runs, so it could read the website's files); 1 lets only Apache's group read it.
    var phpFolderAccess = 0
    static let currentFolderAccess = 1

    var phpAccount: String { SiteAccounts.name(for: id) }
    var usesIsolatedPHP: Bool { !phpVersion.isEmpty && phpIsolated }
    /// When set, the website passes every request to this app (for example a container at
    /// http://127.0.0.1:20000) instead of serving its folder.
    var proxyTarget = ""

    var isProxy: Bool { !proxyTarget.isEmpty }
    #if SIGN_IN
    /// Set when visitors must sign in (with Sign-in) before reaching the app.
    var signIn: SignInRule?
    var needsSignIn: Bool { signIn != nil }
    #else
    var needsSignIn: Bool { false }
    #endif

    // HTTPS
    var https = false
    var httpsPort = 443
    var certificateID: UUID?
    /// Sends visitors who arrive over plain HTTP to the HTTPS address.
    var redirectToHTTPS = false

    // Options
    var folderListing = false
    var cgiExecution = false
    var serverSideIncludes = false
    var allowOverrides = false
    var webDAV = false
    /// Takes part in Apache's server cache when that's on (Web › Settings › Caching).
    var useServerCache = true
    /// Only this Mac and the local network may visit it (private and link-local addresses).
    var localNetworkOnly = false
    /// Lets web pages from other addresses read this website (CORS), and answers their preflight checks.
    var cors = false
    /// What browsers are told about keeping this website's pages (Cache-Control).
    var browserCache = SiteOptions.Cache.normal

    // Aliases and redirects
    var aliases: [Alias] = []
    var redirects: [Redirect] = []

    // Realms
    var realms: [Realm] = []

    // Logging
    var accessLog = true
    var errorLog = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = WebSite()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled
        domainName = try c.decodeIfPresent(String.self, forKey: .domainName) ?? d.domainName
        serverAliases = try c.decodeIfPresent([String].self, forKey: .serverAliases) ?? d.serverAliases
        address = try c.decodeIfPresent(String.self, forKey: .address) ?? d.address
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        documentRoot = try c.decodeIfPresent(String.self, forKey: .documentRoot) ?? d.documentRoot
        directoryIndex = try c.decodeIfPresent([String].self, forKey: .directoryIndex) ?? d.directoryIndex
        serverAdmin = try c.decodeIfPresent(String.self, forKey: .serverAdmin) ?? d.serverAdmin
        notFoundPage = try c.decodeIfPresent(String.self, forKey: .notFoundPage) ?? d.notFoundPage
        phpVersion = try c.decodeIfPresent(String.self, forKey: .phpVersion) ?? d.phpVersion
        phpIsolated = try c.decodeIfPresent(Bool.self, forKey: .phpIsolated) ?? d.phpIsolated
        phpPreparedFolder = try c.decodeIfPresent(String.self, forKey: .phpPreparedFolder) ?? d.phpPreparedFolder
        phpFolderAccess = try c.decodeIfPresent(Int.self, forKey: .phpFolderAccess) ?? d.phpFolderAccess
        proxyTarget = try c.decodeIfPresent(String.self, forKey: .proxyTarget) ?? d.proxyTarget
        #if SIGN_IN
        signIn = try c.decodeIfPresent(SignInRule.self, forKey: .signIn)
        #endif
        https = try c.decodeIfPresent(Bool.self, forKey: .https) ?? d.https
        httpsPort = try c.decodeIfPresent(Int.self, forKey: .httpsPort) ?? d.httpsPort
        certificateID = try c.decodeIfPresent(UUID.self, forKey: .certificateID) ?? d.certificateID
        redirectToHTTPS = try c.decodeIfPresent(Bool.self, forKey: .redirectToHTTPS) ?? d.redirectToHTTPS
        folderListing = try c.decodeIfPresent(Bool.self, forKey: .folderListing) ?? d.folderListing
        cgiExecution = try c.decodeIfPresent(Bool.self, forKey: .cgiExecution) ?? d.cgiExecution
        serverSideIncludes = try c.decodeIfPresent(Bool.self, forKey: .serverSideIncludes) ?? d.serverSideIncludes
        allowOverrides = try c.decodeIfPresent(Bool.self, forKey: .allowOverrides) ?? d.allowOverrides
        webDAV = try c.decodeIfPresent(Bool.self, forKey: .webDAV) ?? d.webDAV
        useServerCache = try c.decodeIfPresent(Bool.self, forKey: .useServerCache) ?? d.useServerCache
        localNetworkOnly = try c.decodeIfPresent(Bool.self, forKey: .localNetworkOnly) ?? d.localNetworkOnly
        cors = try c.decodeIfPresent(Bool.self, forKey: .cors) ?? d.cors
        browserCache = try c.decodeIfPresent(SiteOptions.Cache.self, forKey: .browserCache) ?? d.browserCache
        aliases = try c.decodeIfPresent([Alias].self, forKey: .aliases) ?? d.aliases
        redirects = try c.decodeIfPresent([Redirect].self, forKey: .redirects) ?? d.redirects
        realms = try c.decodeIfPresent([Realm].self, forKey: .realms) ?? d.realms
        accessLog = try c.decodeIfPresent(Bool.self, forKey: .accessLog) ?? d.accessLog
        errorLog = try c.decodeIfPresent(Bool.self, forKey: .errorLog) ?? d.errorLog
    }

    // MARK: - Derived values

    /// What goes in `<VirtualHost …>`.
    var virtualHostAddress: String { Self.virtualHostAddress(address, port: port) }

    /// The `<VirtualHost …>` address for HTTPS.
    var httpsVirtualHostAddress: String { Self.virtualHostAddress(address, port: httpsPort) }

    private static func virtualHostAddress(_ address: String, port: Int) -> String {
        if address.isEmpty { return "*:\(port)" }
        return ApacheSettings.addresses(for: address).map { $0.contains(":") ? "[\($0)]:\(port)" : "\($0):\(port)" }.joined(separator: " ")
    }

    var httpsURL: URL? {
        guard https else { return nil }
        return URL(string: httpsPort == 443 ? "https://\(domainName)/" : "https://\(domainName):\(httpsPort)/")
    }

    /// e.g. "www.example.com" or "www.example.com:8080".
    var displayName: String {
        let name = domainName.isEmpty ? "Untitled" : domainName
        return port == 80 ? name : "\(name):\(port)"
    }

    /// A file-name-safe identifier, unique among valid sites (name + address + port).
    var slug: String {
        var parts = [domainName.lowercased()]
        if !address.isEmpty { parts.append(address.replacingOccurrences(of: ":", with: "_")) }
        if port != 80 { parts.append(String(port)) }
        return parts.joined(separator: "-")
    }

    var url: URL? {
        URL(string: port == 80 ? "http://\(domainName)/" : "http://\(domainName):\(port)/")
    }

    /// Where visitors of a "local network only" website may come from: this Mac, private
    /// networks (which include Apple's container network) and link-local addresses.
    static let localNetworks = [
        "127.0.0.0/8", "::1", "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "fc00::/7", "fe80::/10",
    ]

    /// Modules this site's settings depend on.
    func requiredModules(processingModel: ApacheSettings.ProcessingModel) -> Set<String> {
        var modules = Set<String>()
        if !aliases.isEmpty || !redirects.isEmpty { modules.insert("alias") }
        if !realms.isEmpty { modules.formUnion(["auth_basic", "authn_core", "authn_file", "authz_user"]) }
        if webDAV { modules.formUnion(["dav", "dav_fs"]) }
        if cgiExecution { modules.insert(processingModel == .prefork ? "cgi" : "cgid") }
        if serverSideIncludes { modules.insert("include") }
        if folderListing { modules.insert("autoindex") }
        if accessLog { modules.insert("log_config") }
        if !phpVersion.isEmpty { modules.formUnion(["proxy", "proxy_fcgi"]) }
        if https { modules.formUnion(["ssl", "socache_shmcb"]) }
        if isProxy { modules.formUnion(["proxy", "proxy_http", "headers"]) }
        // .htaccess files (WordPress's among them) usually rely on mod_rewrite.
        if allowOverrides { modules.insert("rewrite") }
        if https, redirectToHTTPS { modules.insert("rewrite") }
        return modules
    }

    /// Takes a user out of every realm on this site.
    mutating func removeFromRealms(user name: String) {
        for index in realms.indices {
            realms[index].browseUsers.removeAll { $0 == name }
            realms[index].authorUsers.removeAll { $0 == name }
        }
    }

    // MARK: - Validation

    static let proxyTargetPattern = #"^https?://([A-Za-z0-9.-]+|\[[0-9A-Fa-f:]+\])(:[0-9]{1,5})?(/[A-Za-z0-9._~%/-]*)?$"#

    /// The proxy target with a trailing slash, as ProxyPass expects for "/".
    var proxyTargetWithSlash: String { proxyTarget.hasSuffix("/") ? proxyTarget : proxyTarget + "/" }

    static let urlPathPattern = #"^/[A-Za-z0-9._~%/-]*$"#

    /// Checks everything that ends up in the site's configuration.
    func validate(userNames: Set<String>) throws {
        let label = domainName.isEmpty ? "A website" : "The website \(domainName)"
        guard Self.isHostName(domainName) else {
            throw MacServError("\(domainName.isEmpty ? "A website has no domain name" : "“\(domainName)” isn't a valid domain name"). Use a name such as www.example.com.")
        }
        for alias in serverAliases {
            let name = alias.hasPrefix("*.") ? String(alias.dropFirst(2)) : alias
            guard Self.isHostName(name) else {
                throw MacServError("“\(alias)” (another name for \(domainName)) isn't a valid domain name.")
            }
        }
        guard (1...65_535).contains(port) else { throw MacServError("\(label) has an invalid port. Use 1 to 65535.") }
        if !address.isEmpty, !ApacheSettings.isIPAddress(address) {
            throw MacServError("\(label) has an address that isn't an IP address. Leave it empty for all addresses.")
        }
        try Self.checkFolder(documentRoot, label: "\(label)'s web folder")
        guard !directoryIndex.isEmpty else { throw MacServError("\(label) needs at least one index file name, such as index.html.") }
        for name in directoryIndex where name.range(of: #"^[A-Za-z0-9._-]+$"#, options: .regularExpression) == nil {
            throw MacServError("“\(name)” isn't a valid index file name.")
        }
        if !serverAdmin.isEmpty,
           serverAdmin.range(of: #"^[^\s"<>\\]+@[A-Za-z0-9.-]+$"#, options: .regularExpression) == nil {
            throw MacServError("“\(serverAdmin)” isn't a valid email address.")
        }
        if !notFoundPage.isEmpty { try Self.checkURLPath(notFoundPage, label: "\(label)'s “not found” page") }
        if https {
            guard (1...65_535).contains(httpsPort) else { throw MacServError("\(label) has an invalid HTTPS port. Use 1 to 65535 (normally 443).") }
            guard httpsPort != port else { throw MacServError("\(label) can't use port \(port) for both HTTP and HTTPS.") }
            guard certificateID != nil else { throw MacServError("\(label) uses HTTPS, so choose a certificate for it in its HTTPS pane.") }
        }
        if isProxy {
            guard proxyTarget.range(of: Self.proxyTargetPattern, options: .regularExpression) != nil else {
                throw MacServError("\(label)'s app address must look like http://127.0.0.1:20000 (http or https, a host, and optionally a port and path).")
            }
        }
        #if SIGN_IN
        if let signIn {
            guard isProxy else { throw MacServError("\(label) needs sign-in, which only works for websites that pass requests to an app.") }
            try ProtectedSite.validate(target: proxyTarget)
            for group in signIn.groups { try SignInUser.validate(group: group) }
        }
        #endif
        if usesIsolatedPHP, !isProxy { try SiteAccounts.validate(folder: documentRoot) }
        if !phpVersion.isEmpty, !PHPVersionID.isValid(phpVersion) {
            throw MacServError("\(label) uses “\(phpVersion)”, which isn't a PHP version.")
        }

        var aliasPaths = Set<String>()
        for alias in aliases {
            try Self.checkURLPath(alias.urlPath, label: "An alias in \(domainName)")
            try Self.checkFolder(alias.folder, label: "The folder for alias \(alias.urlPath)")
            guard aliasPaths.insert(alias.urlPath).inserted else {
                throw MacServError("\(alias.urlPath) has more than one alias in \(domainName).")
            }
        }
        for redirect in redirects {
            try Self.checkURLPath(redirect.urlPath, label: "A redirect in \(domainName)")
            guard redirect.target.range(of: #"^https?://[^\s"<>\\]+$"#, options: .regularExpression) != nil else {
                throw MacServError("The redirect from \(redirect.urlPath) needs a full address starting with http:// or https://.")
            }
        }
        for realm in realms {
            guard !realm.name.isEmpty, realm.name.count <= 64, !ApacheSettings.containsUnsafeCharacters(realm.name) else {
                throw MacServError("A realm in \(domainName) needs a name (up to 64 characters, no quotes).")
            }
            try Self.checkURLPath(realm.urlPath, label: "The realm “\(realm.name)”")
            guard realm.browse != .nobody, realm.author != .everyone else {
                throw MacServError("The realm “\(realm.name)” has access settings MacServ doesn't support.")
            }
            // Only the lists in use matter; a realm keeps its other list in case you switch back.
            let named = (realm.browse == .selectedUsers ? realm.browseUsers : [])
                + (realm.author == .selectedUsers ? realm.authorUsers : [])
            for user in named where !userNames.contains(user) {
                throw MacServError("The realm “\(realm.name)” refers to “\(user)”, who isn't a web user any more.")
            }
        }
    }

    static func isHostName(_ name: String) -> Bool {
        name.count <= 253
            && name.range(of: #"^[A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?$"#, options: .regularExpression) != nil
            && !name.contains("..")
    }

    private static func checkURLPath(_ path: String, label: String) throws {
        guard path.range(of: urlPathPattern, options: .regularExpression) != nil, !path.contains("/../"), !path.hasSuffix("/..") else {
            throw MacServError("\(label) must be a path on the site starting with /, such as /images.")
        }
    }

    private static func checkFolder(_ path: String, label: String) throws {
        guard PathPolicy.isCleanAbsolutePath(path), !ApacheSettings.containsUnsafeCharacters(path) else {
            throw MacServError("\(label) must be a full folder path, such as /Users/Shared/Sites/example.")
        }
    }
}
