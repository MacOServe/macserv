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
}
