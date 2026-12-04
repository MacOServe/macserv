import Foundation

/// One Homebrew formula as MacServ cares about it.
struct HomebrewFormula: Identifiable, Sendable, Equatable {
    let name: String
    let summary: String
    let installedVersion: String?
    let latestVersion: String?
    let isOutdated: Bool
    /// Other versions of the same software, e.g. "php@8.4" for "php".
    var versionedFormulae: [String] = []
    var isDeprecated = false
    /// When Homebrew stops offering it (yyyy-mm-dd), if planned.
    var disableDate: String? = nil
    /// Not linked into Homebrew's bin folder (only reachable through opt/<name>).
    var isKegOnly = false
    /// Held at its version (`brew pin`), for example after a rollback.
    var isPinned = false

    var id: String { name }
    var isInstalled: Bool { installedVersion != nil }
}

/// Parses `brew info --json=v2 <formulae…>`.
enum HomebrewInfo {
    private struct Response: Decodable {
        let formulae: [Formula]
    }

    private struct Formula: Decodable {
        struct Versions: Decodable { let stable: String? }
        struct Installed: Decodable { let version: String }

        let name: String
        let desc: String?
        let versions: Versions
        let installed: [Installed]
        let outdated: Bool?
        let versioned_formulae: [String]?
        let deprecated: Bool?
        let disable_date: String?
        let keg_only: Bool?
        let pinned: Bool?
    }

    static func parse(_ data: Data) throws -> [HomebrewFormula] {
        try JSONDecoder().decode(Response.self, from: data).formulae.map { formula in
            HomebrewFormula(
                name: formula.name,
                summary: formula.desc ?? "",
                installedVersion: formula.installed.last?.version,
                latestVersion: formula.versions.stable,
                isOutdated: formula.outdated ?? false,
                versionedFormulae: formula.versioned_formulae ?? [],
                isDeprecated: formula.deprecated ?? false,
                disableDate: formula.disable_date,
                isKegOnly: formula.keg_only ?? false,
                isPinned: formula.pinned ?? false
            )
        }
    }
}
