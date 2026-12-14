#if SYSTEM_SERVICES
import AppKit
import Foundation
import Observation

/// Moving MacServ to another Mac: an export of everything into one encrypted file, and an import
/// that sets a new MacServ up from it. See ExportManifest for what's in an export and why some
/// things are left out (certificates' private keys, sign-in, accounts' passwords).
///
/// Importing happens in two parts. The first puts back settings and passwords, then MacServ opens
/// again so every pane loads them. The second ("Finish Import") installs and starts the services,
/// then restores databases, folders, volumes, containers, apps, tasks and shares, each a step that
/// can be run again: it skips what's already there.
@MainActor @Observable
final class MigrationStore {
    struct PendingImport: Codable, Equatable, Sendable {
        var folder: String
        var manifest: ExportManifest
        var needHTTPS: [String] = []
        var switchedOff: [String] = []
        /// Steps finished, by ID, and what each said.
        var finished: [String: String] = [:]
        var failed: [String: String] = [:]
    }

    enum Step: Equatable, Sendable, Identifiable {
        case service(String), database(ExportManifest.Database), folders, volumes, containers, apps, tasks, shares
        var id: String {
            switch self {
            case .service(let id): "service-\(id)"
            case .database(let database): "database-\(database.engine)"
            case .folders: "folders"
            case .volumes: "volumes"
            case .containers: "containers"
            case .apps: "apps"
            case .tasks: "tasks"
            case .shares: "shares"
            }
        }
        var title: String {
            switch self {
            case .service(let id): "Install and start \(Wizard.Step.serviceNames[id] ?? id)"
            case .database(let database): "Restore \(database.engine == "mariadb" ? "MariaDB" : "PostgreSQL")'s databases (\(database.names.count))"
            case .folders: "Put back websites' and apps' folders"
            case .volumes: "Put back container volumes"
            case .containers: "Set up containers"
            case .apps: "Put back the Apps list"
            case .tasks: "Schedule tasks and backups"
            case .shares: "Share folders again"
            }
        }
    }

    private(set) var isWorking = false
    private(set) var status: String?
    private(set) var fraction: Double?
    var lastError: String?
    private(set) var pending: PendingImport?
    /// An export opened for import, before it's applied.
    private(set) var opened: (folder: String, manifest: ExportManifest)?

    static let pendingName = "pending-import"
    static var importsDirectory: URL { SettingsFile.directory.appendingPathComponent("Import", isDirectory: true) }

    private let activity: ActivityLog

    init(activity: ActivityLog) {
        self.activity = activity
        pending = SettingsFile.load(PendingImport.self, name: Self.pendingName)
    }

    // MARK: - Export

    func export(to destination: URL, passphrase: String, model: AppModel) async -> Bool {
        guard !isWorking else { return false }
        do { try ExportCrypto.validate(passphrase: passphrase) } catch { lastError = error.localizedDescription; return false }
        isWorking = true
        lastError = nil
        defer { isWorking = false; status = nil; fraction = nil }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-export-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        activity.add("Export", "Exporting MacServ to \(destination.lastPathComponent)…")
        do {
            try makePrivateDirectory(staging)
            let manifest = try await collect(into: staging, model: model)
            let data = try JSONEncoder.pretty.encode(manifest)
            try data.write(to: staging.appendingPathComponent("manifest.json"))

            status = "Packing…"
            let archive = staging.appendingPathExtension("tar")
            defer { try? FileManager.default.removeItem(at: archive) }
            try await tar(["-cf", archive.path, "-C", staging.path, "."])
            status = "Encrypting…"
            let output = destination
            try await Task.detached(priority: .userInitiated) {
                if FileManager.default.fileExists(atPath: output.path) { try FileManager.default.removeItem(at: output) }
                try ExportCrypto.encrypt(archive, to: output, passphrase: passphrase)
            }.value
            activity.add("Export", "Exported MacServ to \(destination.path). Keep the passphrase safe: without it the file can't be opened, and with it anyone can read the passwords inside.")
            if !manifest.notes.isEmpty { activity.add("Export", "Not in the export: " + manifest.notes.joined(separator: " ")) }
            return true
        } catch {
            lastError = error.localizedDescription
            activity.add("Export", "The export failed: \(error.localizedDescription)", isError: true)
            try? FileManager.default.removeItem(at: destination)
            return false
        }
    }

