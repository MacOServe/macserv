#if TEST_ADDRESSES
import Foundation

/// Test addresses that reach this Mac only, kept in MacServ's own block of /etc/hosts. Lines
/// outside the block are never changed.
enum LocalHostNames {
    static let hostsPath = "/private/etc/hosts"
    static let begin = "# BEGIN MacServ test addresses (MacServ changes this block; edit them in MacServ)"
    static let end = "# END MacServ test addresses"
    /// Where test addresses go by default. Sign-in needs its page and websites under one shared
    /// name with a dot in it (Authelia refuses a cookie for plain "localhost"), so it's
    /// auth.home.localhost, nextcloud.home.localhost and so on.
    static let homeDomain = "home.localhost"
    static func suggestion(for name: String) -> String { name + "." + homeDomain }

    static func validate(_ name: String) throws {
        let lower = name.lowercased()
        guard lower.count <= 253, lower.contains("."), !lower.contains(".."),
              lower.range(of: #"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$"#, options: .regularExpression) != nil else {
            throw MacServError("“\(name)” isn't a test address MacServ can use. Use a name with a dot, such as blog.home.localhost.")
        }
        // Names ending .localhost are fine: they can never mean anywhere else. (Chrome and
        // Firefox find them by themselves; Safari needs the line in /etc/hosts.)
        guard !["localhost", "broadcasthost"].contains(lower) else {
            throw MacServError("“\(name)” is reserved for this Mac already.")
        }
        guard !lower.hasSuffix(".local") else {
            throw MacServError("Names ending in .local are for Bonjour and can be slow to look up. Use one such as blog.home.localhost instead.")
        }
    }

    /// The hosts file with MacServ's block replaced (or removed, when there are no names).
    static func render(hosts: String, names: [String]) -> String {
        var kept: [Substring] = []
        var block: [Substring] = []
        var inside = false
        for line in hosts.split(separator: "\n", omittingEmptySubsequences: false) {
            if line == begin { inside = true; block = []; continue }
            if inside {
                if line == end { inside = false } else { block.append(line) }
                continue
            }
            kept.append(line)
        }
        // A block with no end line (edited by hand): keep what followed it rather than lose it.
        if inside { kept += block }
        while let last = kept.last, last.trimmingCharacters(in: .whitespaces).isEmpty { kept.removeLast() }
        var text = kept.joined(separator: "\n") + "\n"
        let unique = Array(Set(names.map { $0.lowercased() })).sorted()
        if !unique.isEmpty {
            text += "\n" + begin + "\n"
            for name in unique { text += "127.0.0.1\t\(name)\n::1\t\(name)\n" }
            text += end + "\n"
        }
        return text
    }

    /// The names in MacServ's block.
    static func names(inHosts hosts: String) -> [String] {
        var inside = false
        var found: Set<String> = []
        for line in hosts.split(separator: "\n") {
            if line == begin { inside = true; continue }
            if line == end { inside = false; continue }
            if inside, let name = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).dropFirst().first { found.insert(String(name)) }
        }
        return found.sorted()
    }
}
#endif
