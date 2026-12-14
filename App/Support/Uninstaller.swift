#if SYSTEM_SERVICES
import Foundation

/// Settings › Helper › Remove MacServ from This Mac: undoes what MacServ set up.
///
/// It deletes MacServ's services and their data (databases included, but not their backups),
/// containers and their volumes, hidden accounts, test addresses, trust in its test certificates,
/// and its settings. It never touches website folders, folders chosen for apps, file shares,
/// sharing accounts or groups, or Homebrew. Settings it changed in macOS itself (macOS's own
/// Apache switched off, Power's schedules and energy settings) stay as they are. Each step
/// carries on if another fails, and the failures are reported.
@MainActor
enum Uninstaller {
    struct Outcome {
        var problems: [String] = []
    }

    /// What's removed, for the confirmation.
    static let removes = [
        "Every service MacServ runs, and its jobs: Web, PHP, MariaDB, PostgreSQL, Valkey, Sign-in, backups, scheduled tasks, Prevent sleep, the dashboard, the Docker-compatible API and apps' services",
        "Databases and everything else in /Library/MacServ, and MacServ's settings in /Library/Application Support/MacServ",
        "MacServ's containers and their volumes (apps' data in containers)",
        "MacServ's hidden accounts, its test addresses in /etc/hosts, and this Mac's trust in its test certificates",
        "Your MacServ settings, the passwords it kept in your keychain (Valkey's and the mail server's), and its privileged helper",
    ]

    /// What's kept, for the confirmation.
    static let keeps = [
        "Website folders and folders you chose for apps",
        "File shares, sharing-only accounts and groups (they're macOS's own)",
        "Homebrew and the packages MacServ installed (remove them with brew uninstall if you like)",
        "Database backups made by MacServ, in /Library/MacServ/mariadb/backups and /Library/MacServ/postgresql/backups",
        "Logs in /Library/Logs/MacServ",
        "Settings MacServ changed in macOS itself, unless you choose below: macOS's own Apache stays off, and Power's schedules and energy settings stay as set",
    ]

    /// What to put back in macOS itself, if the person removing MacServ asks.
    struct PutBack: Sendable {
        /// Turn macOS's own Apache on again (it's off on a new Mac; only for someone who used it).
        var apache = false
        /// Energy settings back to macOS's defaults, and no repeating power schedule.
        var power = false
    }

    static func removeEverything(model: AppModel, putBack: PutBack = PutBack(), step: (String) -> Void) async -> Outcome {
        var outcome = Outcome()
        func attempt(_ what: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { outcome.problems.append("\(what): \(error.localizedDescription)") }
        }
        let helper = model.helper
        guard helper.isReady else {
            outcome.problems.append("The helper isn't running, so nothing was removed. Turn it on (Settings › Helper), then try again.")
            return outcome
        }
        await model.monitor.stop()

        #if SYSTEM_SERVICES
        step("Deleting containers and their volumes")
        for container in model.containers.containers {
            if let error = await model.containers.delete(container, deleteVolumes: true) {
                outcome.problems.append("\(container.name): \(error)")
            }
        }
        if model.containers.systemRunning { await model.containers.stopSystem() }

        step("Removing apps' login items")
        if model.containers.dockerAPIIsOn { try? await model.containers.setDockerAPI(false) }
        for label in model.apps.installed.compactMap(\.launchAgentLabel) {
            await AppsStore.removeLaunchAgent(label, path: AppsStore.jellyfinAgentPath)
        }
        #endif

        step("Taking away trust in test certificates")
        await model.certificates.untrustAll()

        #if TEST_ADDRESSES
        step("Removing test addresses from /etc/hosts")
        await attempt("Test addresses") { try await helper.setLocalHostNames([]) }
        #endif

        step("Stopping and removing services")
        for label in installedJobLabels() {
            await attempt(label) { try await helper.removeDaemon(label) }
        }

        step("Deleting hidden accounts")
        for account in siteAccounts() {
            await attempt(account) { try await helper.deleteSiteAccount(account) }
        }

        step("Deleting data and settings")
        // Everything in MacServ's folders, apart from the databases' backups.
        func remove(_ path: String) async {
            if keptPaths.contains(path) { return }
            guard keptPaths.contains(where: { $0.hasPrefix(path + "/") }) else {
                await attempt(path) { try await helper.removeFile(path) }
                return
            }
            do {
                for entry in try FileManager.default.contentsOfDirectory(atPath: path) { await remove(path + "/" + entry) }
            } catch {
                outcome.problems.append("\(path): couldn't look inside it (\(error.localizedDescription)), so it was left.")
            }
        }
        for root in PathPolicy.writableRoots where FileManager.default.fileExists(atPath: root) {
            do {
                for entry in try FileManager.default.contentsOfDirectory(atPath: root) { await remove(root + "/" + entry) }
            } catch {
                outcome.problems.append("\(root): couldn't look inside it (\(error.localizedDescription)), so it was left.")
            }
        }
        // Sign-in's Authelia build lives in Homebrew's var folder, which is yours.
        if let prefix = model.homebrew.prefix {
            try? FileManager.default.removeItem(atPath: prefix + "/var/macserv")
        }
        SettingsFile.isFrozen = true
        try? FileManager.default.removeItem(at: SettingsFile.directory)
        for account in [ValkeyModule.keychainAccount, MailSettings.keychainAccount] { Keychain.deletePassword(for: account) }
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("MacServ"))
        }
        UserDefaults.standard.removePersistentDomain(forName: MSConstants.appBundleIdentifier)

        if putBack.power {
            step("Putting Power back to macOS's defaults")
            await attempt("Power settings") { try await helper.restorePowerDefaults() }
        }
        if putBack.apache {
            step("Turning macOS's own Apache back on")
            for label in MSConstants.conflictingSystemServices.sorted() {
                await attempt("macOS's Apache") { try await helper.enableSystemService(label) }
            }
        }

        step("Removing the helper")
        await helper.unregister()
        model.activity.add("MacServ", outcome.problems.isEmpty
            ? "Removed MacServ from this Mac. Quit it and move it to the Bin."
            : "Removed MacServ from this Mac, with \(outcome.problems.count) problem(s).", isError: !outcome.problems.isEmpty)
        return outcome
    }

    /// Kept: backups of databases, which you may want on this Mac or another.
    static var keptPaths: [String] { [MariaDBPaths.backupsDirectory, PostgreSQLPaths.backupsDirectory] }

    /// MacServ's launchd jobs, from their plists.
    static func installedJobLabels() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: MSConstants.launchDaemonsDirectory)) ?? []
        return files.filter { $0.hasPrefix(MSConstants.managedLabelPrefix) && $0.hasSuffix(".plist") }
            .map { String($0.dropLast(".plist".count)) }
            .filter { (try? DaemonSpec.validate(label: $0)) != nil }
            .sorted()
    }

    /// Accounts named like MacServ's (the helper deletes only those it made).
    static func siteAccounts() -> [String] {
        var names: [String] = []
        setpwent()
        while let entry = getpwent() {
            let name = String(cString: entry.pointee.pw_name)
            if (try? SiteAccounts.validate(name: name)) != nil { names.append(name) }
        }
        endpwent()
        return names.sorted()
    }
}
#endif
