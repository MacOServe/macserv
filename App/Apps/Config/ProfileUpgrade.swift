import Foundation

/// Bringing an installed container app up to a newer profile: its container is made again from
/// the new profile, keeping everything the install worked out (its name and port, volumes,
/// chosen folders, database, and the secrets and passwords in its settings, which most apps
/// can't lose: a new secret key or database password would lock them out of their own data).
///
/// Those values are only in the container's current settings, so they're recovered from there:
/// the new profile's settings are made with a marker for each value, and each marker's value is
/// read from the same setting in the container. If one can't be recovered (the profile now
/// builds that setting differently), the upgrade stops rather than guess.
enum ProfileUpgrade {
    struct Plan: Equatable, Sendable {
        var container: ManagedContainer
        /// What changes, in words, with no values (they may be secret).
        var changes: [String]
        /// Secrets the new profile adds (made new).
        var newSecrets: [String]
        /// Its database password isn't in a setting it already has, so its PostgreSQL role
        /// gets a new one: plan again with it in `Install.databasePassword`.
        var needsDatabasePassword = false
    }

    /// What's known about the install, besides its container.
    struct Install: Sendable {
        var appID: String
        var siteURL: String
        var domain: String
        /// Its PostgreSQL database (named after the container), and PostgreSQL's port.
        var postgres: (name: String, port: Int)? = nil
        /// Valkey's password, port and the app's database number.
        var valkey: (password: String, port: Int, database: Int)? = nil
        /// A new password just given to its PostgreSQL role (see Plan.needsDatabasePassword).
        var databasePassword: String? = nil
    }