    private func collect(into staging: URL, model: AppModel) async throws -> ExportManifest {
        let manager = FileManager.default
        var manifest = ExportManifest()
        manifest.macName = Host.current().localizedName ?? ""
        manifest.macServVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        manifest.components = Component.allCases.filter { model.components.isEnabled($0) }.map(\.rawValue)
        manifest.services = ["apache", "php", "mariadb", "postgresql", "valkey"].filter { id in
            model.controller(id: id)?.isPackageInstalled == true && Component(rawValue: id).map(model.components.isEnabled) != false
        }

        // Settings, and your own app profiles.
        status = "Settings…"
        let settings = staging.appendingPathComponent("settings")
        try makePrivateDirectory(settings)
        for file in (try? manager.contentsOfDirectory(atPath: SettingsFile.directory.path)) ?? [] where file.hasSuffix(".json") {
            let name = String(file.dropLast(5))
            guard name != Self.pendingName else { continue }
            try manager.copyItem(at: SettingsFile.directory.appendingPathComponent(file), to: settings.appendingPathComponent(file))
            manifest.settingsFiles.append(name)
            if let note = MigrationPlan.leftOut[name] { manifest.notes.append(note) }
        }
        if manager.fileExists(atPath: ProfileCatalog.myDirectory) {
            try manager.copyItem(atPath: ProfileCatalog.myDirectory, toPath: settings.appendingPathComponent("Profiles").path)
        }

        // Passwords from your keychain.
        let passwords = Dictionary(uniqueKeysWithValues: Keychain.accounts().compactMap { account in Keychain.password(for: account).map { (account, $0) } })
        try JSONEncoder.pretty.encode(passwords).write(to: staging.appendingPathComponent("keychain.json"))

        // A fresh backup of each database server.
        if let controller = model.controller(id: "mariadb"), controller.isRunning, let module = controller.module as? MariaDBModule {
            status = "Backing up MariaDB…"
            try await module.backUpNow(in: model.context)
            if let backup = module.backups().first(where: { !$0.name.hasSuffix("before-restore") }) {
                try copyBackup(backup.folder, engine: "mariadb", to: staging)
                manifest.databases.append(.init(engine: "mariadb", folder: backup.name, names: backup.databases))
            }
        }
        if let controller = model.controller(id: "postgresql"), controller.isRunning, let module = controller.module as? PostgreSQLModule {
            status = "Backing up PostgreSQL…"
            try await module.backUpNow(in: model.context)
            if let backup = module.backups().first(where: { !$0.name.hasSuffix("before-restore") }) {
                try copyBackup(backup.folder, engine: "postgresql", to: staging)
                manifest.databases.append(.init(engine: "postgresql", folder: backup.name, names: backup.databases))
            }
        }

        // Websites' and apps' folders.
        let web = model.controller(id: "apache")?.module as? ApacheModule
        manifest.folders = MigrationPlan.folders(sites: web?.settings.sites ?? [], apps: model.apps.installed,
                                                 defaultDocumentRoot: ApacheSettings.defaultDocumentRoot)
            .filter { manager.fileExists(atPath: $0.path) }
        try makePrivateDirectory(staging.appendingPathComponent("folders"))
        for (index, folder) in manifest.folders.enumerated() {
            status = "Copying \(folder.path) (\(index + 1) of \(manifest.folders.count))…"
            try await tar(["-cf", staging.appendingPathComponent(folder.archive).path, "-C", folder.path, "."])
        }
        let chosen = model.containers.containers.flatMap(\.mounts).filter(\.chosen).map(\.hostPath)
        if !chosen.isEmpty {
            manifest.notes.append("Folders of yours that apps use aren't copied (move them yourself, to the same place): " + Set(chosen).sorted().joined(separator: ", ") + ".")
        }

        // Container volumes.
        let volumes = Set(model.containers.containers.flatMap(\.volumeNames)).intersection(model.containers.volumes.map(\.name)).sorted()
        if !volumes.isEmpty {
            let folder = staging.appendingPathComponent("volumes")
            try makePrivateDirectory(folder)
            for (index, volume) in volumes.enumerated() {
                status = "Copying the volume \(volume) (\(index + 1) of \(volumes.count))…"
                try await model.containers.archiveVolume(volume, into: folder.path)
            }
            manifest.volumes = volumes
        }

        // Certificates, shares and accounts: listed, for putting back by hand or by the import.
        manifest.certificates = model.certificates.certificates.map { .init(name: $0.name, domains: $0.domains, kind: $0.kind.rawValue, email: $0.email) }
        if model.components.isEnabled(.fileSharing) {
            await model.fileSharing.refresh()
            manifest.shares = model.fileSharing.shares.map { share in
                .init(spec: ShareSpec(name: share.name, path: share.path, readOnly: share.readOnly, guestAccess: share.guestAccess,
                                      encrypted: share.encrypted, timeMachine: model.fileSharing.timeMachine.contains(share.path)),
                      access: model.fileSharing.access[share.path] ?? [])
            }
            await model.directory.refresh()
            manifest.accounts = model.directory.users.filter(\.isSharingOnly).map(\.shortName)
            if !manifest.accounts.isEmpty {
                manifest.notes.append("Accounts' passwords can't be exported: make these accounts again in Users & Groups before finishing the import, so their shares include them: " + manifest.accounts.joined(separator: ", ") + ".")
            }
        }
        let others = model.apps.installed.filter { !Self.restorableApp($0, model: model) }.map(\.name)
        if !others.isEmpty { manifest.notes.append("These apps need installing again on the new Mac (their data folders are in the export): " + others.joined(separator: ", ") + ".") }
        return manifest
    }

