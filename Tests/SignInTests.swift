#if SIGN_IN
import Foundation
import Testing

private func tool(_ executable: String, _ arguments: [String], input: String? = nil) throws -> (code: Int32, stdout: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    let out = Pipe(), stdin = Pipe()
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = stdin
    try process.run()
    if let input { stdin.fileHandleForWriting.write(Data(input.utf8)) }
    try stdin.fileHandleForWriting.close()
    let stdout = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    return (process.terminationStatus, stdout)
}

private let bcrypt = "$2y$12$" + String(repeating: "a", count: 53)

private func person(_ name: String, groups: [String] = []) -> SignInUser {
    var user = SignInUser()
    user.name = name
    user.displayName = name.capitalized
    user.email = "\(name)@example.test"
    user.groups = groups
    user.passwordHash = bcrypt
    return user
}

private func proxySite(_ domain: String, port: Int, rule: SignInRule?) -> WebSite {
    var site = WebSite()
    site.domainName = domain
    site.proxyTarget = "http://127.0.0.1:\(port)"
    site.signIn = rule
    return site
}

struct SignInTests {
    /// An upgrade of go or caddy used to fail (and roll back) on a Mac where Sign-in was never set up.
    @Test func upgradesDontConfigureSignInBeforeItsSetUp() {
        var settings = SignInSettings()
        #expect(!settings.isSetUp)
        settings.portalDomain = "auth.example.test"
        #expect(settings.isSetUp)
        #expect(!ConfigTransaction.configuresAfterUpgrade(isSetUp: false, wasRunning: false))
        #expect(ConfigTransaction.configuresAfterUpgrade(isSetUp: false, wasRunning: true))
        #expect(ConfigTransaction.configuresAfterUpgrade(isSetUp: true, wasRunning: false))
    }