    /// The container the new recipe makes, with the install's values. Throws if a value can't
    /// be recovered or the app would need something it wasn't installed with.
    static func plan(current: ManagedContainer, recipe: AppRecipes.ContainerRecipe, install: Install,
                     makeSecret: () -> String = { MariaDBSQL.generatePassword(length: 48) }) throws -> Plan {
        if recipe.needs.contains(.postgresql), install.postgres == nil {
            throw MacServError("This version needs PostgreSQL, which it wasn't installed with. Remove the app and install it again (its data is kept).")
        }
        if recipe.needs.contains(.valkey), install.valkey == nil {
            throw MacServError("This version needs Valkey, which it wasn't installed with. Remove the app and install it again (its data is kept).")
        }

        // Chosen folders stay chosen: matched by where they appear in the container.
        var request = AppRequest()
        request.domain = install.domain
        for mount in current.mounts where mount.chosen == true {
            if let folder = recipe.folders.first(where: { $0.path == mount.containerPath }) { request.folders[folder.name] = mount.hostPath }
        }

        // The settings with a marker for each value the install made.
        let markers = Markers(secrets: recipe.secrets)
        var marked = AppRecipes.ContainerServices()
        marked.siteURL = markers.siteURL
        marked.request = request
        marked.request.adminUser = markers.adminUser
        marked.request.adminEmail = markers.adminEmail
        marked.request.adminPassword = markers.adminPassword
        marked.secrets = markers.secretValues
        if let postgres = install.postgres { marked.database = (postgres.name, markers.databasePassword, postgres.port) }
        marked.valkey = install.valkey
        marked.folder = AppRequest.folder(for: install.domain)
        let template = recipe.environment(marked).filter { !recipe.setupOnlyVariables.contains($0.key) }

        var recovered: [String: String] = [:]
        for (name, value) in template where markers.appear(in: value) {
            guard let old = current.environment.first(where: { $0.name == name })?.value else { continue }
            guard let values = markers.match(value, against: old) else {
                throw MacServError("Its new settings make \(name) differently, so MacServ can't carry its current value over. Remove the app and install it again to use this version (its data is kept).")
            }
            for (marker, found) in values {
                if let earlier = recovered[marker], earlier != found {
                    throw MacServError("\(name) disagrees with another setting, so MacServ can't carry its values over.")
                }
                recovered[marker] = found
            }
        }

        // Everything the settings use must be known, apart from secrets new to this version.
        var services = marked
        var newSecrets: [String] = []
        for secret in recipe.secrets {
            let marker = markers.secret(secret)
            if let value = recovered[marker] {
                services.secrets[secret] = value
            } else if template.values.contains(where: { $0.contains(marker) }) {
                // Used, but by no setting the container has yet: it's new.
                services.secrets[secret] = makeSecret()
                newSecrets.append(secret)
            } else {
                services.secrets[secret] = makeSecret()
            }
        }
        var needsDatabasePassword = false
        if let postgres = install.postgres {
            if template.values.contains(where: { $0.contains(markers.databasePassword) }) {
                if let password = install.databasePassword ?? recovered[markers.databasePassword] {
                    services.database = (postgres.name, password, postgres.port)
                } else {
                    // Not in a setting it has now: a new one is made when it's updated.
                    services.database = (postgres.name, makeSecret(), postgres.port)
                    needsDatabasePassword = true
                }
            } else {
                services.database = (postgres.name, "", postgres.port)
            }
        }
        for (marker, keyPath) in [(markers.adminUser, \AppRequest.adminUser), (markers.adminEmail, \AppRequest.adminEmail),
                                  (markers.adminPassword, \AppRequest.adminPassword)] {
            guard template.values.contains(where: { $0.contains(marker) }) else { continue }
            guard let value = recovered[marker] else {
                throw MacServError("Its new settings need the administrator details from when it was installed, which MacServ doesn't keep. Remove the app and install it again to use this version (its data is kept).")
            }
            services.request[keyPath: keyPath] = value
        }

        // Its address as its settings have it (it may have moved to HTTPS since).
        let siteURL = recovered[markers.siteURL] ?? install.siteURL
        var container = AppRecipes.container(appID: install.appID, name: current.name, recipe: recipe, siteURL: siteURL,
                                             request: services.request, others: [], excludingPorts: [], services: services)
        container.environment.removeAll { recipe.setupOnlyVariables.contains($0.name) }
        // The same container (its id, port and the choices made since), with the new recipe's settings.
        container.id = current.id
        container.keepRunning = current.keepRunning
        container.network = current.network
        container.arguments = current.arguments
        container.intelWithRosetta = current.intelWithRosetta
        container.user = current.user
        container.workingDirectory = current.workingDirectory
        container.useInit = current.useInit
        container.readOnlyRoot = current.readOnlyRoot
        // More memory or CPUs given to it since are kept.
        container.memoryMB = max(container.memoryMB, current.memoryMB)
        container.cpus = max(container.cpus, current.cpus)
        if !container.ports.isEmpty, let port = current.ports.first {
            container.ports[0].id = port.id
            container.ports[0].hostPort = port.hostPort
            container.ports[0].access = port.access
        }
        for index in container.environment.indices {
            if let old = current.environment.first(where: { $0.name == container.environment[index].name }) { container.environment[index].id = old.id }
        }
        // Mounts at the same place keep their identity (and a volume its name).
        for index in container.mounts.indices {
            if let old = current.mounts.first(where: { $0.containerPath == container.mounts[index].containerPath && $0.kind == container.mounts[index].kind }) {
                container.mounts[index] = old
            }
        }
        var changes = changes(from: current, to: container, newSecrets: newSecrets)
        if needsDatabasePassword { changes.append("Its PostgreSQL database gets a new password") }
        return Plan(container: container, changes: changes, newSecrets: newSecrets, needsDatabasePassword: needsDatabasePassword)
    }