    /// Apps the import puts back: ones in containers, and WordPress and MediaWiki (files and database).
    static func restorableApp(_ app: InstalledApp, model: AppModel) -> Bool {
        app.containerID != nil || ["wordpress", "mediawiki"].contains(app.appID)
    }

    private func copyBackup(_ folder: String, engine: String, to staging: URL) throws {
        let target = staging.appendingPathComponent("databases/\(engine)")
        try makePrivateDirectory(target)
        try FileManager.default.copyItem(atPath: folder, toPath: target.appendingPathComponent((folder as NSString).lastPathComponent).path)
    }

    // MARK: - Import: opening

    /// Decrypts and unpacks an export, and reads what's in it. Nothing is changed yet.
    func open(_ file: URL, passphrase: String, model: AppModel) async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        lastError = nil
        defer { isWorking = false; status = nil; fraction = nil }
        let id = UUID().uuidString
        let folder = Self.importsDirectory.appendingPathComponent(id)
        let archive = Self.importsDirectory.appendingPathComponent("\(id).tar")
        do {
            if let refusal = refusal(model: model) { throw MacServError(refusal) }
            try makePrivateDirectory(Self.importsDirectory)
            status = "Decrypting…"
            try await Task.detached(priority: .userInitiated) {
                try ExportCrypto.decrypt(file, to: archive, passphrase: passphrase)
            }.value
            defer { try? FileManager.default.removeItem(at: archive) }
            status = "Unpacking…"
            try makePrivateDirectory(folder)
            // bsdtar leaves out absolute paths and "..", so nothing lands outside the folder.
            try await tar(["-xf", archive.path, "-C", folder.path])
            let data = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
            let manifest = try JSONDecoder.iso.decode(ExportManifest.self, from: data)
            guard manifest.version <= ExportManifest.currentVersion else {
                throw MacServError("This export was made by a newer MacServ. Update MacServ, then import it.")
            }
            if let old = opened { try? FileManager.default.removeItem(atPath: old.folder) }
            opened = (folder.path, manifest)
            return true
        } catch {
            try? FileManager.default.removeItem(at: folder)
            lastError = error.localizedDescription
            return false
        }
    }

    func closeOpened() {
        if let opened { try? FileManager.default.removeItem(atPath: opened.folder) }
        opened = nil
    }

    func refusal(model: AppModel) -> String? {
        if pending != nil { return "An import is already waiting to be finished." }
        let sites = (model.controller(id: "apache")?.module as? ApacheModule)?.settings.sites ?? []
        return MigrationPlan.refusal(sites: sites, apps: model.apps.installed, containers: model.containers.containers)
    }

    // MARK: - Import: settings, then open again

    /// Puts back settings and passwords, keeping the current settings in a dated folder, then
    /// opens MacServ again so they're loaded.
    func applyOpened(model: AppModel) async -> Bool {
        guard let opened, !isWorking else { return false }
        isWorking = true
        lastError = nil
        defer { isWorking = false }
        let manager = FileManager.default
        let source = URL(fileURLWithPath: opened.folder)
        do {
            if let refusal = refusal(model: model) { throw MacServError(refusal) }
            // The current settings, kept.
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withFullDate, .withTime]
            let kept = SettingsFile.directory.appendingPathComponent("Before import \(formatter.string(from: Date()).replacingOccurrences(of: ":", with: ""))")
            try makePrivateDirectory(kept)
            for file in (try? manager.contentsOfDirectory(atPath: SettingsFile.directory.path)) ?? [] where file.hasSuffix(".json") {
                try manager.copyItem(at: SettingsFile.directory.appendingPathComponent(file), to: kept.appendingPathComponent(file))
            }

            var pending = PendingImport(folder: opened.folder, manifest: opened.manifest)
            let settings = source.appendingPathComponent("settings")
            for name in opened.manifest.settingsFiles where MigrationPlan.importedSettings.contains(name) {
                let file = settings.appendingPathComponent("\(name).json")
                if name == "apache" {
                    let web = try JSONDecoder().decode(ApacheSettings.self, from: Data(contentsOf: file))
                    let prepared = MigrationPlan.prepareWeb(web)
                    pending.needHTTPS = prepared.needHTTPS
                    pending.switchedOff = prepared.switchedOff
                    try SettingsFile.save(prepared.settings, name: name)
                } else {
                    let target = SettingsFile.directory.appendingPathComponent("\(name).json")
                    if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
                    try manager.copyItem(at: file, to: target)
                }
            }
            let profiles = settings.appendingPathComponent("Profiles")
            if manager.fileExists(atPath: profiles.path) {
                try manager.createDirectory(atPath: ProfileCatalog.myDirectory, withIntermediateDirectories: true)
                for file in (try? manager.contentsOfDirectory(atPath: profiles.path)) ?? [] where MigrationPlan.isSafeMember(file) {
                    let target = ProfileCatalog.myDirectory + "/" + file
                    if !manager.fileExists(atPath: target) { try manager.copyItem(atPath: profiles.appendingPathComponent(file).path, toPath: target) }
                }
            }
            if let data = try? Data(contentsOf: source.appendingPathComponent("keychain.json")),
               let passwords = try? JSONDecoder().decode([String: String].self, from: data) {
                for (account, password) in passwords { try Keychain.setPassword(password, for: account) }
            }
            for component in Component.allCases {
                model.components.set(component, enabled: opened.manifest.components.contains(component.rawValue))
            }
            try SettingsFile.save(pending, name: Self.pendingName)
            self.pending = pending
            self.opened = nil
            activity.add("Import", "Settings imported from \(opened.manifest.macName.isEmpty ? "the export" : opened.manifest.macName). MacServ opens again to load them; then click Finish Import.")
            relaunch()
            return true
        } catch {
            lastError = error.localizedDescription
            activity.add("Import", "The import failed: \(error.localizedDescription)", isError: true)
            return false
        }
    }

    private func relaunch() {
        let bundle = URL(fileURLWithPath: Bundle.main.bundlePath)
        // Quit first: two copies at once would both write settings.
        let script = "sleep 2; /usr/bin/open \"$0\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, bundle.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: - Import: finishing

    /// The steps to finish the pending import, in order.
    var steps: [Step] {
        guard let manifest = pending?.manifest else { return [] }
        var steps = manifest.services.map(Step.service)
        steps += manifest.databases.map(Step.database)
        if !manifest.folders.isEmpty { steps.append(.folders) }
        if !manifest.volumes.isEmpty { steps.append(.volumes) }
        if manifest.settingsFiles.contains("containers") { steps.append(.containers) }
        if manifest.settingsFiles.contains("apps") { steps.append(.apps) }
        if manifest.settingsFiles.contains("tasks") || manifest.settingsFiles.contains("backups") { steps.append(.tasks) }
        if !manifest.shares.isEmpty { steps.append(.shares) }
        return steps
    }

    /// Runs the steps not yet finished. A failed step doesn't stop the others that don't need it.
    func finish(model: AppModel) async {
        guard var pending, !isWorking else { return }
        isWorking = true
        lastError = nil
        defer { isWorking = false; status = nil }
        for step in steps where pending.finished[step.id] == nil {
            // Later steps need the services; without one, stop and say so.
            if case .service = step {} else if steps.contains(where: { if case .service = $0 { return pending.failed[$0.id] != nil } else { return false } }) { break }
            status = step.title + "…"
            do {
                let note = try await perform(step, pending: pending, model: model)
                pending.finished[step.id] = note
                pending.failed[step.id] = nil
            } catch {
                pending.failed[step.id] = error.localizedDescription
                activity.add("Import", "\(step.title): \(error.localizedDescription)", isError: true)
            }
            self.pending = pending
            try? SettingsFile.save(pending, name: Self.pendingName)
        }
        if steps.allSatisfy({ pending.finished[$0.id] != nil }) { activity.add("Import", "The import is finished.") }
    }

    /// Ends the import: deletes its unpacked copy (with the passwords in it) and the reminder.
    func endImport() {
        if let pending { try? FileManager.default.removeItem(atPath: pending.folder) }
        try? FileManager.default.removeItem(at: SettingsFile.directory.appendingPathComponent("\(Self.pendingName).json"))
        pending = nil
    }

    private func perform(_ step: Step, pending: PendingImport, model: AppModel) async throws -> String {
        let manager = FileManager.default
        let source = URL(fileURLWithPath: pending.folder)
        switch step {
        case .service(let id):
            _ = try await model.apps.prepareMacService(id, model: model)
            return "Running."

        case .database(let database):
            let from = source.appendingPathComponent("databases/\(database.engine)/\(database.folder)")
            guard MigrationPlan.isSafeMember(database.folder), manager.fileExists(atPath: from.path) else { throw MacServError("The export's database backup is missing.") }
            let backupsDirectory = database.engine == "mariadb" ? MariaDBPaths.backupsDirectory : PostgreSQLPaths.backupsDirectory
            let target = backupsDirectory + "/" + database.folder
            if !manager.fileExists(atPath: target) {
                try await model.helper.createDirectory(target, mode: 0o750, group: "admin")
                for file in (try? manager.contentsOfDirectory(atPath: from.path)) ?? [] where MigrationPlan.isSafeMember(file) {
                    let path = from.appendingPathComponent(file)
                    let size = (try? manager.attributesOfItem(atPath: path.path)[.size] as? Int64) ?? 0
                    guard size < 2 << 30 else {
                        throw MacServError("\(file) is too big to copy this way (over 2 GB). Restore it by hand from \(path.path).")
                    }
                    let data = try Data(contentsOf: path, options: .mappedIfSafe)
                    try await model.helper.writeFile(target + "/" + file, contents: data, mode: 0o640, group: "admin")
                }
            }
            var restored: [String] = []
            if database.engine == "mariadb" {
                guard let module = model.controller(id: "mariadb")?.module as? MariaDBModule,
                      let backup = module.backups().first(where: { $0.folder == target }) else { throw MacServError("MariaDB can't see the copied backup.") }
                // Its users (with their passwords' hashes) first, so the apps can log in.
                if let users = try? Data(contentsOf: from.appendingPathComponent("users.sql.gz")), let sql = try await gunzip(users) {
                    for line in sql.split(separator: "\n") where ["CREATE USER", "GRANT", "ALTER USER", "SET DEFAULT ROLE"].contains(where: { line.hasPrefix($0) }) {
                        _ = try? await module.query(String(line), in: model.context)
                    }
                }
                for name in backup.databases where database.names.contains(name) {
                    try await module.restore(name, from: backup, in: model.context)
                    restored.append(name)
                }
            } else {
                guard let module = model.controller(id: "postgresql")?.module as? PostgreSQLModule,
                      let backup = module.backups().first(where: { $0.folder == target }) else { throw MacServError("PostgreSQL can't see the copied backup.") }
                for name in backup.databases where database.names.contains(name) {
                    try await module.restore(name, from: backup, in: model.context)
                    restored.append(name)
                }
            }
            return "Restored " + (restored.isEmpty ? "nothing" : restored.joined(separator: ", ")) + "."

        case .folders:
            var skipped: [String] = []
            for folder in pending.manifest.folders {
                guard MigrationPlan.isSafeMember(folder.archive), PathPolicy.isCleanAbsolutePath(folder.path) else { continue }
                let contents = try? manager.contentsOfDirectory(atPath: folder.path)
                guard MigrationPlan.canRestore(folder: folder.path, contents: contents) else { skipped.append(folder.path); continue }
                try manager.createDirectory(atPath: folder.path, withIntermediateDirectories: true)
                status = "Putting back \(folder.path)…"
                try await tar(["-xpf", source.appendingPathComponent(folder.archive).path, "-C", folder.path])
            }
            return skipped.isEmpty ? "Done." : "Left as they were (not empty): " + skipped.joined(separator: ", ")

        case .volumes:
            let containers = try exportedContainers(source)
            var skipped: [String] = []
            for volume in pending.manifest.volumes {
                if model.containers.volumes.contains(where: { $0.name == volume }) { skipped.append(volume); continue }
                status = "Putting back the volume \(volume)…"
                let owner = containers.first { $0.volumeNames.contains(volume) }?.id
                try await model.containers.restoreVolume(volume, containerID: owner, from: source.appendingPathComponent("volumes").path)
            }
            return skipped.isEmpty ? "Done." : "Already here, left as they were: " + skipped.joined(separator: ", ")

        case .containers:
            var made: [String] = []
            for container in try exportedContainers(source) where !model.containers.containers.contains(where: { $0.id == container.id || $0.name == container.name }) {
                if let error = await model.containers.apply(container) { throw MacServError("\(container.name): \(error)") }
                made.append(container.name)
            }
            return made.isEmpty ? "Nothing to do." : "Set up " + made.joined(separator: ", ") + "."

        case .apps:
            let data = try Data(contentsOf: source.appendingPathComponent("settings/apps.json"))
            let apps = try JSONDecoder().decode([InstalledApp].self, from: data).filter { Self.restorableApp($0, model: model) }
            let added = apps.filter { app in !model.apps.installed.contains { $0.id == app.id } }
            model.apps.installed += added.map { app in
                var app = app
                // HTTPS comes back with its certificate.
                if pending.needHTTPS.contains(app.domain) { app.url = "http://\(app.domain)/"; app.adminURL = app.url }
                app.testCertificateID = nil
                return app
            }
            try model.apps.save()
            return "Added " + (added.isEmpty ? "nothing" : added.map(\.name).joined(separator: ", ")) + "."

        case .tasks:
            let settings = source.appendingPathComponent("settings")
            let jobs = (try? JSONDecoder().decode([BackupJob].self, from: Data(contentsOf: settings.appendingPathComponent("backups.json")))) ?? []
            let tasks = (try? JSONDecoder().decode([ScheduledTask].self, from: Data(contentsOf: settings.appendingPathComponent("tasks.json")))) ?? []
            var problems: [String] = []
            for task in tasks where !jobs.contains(where: { $0.id == task.id }) && !model.tasks.tasks.contains(where: { $0.id == task.id }) {
                if !(await model.tasks.save(task)) { problems.append("\(task.name): \(model.tasks.lastError ?? "not scheduled")") }
            }
            for job in jobs where !model.backups.jobs.contains(where: { $0.id == job.id }) {
                if !(await model.backups.save(job)) { problems.append("\(job.name): \(model.backups.lastError ?? "not scheduled")") }
            }
            guard problems.isEmpty else { throw MacServError(problems.joined(separator: " ")) }
            return "Done."

        case .shares:
            if !model.components.isEnabled(.fileSharing) { model.components.set(.fileSharing, enabled: true) }
            await model.fileSharing.refresh()
            if !model.fileSharing.isEnabled { await model.fileSharing.setEnabled(true) }
            await model.directory.refresh()
            let users = Set(model.directory.users.map(\.shortName)), groups = Set(model.directory.groups.map(\.name))
            var notes: [String] = []
            for share in pending.manifest.shares where !model.fileSharing.shares.contains(where: { $0.name == share.spec.name }) {
                guard manager.fileExists(atPath: share.spec.path) else { notes.append("\(share.spec.name): \(share.spec.path) isn't on this Mac."); continue }
                let access = share.access.filter { $0.kind == .user ? users.contains($0.name) : groups.contains($0.name) }
                let missing = share.access.filter { !access.contains($0) }.map(\.name)
                if !missing.isEmpty { notes.append("\(share.spec.name) is shared without \(missing.joined(separator: ", ")), who aren't on this Mac.") }
                if !(await model.fileSharing.save(share.spec, access: access)) {
                    notes.append("\(share.spec.name): \(model.fileSharing.lastError ?? "not shared")")
                }
            }
            return notes.isEmpty ? "Done." : notes.joined(separator: " ")
        }
    }

    private func exportedContainers(_ source: URL) throws -> [ManagedContainer] {
        let file = source.appendingPathComponent("settings/containers.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        return try JSONDecoder().decode([ManagedContainer].self, from: Data(contentsOf: file))
    }

    // MARK: - Tools

    private func makePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    private func tar(_ arguments: [String]) async throws {
        let result = try await ProcessRunner.run("/usr/bin/tar", arguments, timeout: .seconds(6 * 3600))
        guard result.exitCode == 0 else {
            throw MacServError("tar couldn't copy the files: " + result.stderr.split(separator: "\n").prefix(5).joined(separator: " "))
        }
    }

    private func gunzip(_ data: Data) async throws -> String? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("macserv-users-\(UUID().uuidString).sql.gz")
        try data.write(to: file, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        defer { try? FileManager.default.removeItem(at: file) }
        let result = try await ProcessRunner.run("/usr/bin/gunzip", ["-c", file.path], timeout: .seconds(60))
        return result.exitCode == 0 ? result.stdout : nil
    }
}

private extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }
}
#endif
