import Foundation

/// Settings › Helper › Remove MacServ from This Mac: undoes everything MacServ set up, so the Mac
/// is as it was before (apart from Homebrew's packages, which are yours to keep or remove).
///
/// It deletes MacServ's services and their data (databases included), containers and their
/// volumes, hidden accounts, test addresses, trust in its test certificates, and its settings.
/// It never touches website folders, folders chosen for apps, file shares, sharing accounts or
/// groups, or Homebrew. Each step carries on if another fails, and the failures are reported.
@MainActor
enum Uninstaller {
    struct Outcome {
        var problems: [String] = []
    }

    /// What's removed, for the confirmation.
    static let removes = [
        "Every service MacServ runs, and its jobs: Web, PHP, MariaDB, PostgreSQL, Valkey, Sign-in, backups, scheduled tasks, Prevent sleep, the dashboard and apps' services",
        "Databases and everything else in /Library/MacServ, and MacServ's settings in /Library/Application Support/MacServ",
        "MacServ's containers and their volumes (apps' data in containers)",
        "MacServ's hidden accounts, its test addresses in /etc/hosts, and this Mac's trust in its test certificates",
        "Your MacServ settings, and its privileged helper",
    ]

    /// What's kept, for the confirmation.
    static let keeps = [
        "Website folders and folders you chose for apps",
        "File shares, sharing-only accounts and groups (they're macOS's own)",
        "Homebrew and the packages MacServ installed (remove them with brew uninstall if you like)",
        "Logs in /Library/Logs/MacServ",
    ]

    static func removeEverything(model: AppModel, step: (String) -> Void) async -> Outcome {
        var outcome = Outcome()
        func attempt(_ what: String, _ body: () async throws -> Void) async {
            do { try await body() } catch { outcome.problems.append("\(what): \(error.localizedDescription)") }
        }
        let helper = model.helper
        guard helper.isReady else {
            outcome.problems.append("The helper isn't running, so nothing was removed. Turn it on (Settings › Helper), then try again.")
            return outcome
        }
        model.monitor.stop()

        step("Deleting containers and their volumes")
        for container in model.containers.containers {
            if let error = await model.containers.delete(container, deleteVolumes: true) {
                outcome.problems.append("\(container.name): \(error)")
            }
        }
        if model.containers.systemRunning { await model.containers.stopSystem() }

        step("Removing apps' login items")
        for label in model.apps.installed.compactMap(\.launchAgentLabel) {
            await AppsStore.removeLaunchAgent(label, path: AppsStore.jellyfinAgentPath)
        }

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
        for root in PathPolicy.writableRoots {
            for entry in (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? [] {
                await attempt("\(root)/\(entry)") { try await helper.removeFile("\(root)/\(entry)") }
            }
        }
        // Sign-in's Authelia build lives in Homebrew's var folder, which is yours.
        if let prefix = model.homebrew.prefix {
            try? FileManager.default.removeItem(atPath: prefix + "/var/macserv")
        }
        SettingsFile.isFrozen = true
        try? FileManager.default.removeItem(at: SettingsFile.directory)
        if let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: caches.appendingPathComponent("MacServ"))
        }
        UserDefaults.standard.removePersistentDomain(forName: MSConstants.appBundleIdentifier)

        step("Removing the helper")
        await helper.unregister()
        model.activity.add("MacServ", outcome.problems.isEmpty
            ? "Removed MacServ from this Mac. Quit it and move it to the Bin."
            : "Removed MacServ from this Mac, with \(outcome.problems.count) problem(s).", isError: !outcome.problems.isEmpty)
        return outcome
    }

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
