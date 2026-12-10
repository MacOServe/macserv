#if SIGN_IN
import Foundation
import Security

/// Building Authelia and checking Sign-in's configuration, with the real programs.
enum SignInBuilder {
    /// Checks copies of both files (with stand-in secrets, since the real ones are only
    /// Authelia's) with `authelia config validate` and `caddy validate`.
    static func check(_ settings: SignInSettings, sites: [ProtectedSite], authelia: String, caddy: String) async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-signin-\(UUID().uuidString.prefix(8))").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }
        let layout = SignInRenderer.Layout(users: scratch + "/users.yml", database: scratch + "/db.sqlite3",
                                           messages: scratch + "/messages.txt", caddyData: scratch + "/caddy")
        try Data(SignInRenderer.autheliaConfig(settings, sites: sites, layout: layout).utf8).write(to: URL(fileURLWithPath: scratch + "/configuration.yml"))
        try Data(SignInRenderer.users(settings.users).utf8).write(to: URL(fileURLWithPath: layout.users))
        try Data(SignInRenderer.caddyfile(sites: sites, layout: layout).utf8).write(to: URL(fileURLWithPath: scratch + "/Caddyfile"))
        var environment = ProcessInfo.processInfo.environment
        for secret in SignInPaths.secrets {
            let path = scratch + "/" + secret.file
            try Data(randomSecret().utf8).write(to: URL(fileURLWithPath: path))
            environment[secret.variable] = path
        }
        if settings.email?.needsPassword == true {
            let path = scratch + "/" + SignInPaths.emailPasswordFile
            try Data(randomSecret().utf8).write(to: URL(fileURLWithPath: path))
            environment[SignInPaths.emailPasswordVariable] = path
        }
        let config = try await ProcessRunner.run(authelia, ["config", "validate", "--config", scratch + "/configuration.yml"],
                                                 environment: environment, timeout: .seconds(30))
        guard config.exitCode == 0 else {
            throw MacServError("Authelia rejected the configuration:\n\(config.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        let gate = try await ProcessRunner.run(caddy, ["validate", "--config", scratch + "/Caddyfile", "--adapter", "caddyfile"],
                                               environment: environment.merging(["HOME": scratch, "XDG_DATA_HOME": scratch, "XDG_CONFIG_HOME": scratch]) { $1 },
                                               timeout: .seconds(30))
        guard gate.exitCode == 0 else {
            let lines = gate.combinedOutput.split(whereSeparator: \.isNewline).filter { $0.contains("rror") }.suffix(4).joined(separator: "\n")
            throw MacServError("Caddy rejected the configuration:\n\(lines.isEmpty ? gate.combinedOutput : lines)")
        }
    }

    static func randomSecret() -> String {
        var bytes = [UInt8](repeating: 0, count: 48)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// The newest release's version, from GitHub.
    static func latestVersion() async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/authelia/authelia/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 20
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any], let tag = json["tag_name"] as? String else {
            throw MacServError("Couldn't find Authelia's newest version on GitHub.")
        }
        try SignInBuild.validate(version: tag)
        return tag
    }

    static func buildAuthelia(version: String, go: String, output: String) async throws {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("MacServ/signin-build").path
        let work = caches + "/" + version
        try? FileManager.default.removeItem(atPath: work)
        try FileManager.default.createDirectory(atPath: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: work) }
        let environment = ProcessInfo.processInfo.environment.merging([
            "GOPATH": caches + "/gopath", "GOMODCACHE": caches + "/gopath/pkg/mod", "GOCACHE": caches + "/gocache",
            "GOTOOLCHAIN": "local", "GOFLAGS": "-mod=mod", "CGO_ENABLED": "1",
            // Always check downloads against Go's checksum database, whatever your own Go
            // settings say (environment or `go env -w`, which GOENV=off ignores).
            "GOENV": "off", "GOSUMDB": "sum.golang.org", "GOPROXY": "https://proxy.golang.org,direct",
            "GONOSUMDB": "", "GOPRIVATE": "", "GONOPROXY": "", "GOINSECURE": "",
        ]) { $1 }

        // 1. The source, checked by Go against its checksum database.
        let download = try await ProcessRunner.run(go, ["mod", "download", "-json", "\(SignInBuild.module)@\(version)"],
                                                   environment: environment, timeout: .seconds(300))
        guard download.exitCode == 0, let json = try? JSONSerialization.jsonObject(with: Data(download.stdout.utf8)) as? [String: Any],
              let moduleDir = json["Dir"] as? String, json["Error"] == nil else {
            throw MacServError("Couldn't download Authelia's source:\n\(download.combinedOutput.suffix(800))")
        }
        let source = work + "/src"
        try await run("/bin/cp", ["-R", moduleDir, source])
        try await run("/bin/chmod", ["-R", "u+w", source])

        // 2. The web pages, checked against the release's checksums.
        let pagesName = SignInBuild.webPagesName(version)
        let pages = work + "/" + pagesName
        let sums = try await fetch(SignInBuild.releaseURL(version, file: "checksums.sha256"))
        guard let expected = SignInBuild.checksum(for: pagesName, in: String(decoding: sums, as: UTF8.self)) else {
            throw MacServError("Authelia's release doesn't list a checksum for its web pages.")
        }
        try await fetch(SignInBuild.releaseURL(version, file: pagesName)).write(to: URL(fileURLWithPath: pages))
        let hash = try await ProcessRunner.run("/usr/bin/shasum", ["-a", "256", pages], timeout: .seconds(60))
        guard hash.stdout.split(separator: " ").first.map(String.init) == expected else {
            throw MacServError("Authelia's web pages didn't match their published checksum, so they weren't used.")
        }
        let embedded = source + "/internal/server/public_html"
        try FileManager.default.removeItem(atPath: embedded)
        try await run("/usr/bin/tar", ["-xzf", pages, "-C", source + "/internal/server"])
        guard FileManager.default.fileExists(atPath: embedded + "/index.html") else { throw MacServError("Authelia's web pages weren't where expected.") }

        // 3. Build, then swap it in.
        let built = work + "/authelia"
        let compile = try await ProcessRunner.run(go, ["build", "-C", source, "-trimpath", "-ldflags", SignInBuild.linkerFlags(version), "-o", built, "./cmd/authelia"],
                                                  environment: environment, timeout: .seconds(900))
        guard compile.exitCode == 0 else { throw MacServError("Authelia didn't build:\n\(compile.combinedOutput.suffix(1500))") }
        let check = try await ProcessRunner.run(built, ["--version"], timeout: .seconds(20))
        guard check.stdout.contains(version) else { throw MacServError("The Authelia that was built doesn't run: \(check.combinedOutput)") }
        try FileManager.default.createDirectory(atPath: (output as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: output) { try FileManager.default.removeItem(atPath: output) }
        try FileManager.default.moveItem(atPath: built, toPath: output)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: output)
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let result = try await ProcessRunner.run(tool, arguments, timeout: .seconds(300))
        guard result.exitCode == 0 else { throw MacServError("\((tool as NSString).lastPathComponent) failed: \(result.combinedOutput)") }
    }

    private static func fetch(_ url: String) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: URL(string: url)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw MacServError("Couldn't download \(url).") }
        return data
    }
}
#endif
