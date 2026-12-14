#if SYSTEM_SERVICES
#if DNS_SERVER
import Foundation

/// AdGuard Home: downloaded from AdGuard's GitHub releases, checked against AdGuard's signature,
/// put in MacServ's root-owned folder by the helper, and run as a root service.
extension AppsStore {
    struct AdGuardDownload {
        let tag: String
        let binary: Data
    }

    /// The newest release, checked: AdGuard's OpenPGP signature over the program, made with its
    /// pinned release key, verified with Sequoia's sqv.
    func downloadAdGuard(model: AppModel) async throws -> AdGuardDownload {
        guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
        let sqv = "\(prefix)/bin/sqv"
        if !FileManager.default.isExecutableFile(atPath: sqv) { try await model.homebrew.install([MediaWikiRecipe.verifierFormula]) }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-adguard-\(UUID().uuidString.prefix(6))").path
        try FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(atPath: scratch) }

        func fetch(_ url: String, to path: String? = nil, seconds: Int = 30) async throws -> String {
            let arguments = ["-fsSL", "--proto", "=https", "--max-time", "\(seconds)"] + (path.map { ["-o", $0] } ?? []) + [url]
            let result = try await ProcessRunner.run("/usr/bin/curl", arguments, timeout: .seconds(seconds + 10))
            guard result.exitCode == 0 else { throw MacServError("Couldn't download \(url): \(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))") }
            return result.stdout
        }
        let latest = try await fetch(AdGuardRecipe.latestReleaseAPI)
        guard let tag = (try? JSONSerialization.jsonObject(with: Data(latest.utf8)) as? [String: Any])?["tag_name"] as? String,
              AdGuardRecipe.isTag(tag) else {
            throw MacServError("Couldn't find AdGuard Home's newest release.")
        }
        _ = try await fetch(AdGuardRecipe.downloadURL(tag: tag), to: "\(scratch)/adguard.zip", seconds: 600)
        _ = try await fetch(AdGuardRecipe.keyURL, to: "\(scratch)/key.asc")
        let unzip = try await ProcessRunner.run("/usr/bin/ditto", ["-x", "-k", "\(scratch)/adguard.zip", "\(scratch)/unpacked"], timeout: .seconds(120))
        let program = "\(scratch)/unpacked/AdGuardHome/AdGuardHome"
        guard unzip.exitCode == 0, FileManager.default.fileExists(atPath: program) else {
            throw MacServError("AdGuard Home's download wasn't what MacServ expected.")
        }
        let check = try await ProcessRunner.run(sqv, ["--keyring", "\(scratch)/key.asc", "--signature-file", program + ".sig", program], timeout: .seconds(60))
        let signer = check.stdout.split(separator: "\n").map(String.init).first(where: MediaWikiRecipe.isFingerprint)
        guard check.exitCode == 0, signer == AdGuardRecipe.releaseKeyFingerprint else {
            throw MacServError("AdGuard Home \(tag) didn't pass the signature check, so it wasn't used. \(check.stderr.prefix(300))")
        }
        return AdGuardDownload(tag: tag, binary: try Data(contentsOf: URL(fileURLWithPath: program)))
    }

    func installAdGuard(_ request: AppRequest, app: inout InstalledApp, undo: inout [@MainActor () async -> Void], model: AppModel) async throws {
        guard let prefix = model.homebrew.prefix else { throw MacServError("Homebrew is needed.") }
        let port = AppRecipes.freePort(excluding: Set(installed.compactMap(\.port)).union(model.containers.containers.flatMap { $0.ports.map(\.hostPort) }))
        app.port = port
        app.daemonLabels = [AdGuardRecipe.label]
        app.rootFolder = AdGuardRecipe.folder

        try await runStep(2) {
            let download = try await downloadAdGuard(model: model)
            app.installedVersion = download.tag
            activity.add("Apps", "AdGuard Home \(download.tag) is signed by AdGuard's release key \(AdGuardRecipe.releaseKeyFingerprint).")
            // bcrypt, as AdGuard expects; the password goes in through standard input.
            let hash = try await ProcessRunner.run("\(prefix)/opt/httpd/bin/htpasswd", ["-niBC", "10", request.adminUser],
                                                   input: Data((request.adminPassword + "\n").utf8), timeout: .seconds(30))
            let line = hash.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            guard hash.exitCode == 0, let separator = line.firstIndex(of: ":") else { throw MacServError("Couldn't set AdGuard Home's password.") }
            try await model.helper.createDirectory(AdGuardRecipe.folder, mode: 0o700)
            undo.append { try? await model.helper.removeFile(AdGuardRecipe.folder) }
            try await model.helper.writeFile(AdGuardRecipe.binary, contents: download.binary, mode: 0o755)
            let config = AdGuardRecipe.config(webPort: port, dnsAddress: request.dnsAddress, user: request.adminUser,
                                              passwordHash: String(line[line.index(after: separator)...]))
            try await model.helper.writeFile(AdGuardRecipe.config, contents: Data(config.utf8), mode: 0o600)
        }

        try await runStep(3) {
            let spec = DaemonSpec(label: AdGuardRecipe.label, programArguments: AdGuardRecipe.programArguments(),
                                  workingDirectory: AdGuardRecipe.folder, keepAlive: true, runAtLoad: true)
            try await model.helper.installDaemon(spec)
            undo.append { try? await model.helper.removeDaemon(AdGuardRecipe.label) }
            try await model.helper.startDaemon(AdGuardRecipe.label)
            try await waitForAnswer(port: port, seconds: 120, what: "AdGuard Home")
            // Its DNS should answer on the address. An ANY query is one it answers itself
            // (refusing it), so this works even if its upstream servers can't be reached from here.
            var answered = false
            for _ in 0..<10 where !answered {
                let dig = try? await ProcessRunner.run("/usr/bin/dig", ["@\(request.dnsAddress)", "+time=2", "+tries=1", "example.com", "ANY"], timeout: .seconds(10))
                answered = dig?.stdout.contains("status:") == true
                if !answered { try? await Task.sleep(for: .seconds(1)) }
            }
            guard answered else {
                throw MacServError("AdGuard Home started, but its DNS doesn't answer on \(request.dnsAddress). Something else may be using port 53 there; its log (Manage › Log…) may say why.")
            }
        }
    }

    /// Replaces AdGuard Home's program with the newest checked release and restarts it.
    func updateAdGuard(_ app: InstalledApp, model: AppModel) async throws {
        let download = try await downloadAdGuard(model: model)
        try await model.helper.writeFile(AdGuardRecipe.binary, contents: download.binary, mode: 0o755)
        try await model.helper.restartDaemon(AdGuardRecipe.label)
        if let index = installed.firstIndex(where: { $0.id == app.id }) {
            installed[index].installedVersion = download.tag
            try save()
        }
        activity.add("Apps", "AdGuard Home is now \(download.tag).")
    }
}
#endif
#endif
