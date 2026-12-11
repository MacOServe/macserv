import Foundation

/// Rules for paths the helper is allowed to touch on the app's behalf.
enum PathPolicy {
    static let writableRoots = [MSConstants.rootConfigDirectory, MSConstants.rootDataDirectory]

    /// True for an absolute path with no `.`/`..` components, empty components or trailing slash.
    static func isCleanAbsolutePath(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.count > 1 else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        return !components.contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    /// Throws unless `path` is a clean absolute path strictly inside one of `writableRoots`.
    /// (The helper additionally checks for symlinks at write time.)
    static func checkWritable(_ path: String) throws {
        guard isCleanAbsolutePath(path) else {
            throw MacServError("“\(path)” isn't a clean absolute path.")
        }
        guard writableRoots.contains(where: { path.hasPrefix($0 + "/") }) else {
            throw MacServError("The helper isn't allowed to write to “\(path)”.")
        }
    }

    /// The system accounts MacServ's services run as; with MacServ's own hidden accounts, the
    /// only owners the helper gives files and folders to.
    static let serviceAccounts: Set<String> = ["_www", "_mysql", "_postgres"]

    static func isServiceAccount(_ name: String) -> Bool {
        serviceAccounts.contains(name) || (try? SiteAccounts.validate(name: name)) != nil
    }

    /// Throws unless the helper may make `name` the owner of something.
    static func checkOwner(_ name: String) throws {
        guard isServiceAccount(name) else { throw MacServError("The helper doesn't give files to “\(name)”.") }
    }

    /// Throws unless the helper may make `name` the group of something: a service's own group,
    /// or `admin` (administrators, who can read MacServ's scripts and backups).
    /// A certificate's private key, as MacServ keeps them: `<certificates>/<folder>/key.pem`,
    /// the folder being a certificate's ID or "fallback".
    static func isCertificateKey(_ path: String) -> Bool {
        let prefix = MSConstants.rootConfigDirectory + "/certificates/"
        guard isCleanAbsolutePath(path), path.hasPrefix(prefix), path.hasSuffix("/key.pem") else { return false }
        let folder = path.dropFirst(prefix.count).dropLast("/key.pem".count)
        return folder.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil
    }

    static func checkGroup(_ name: String) throws {
        guard isServiceAccount(name) || name == "admin" else { throw MacServError("The helper doesn't give files to the group “\(name)”.") }
    }
}