    @Test func peopleAndSettings() throws {
        try person("alice", groups: ["staff"]).validate()
        for bad in ["Alice", "a b", "a'b", ""] { #expect(throws: (any Error).self, "\(bad)") { try SignInUser.validate(name: bad) } }
        var user = person("bob")
        user.passwordHash = ""
        #expect(throws: (any Error).self) { try user.validate() }
        user = person("bob")
        user.email = "bob"
        #expect(throws: (any Error).self) { try user.validate() }

        var settings = SignInSettings()
        settings.portalDomain = "auth.example.test"
        #expect(settings.cookieDomain == "example.test")
        #expect(settings.covers("kuma.example.test") && settings.covers("example.test"))
        #expect(!settings.covers("example.com") && !settings.covers("badexample.test"))
        #expect(throws: (any Error).self) { try SignInSettings.validate(portal: "example.test") }
        settings.users = [person("alice"), person("alice")]
        #expect(throws: (any Error).self) { try settings.validate() }
    }

    @Test func onlyAppWebsitesCanBeProtected() throws {
        var site = proxySite("kuma.example.test", port: 3001, rule: SignInRule())
        try site.validate(userNames: [])
        site.proxyTarget = "http://192.168.1.5:3001"
        #expect(throws: (any Error).self) { try site.validate(userNames: []) }
        site.proxyTarget = "http://127.0.0.1:3001/sub"
        #expect(throws: (any Error).self) { try site.validate(userNames: []) }
        var folder = WebSite()
        folder.domainName = "www.example.test"
        folder.signIn = SignInRule()
        #expect(throws: (any Error).self) { try folder.validate(userNames: []) }
        // Old settings without sign-in still load.
        let old = try JSONDecoder().decode(WebSite.self, from: Data(#"{"domainName":"a.example.test"}"#.utf8))
        #expect(old.signIn == nil)
    }

    @Test func apacheSendsProtectedWebsitesThroughTheGate() throws {
        var rule = SignInRule()
        rule.groups = ["staff"]
        let open = proxySite("open.example.test", port: 3001, rule: nil)
        let closed = proxySite("kuma.example.test", port: 3002, rule: rule)
        let paths = ApachePaths.homebrew(prefix: "/opt/homebrew")
        let openText = ApacheConfigRenderer.siteContent(open, paths: paths).joined(separator: "\n")
        let closedText = ApacheConfigRenderer.siteContent(closed, paths: paths).joined(separator: "\n")
        #expect(openText.contains("ProxyPass / \"http://127.0.0.1:3001/\" upgrade=websocket"))
        #expect(closedText.contains("ProxyPass / \"http://127.0.0.1:\(SignInPorts.gate)/\" upgrade=websocket"))
        #expect(!closedText.contains("ProxyPass / \"http://127.0.0.1:3002/\""))
        // Never cached by Apache, which would serve pages to people who haven't signed in.
        #expect(closedText.contains("CacheDisable /"))
    }

    @Test func generatedFiles() throws {
        var settings = SignInSettings()
        settings.portalDomain = "auth.example.test"
        settings.users = [person("alice", groups: ["staff"]), person("o'neil")]
        var staffOnly = SignInRule()
        staffOnly.groups = ["staff"]
        staffOnly.twoFactor = true
        let sites = ProtectedSite.from([
            proxySite("kuma.example.test", port: 3001, rule: staffOnly),
            proxySite("open.example.test", port: 3002, rule: nil),
            proxySite("elsewhere.example.com", port: 3003, rule: SignInRule()),
        ])
        #expect(sites.map(\.target) == ["http://127.0.0.1:3001", "http://127.0.0.1:3003"])

        let config = SignInRenderer.autheliaConfig(settings, sites: sites)
        #expect(config.contains("default_policy: 'deny'"))
        #expect(config.contains("- domain: ['kuma.example.test']\n      policy: 'two_factor'\n      subject: ['group:staff']"))
        // Outside the cookie's domain: no rule, so it stays denied.
        #expect(!config.contains("elsewhere.example.com"))
        #expect(config.contains("authelia_url: 'https://auth.example.test'"))
        #expect(!config.contains("secret") || !config.contains("secret:"))

        let users = SignInRenderer.users(settings.users)
        #expect(users.contains("  'o''neil':"))
        #expect(users.contains("    groups: ['staff']"))
        #expect(SignInRenderer.users([]).contains("users: {}"))

        let caddy = SignInRenderer.caddyfile(sites: sites)
        #expect(caddy.contains("http://kuma.example.test:\(SignInPorts.gate) {"))
        #expect(caddy.contains("reverse_proxy http://127.0.0.1:3001"))
        #expect(caddy.contains("copy_headers Remote-User Remote-Groups Remote-Email Remote-Name"))
        #expect(caddy.contains("trusted_proxies static 127.0.0.1/32 ::1/128"))
    }

    @Test func buildDetails() throws {
        try SignInBuild.validate(version: "v4.39.28")
        for bad in ["4.39.28", "v5.0.0", "v4.39.28; rm -rf /", "v4.39"] { #expect(throws: (any Error).self) { try SignInBuild.validate(version: bad) } }
        let sums = "abc  other\n\(String(repeating: "0f", count: 32))  authelia-v4.39.28-public_html.tar.gz\n"
        #expect(SignInBuild.checksum(for: SignInBuild.webPagesName("v4.39.28"), in: sums) == String(repeating: "0f", count: 32))
        #expect(SignInBuild.checksum(for: "missing.tar.gz", in: sums) == nil)
        #expect(SignInBuild.linkerFlags("v4.39.28").contains("BuildTag=v4.39.28"))
    }

    /// The real thing: builds Authelia with MacServ's builder (once; reused from the cache
    /// afterwards), checks the configuration as MacServ does, then runs Authelia and Caddy on
    /// their ports with a stand-in app and signs in.
    @Test func emailSettings() throws {
        var email = SignInEmail()
        email.host = "smtp.example.com"
        email.sender = "auth@example.com"
        try email.validate()
        #expect(email.address == "submission://smtp.example.com:587")
        email.security = .tls
        email.port = 465
        #expect(email.address == "submissions://smtp.example.com:465")
        for bad in ["smtp example.com", "-smtp.example.com", "smtp.example.com\nX", ""] {
            var broken = email
            broken.host = bad
            #expect(throws: MacServError.self) { try broken.validate() }
        }
        for bad in ["auth", "auth@", "a b@example.com", "auth@example.com>\nBcc: x@y.z"] {
            var broken = email
            broken.sender = bad
            #expect(throws: MacServError.self) { try broken.validate() }
        }
        for bad in ["Evil <x@y.z>", "Two\nLines", "", "a,b"] {
            var broken = email
            broken.senderName = bad
            #expect(throws: MacServError.self) { try broken.validate() }
        }
        #expect(throws: MacServError.self) { try SignInEmail.validate(password: "one\ntwo") }

        var settings = SignInSettings()
        settings.portalDomain = "auth.example.com"
        let layout = SignInRenderer.Layout(messages: "/tmp/messages.txt")
        #expect(SignInRenderer.autheliaConfig(settings, sites: [], layout: layout).contains("filesystem:\n    filename: '/tmp/messages.txt'"))
        email.username = "it's me"
        email.senderName = "Sign-in"
        settings.email = email
        let config = SignInRenderer.autheliaConfig(settings, sites: [], layout: layout)
        #expect(config.contains("  smtp:\n    address: 'submissions://smtp.example.com:465'"))
        #expect(config.contains("sender: 'Sign-in <auth@example.com>'"))
        #expect(config.contains("username: 'it''s me'"))
        #expect(config.contains("disable_startup_check: true"))
        #expect(!config.contains("filesystem") && !config.contains("password:"))
        // Settings saved before email existed still load.
        let old = try JSONDecoder().decode(SignInSettings.self, from: Data(#"{"portalDomain":"auth.example.com"}"#.utf8))
        #expect(old.email == nil)
    }

    /// Authelia itself accepts each kind of mail server MacServ writes.
    @Test(.timeLimit(.minutes(2)))
    func realAutheliaAcceptsEmailSettings() async throws {
        let authelia = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MacServ/test-authelia/authelia-v4.39.28").path
        let caddy = "/opt/homebrew/opt/caddy/bin/caddy"
        guard FileManager.default.isExecutableFile(atPath: authelia), FileManager.default.isExecutableFile(atPath: caddy) else {
            print("SKIP: no built Authelia (realSignInEndToEnd builds one) or Caddy"); return
        }
        var settings = SignInSettings()
        settings.portalDomain = "auth.example.test"
        for security in SignInEmail.Security.allCases {
            for username in ["", "mailer"] {
                var email = SignInEmail()
                email.host = "smtp.example.test"
                email.security = security
                email.port = security.defaultPort
                email.username = username
                email.sender = "auth@example.test"
                settings.email = email
                try await SignInBuilder.check(settings, sites: [], authelia: authelia, caddy: caddy)
            }
        }
    }

    /// A test email to a server that isn't there fails with curl's reason, and doesn't hang.
    @Test(.timeLimit(.minutes(1)))
    func testEmailReportsFailure() async throws {
        var email = SignInEmail()
        email.host = "127.0.0.1"
        email.port = AppRecipes.freePort(excluding: [])
        email.security = .none
        email.sender = "auth@example.test"
        await #expect(throws: MacServError.self) {
            try await email.sendTest(password: "", to: "someone@example.test")
        }
    }

    @Test(.timeLimit(.minutes(4)))
    func realSignInEndToEnd() async throws {
        let prefix = "/opt/homebrew"
        let go = prefix + "/opt/go/bin/go", caddy = prefix + "/opt/caddy/bin/caddy", htpasswd = prefix + "/opt/httpd/bin/htpasswd"
        guard [go, caddy, htpasswd].allSatisfy(FileManager.default.isExecutableFile(atPath:)) else { print("SKIP: tools missing"); return }
        guard AppRecipes.isPortFree(SignInPorts.authelia), AppRecipes.isPortFree(SignInPorts.gate) else {
            print("SKIP: ports \(SignInPorts.authelia)/\(SignInPorts.gate) busy"); return
        }
        let version = "v4.39.28"
        let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/test-authelia").path
        let authelia = cache + "/authelia-" + version
        if !FileManager.default.isExecutableFile(atPath: authelia) {
            try await SignInBuilder.buildAuthelia(version: version, go: go, output: authelia)
        }
        #expect(try tool(authelia, ["--version"]).stdout.contains(version))

        let root = "/private/tmp/ms-signin-\(UUID().uuidString.prefix(6))"
        try FileManager.default.createDirectory(atPath: root + "/caddy", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: root) }

        func hash(_ password: String, _ name: String) throws -> String {
            let line = try tool(htpasswd, ["-niBC", "10", name], input: password + "\n").stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            return String(line.split(separator: ":", maxSplits: 1)[1])
        }
        var settings = SignInSettings()
        settings.portalDomain = "auth.example.test"
        var alice = person("alice", groups: ["staff"])
        alice.passwordHash = try hash("alice-password-1", "alice")
        var bob = person("bob")
        bob.passwordHash = try hash("bob-password-12", "bob")
        settings.users = [alice, bob]
        try settings.validate()

        let appPort = AppRecipes.freePort(excluding: [SignInPorts.authelia, SignInPorts.gate])
        var staff = SignInRule()
        staff.groups = ["staff"]
        var strict = SignInRule()
        strict.twoFactor = true
        let sites = ProtectedSite.from([
            proxySite("app.example.test", port: appPort, rule: SignInRule()),
            proxySite("staff.example.test", port: appPort, rule: staff),
            proxySite("strict.example.test", port: appPort, rule: strict),
        ])
        print("signin test: checking the configuration")
        try await SignInBuilder.check(settings, sites: sites, authelia: authelia, caddy: caddy)
        print("signin test: starting Authelia, Caddy and the app")

        let layout = SignInRenderer.Layout(users: root + "/users.yml", database: root + "/db.sqlite3", messages: root + "/messages.txt", caddyData: root + "/caddy")
        try Data(SignInRenderer.autheliaConfig(settings, sites: sites, layout: layout).utf8).write(to: URL(fileURLWithPath: root + "/configuration.yml"))
        try Data(SignInRenderer.users(settings.users).utf8).write(to: URL(fileURLWithPath: layout.users))
        try Data(SignInRenderer.caddyfile(sites: sites, layout: layout).utf8).write(to: URL(fileURLWithPath: root + "/Caddyfile"))
        var environment = ["HOME": root + "/caddy", "XDG_DATA_HOME": root + "/caddy", "XDG_CONFIG_HOME": root + "/caddy"]
        for secret in SignInPaths.secrets {
            try Data(SignInBuilder.randomSecret().utf8).write(to: URL(fileURLWithPath: root + "/" + secret.file))
            environment[secret.variable] = root + "/" + secret.file
        }

        func start(_ executable: String, _ arguments: [String]) throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            return process
        }
        let app = try start("/usr/bin/python3", ["-c", """
            import http.server
            class H(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    b = ("user=%s groups=%s" % (self.headers.get("Remote-User"), self.headers.get("Remote-Groups"))).encode()
                    self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
                def log_message(self, *a): pass
            http.server.HTTPServer(("127.0.0.1", \(appPort)), H).serve_forever()
            """])
        let server = try start(authelia, ["--config", root + "/configuration.yml"])
        let gate = try start(caddy, ["run", "--config", root + "/Caddyfile", "--adapter", "caddyfile"])
        // SIGKILL: started from the test runner, they don't stop on SIGTERM.
        // (Not waiting for them to exit: waitUntilExit() can block a concurrency thread for good.)
        defer { for process in [app, server, gate] where process.isRunning { kill(process.processIdentifier, SIGKILL) } }

        var healthy = false
        for _ in 0..<40 where !healthy {
            healthy = (try? tool("/usr/bin/curl", ["-s", "--max-time", "3", "http://127.0.0.1:\(SignInPorts.authelia)/api/health"]).stdout.contains("OK")) == true
                && !AppRecipes.isPortFree(SignInPorts.gate) && !AppRecipes.isPortFree(appPort)
            if !healthy { try await Task.sleep(for: .milliseconds(250)) }
        }
        #expect(healthy)
        guard healthy else { return }
        print("signin test: signing in")

        // As Apache passes requests on: original host, HTTPS.
        func visit(_ host: String, cookie: String? = nil, extra: [String] = []) throws -> String {
            var arguments = ["-s", "--max-time", "10", "-o", "/dev/stdout", "-w", "\n%{http_code} %{redirect_url}", "-H", "Host: \(host)", "-H", "X-Forwarded-Proto: https"] + extra
            if let cookie { arguments += ["-H", "Cookie: authelia_session=\(cookie)"] }
            return try tool("/usr/bin/curl", arguments + ["http://127.0.0.1:\(SignInPorts.gate)/page"]).stdout
        }
        func signIn(_ name: String, _ password: String) throws -> String? {
            let headers = try tool("/usr/bin/curl", ["-s", "--max-time", "10", "-D", "-", "-o", "/dev/null", "-H", "X-Forwarded-Proto: https", "-H", "X-Forwarded-Host: auth.example.test",
                                                     "-H", "Content-Type: application/json", "-d", "{\"username\":\"\(name)\",\"password\":\"\(password)\",\"keepMeLoggedIn\":false}",
                                                     "http://127.0.0.1:\(SignInPorts.authelia)/api/firstfactor"]).stdout
            return headers.split(whereSeparator: \.isNewline).first { $0.lowercased().hasPrefix("set-cookie: authelia_session=") }
                .map { String($0.dropFirst("set-cookie: authelia_session=".count).prefix { $0 != ";" }) }
        }

        let signedOut = try visit("app.example.test")
        #expect(signedOut.contains("302 https://auth.example.test/?rd=https%3A%2F%2Fapp.example.test%2Fpage"), "\(signedOut)")
        #expect(try signIn("alice", "wrong-password") == nil)
        let aliceCookie = try #require(try signIn("alice", "alice-password-1"))
        let bobCookie = try #require(try signIn("bob", "bob-password-12"))

        let aliceSees = try visit("app.example.test", cookie: aliceCookie, extra: ["-H", "Remote-User: admin"])
        #expect(aliceSees.hasPrefix("user=alice groups=staff"), "\(aliceSees)")
        #expect(try visit("staff.example.test", cookie: aliceCookie).hasPrefix("user=alice"))
        #expect(try visit("staff.example.test", cookie: bobCookie).contains("403"))
        #expect(try visit("app.example.test", cookie: bobCookie).hasPrefix("user=bob"))
        // A password alone isn't enough where a second factor is needed.
        #expect(!(try visit("strict.example.test", cookie: aliceCookie)).hasPrefix("user="))
        #expect(try visit("app.example.test", cookie: "made-up").contains("302"))
    }
}
#endif