    /// The differences, in words, without values.
    static func changes(from old: ManagedContainer, to new: ManagedContainer, newSecrets: [String] = []) -> [String] {
        var changes: [String] = []
        if old.image != new.image { changes.append("Image: \(old.image) → \(new.image)") }
        if old.memoryMB != new.memoryMB { changes.append("Memory: \(old.memoryMB) MB → \(new.memoryMB) MB") }
        if old.cpus != new.cpus { changes.append("CPUs: \(old.cpus) → \(new.cpus)") }
        if old.ports.first?.containerPort != new.ports.first?.containerPort {
            changes.append("Its port in the container: \(old.ports.first?.containerPort ?? 0) → \(new.ports.first?.containerPort ?? 0)")
        }
        let oldVariables = Dictionary(old.environment.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        let newVariables = Dictionary(new.environment.map { ($0.name, $0.value) }, uniquingKeysWith: { $1 })
        let added = newVariables.keys.filter { oldVariables[$0] == nil }.sorted()
        let removed = oldVariables.keys.filter { newVariables[$0] == nil }.sorted()
        let changed = newVariables.keys.filter { oldVariables[$0] != nil && oldVariables[$0] != newVariables[$0] }.sorted()
        if !added.isEmpty { changes.append("New settings: " + added.joined(separator: ", ")) }
        if !changed.isEmpty { changes.append("Changed settings: " + changed.joined(separator: ", ")) }
        if !removed.isEmpty { changes.append("Settings it no longer has: " + removed.joined(separator: ", ")) }
        if !newSecrets.isEmpty { changes.append("New random keys: " + newSecrets.joined(separator: ", ")) }
        let oldMounts = Set(old.mounts.map(\.containerPath)), newMounts = Set(new.mounts.map(\.containerPath))
        let addedMounts = newMounts.subtracting(oldMounts).sorted(), removedMounts = oldMounts.subtracting(newMounts).sorted()
        if !addedMounts.isEmpty { changes.append("New places for data: " + addedMounts.joined(separator: ", ")) }
        if !removedMounts.isEmpty { changes.append("Data no longer kept at (the volume or folder stays): " + removedMounts.joined(separator: ", ")) }
        return changes
    }

    /// Unique markers for the values an install makes, and reading them back from real settings.
    struct Markers {
        private let token = "MSMARK" + String(UUID().uuidString.prefix(8))
        let secrets: [String]

        var siteURL: String { mark("siteurl") }
        var adminUser: String { mark("adminuser") }
        var adminEmail: String { mark("adminemail") }
        var adminPassword: String { mark("adminpassword") }
        var databasePassword: String { mark("dbpassword") }
        func secret(_ name: String) -> String { mark("secret-" + name) }
        var secretValues: [String: String] { Dictionary(uniqueKeysWithValues: secrets.map { ($0, secret($0)) }) }

        private func mark(_ name: String) -> String { "<\(token):\(name)>" }
        private var all: [String] { [siteURL, adminUser, adminEmail, adminPassword, databasePassword] + secrets.map(secret) }

        func appear(in value: String) -> Bool { value.contains("<\(token):") }

        /// Matches `template` (with markers) against `actual`; nil if they don't match.
        func match(_ template: String, against actual: String) -> [String: String]? {
            var pattern = "^"
            var order: [String] = []
            var rest = Substring(template)
            while let next = all.compactMap({ marker in rest.range(of: marker).map { (marker, $0) } }).min(by: { $0.1.lowerBound < $1.1.lowerBound }) {
                pattern += NSRegularExpression.escapedPattern(for: String(rest[..<next.1.lowerBound]))
                pattern += "(.*?)"
                order.append(next.0)
                rest = rest[next.1.upperBound...]
            }
            pattern += NSRegularExpression.escapedPattern(for: String(rest)) + "$"
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
                  let found = regex.firstMatch(in: actual, range: NSRange(actual.startIndex..., in: actual)) else { return nil }
            var values: [String: String] = [:]
            for (index, marker) in order.enumerated() {
                guard let range = Range(found.range(at: index + 1), in: actual) else { return nil }
                let value = String(actual[range])
                if let earlier = values[marker], earlier != value { return nil }
                values[marker] = value
            }
            return values
        }
    }
}
