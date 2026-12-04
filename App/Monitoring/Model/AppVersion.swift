import Foundation

/// A MacServ version, as in its bundle (CFBundleShortVersionString) and its release tags:
/// "0.9.0", "0.9.0-beta.2", or "v1.0.0" as a tag. Ordered as semantic versions: a beta comes
/// before the release it leads to (0.9.0-beta.2 < 0.9.0), and numbered parts compare as numbers
/// (beta.10 > beta.9).
struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    let numbers: [Int]
    /// The part after the hyphen, split at dots ("beta", "2"); empty for a release.
    let prerelease: [String]

    init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") { text.removeFirst() }
        let parts = text.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let numbers = parts[0].split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard (1...4).contains(numbers.count), numbers.allSatisfy({ $0 != nil }) else { return nil }
        self.numbers = numbers.map { $0! }
        if parts.count == 2 {
            let identifiers = parts[1].split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard identifiers.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber } }) else { return nil }
            prerelease = identifiers
        } else {
            prerelease = []
        }
    }

    var isPrerelease: Bool { !prerelease.isEmpty }

    /// "0.9.0 beta 2", for people.
    var description: String {
        let core = numbers.map(String.init).joined(separator: ".")
        return prerelease.isEmpty ? core : core + " " + prerelease.joined(separator: " ")
    }

    static func < (a: AppVersion, b: AppVersion) -> Bool {
        let count = max(a.numbers.count, b.numbers.count)
        for i in 0..<count {
            let x = i < a.numbers.count ? a.numbers[i] : 0
            let y = i < b.numbers.count ? b.numbers[i] : 0
            if x != y { return x < y }
        }
        // Same numbers: a release beats any of its betas.
        switch (a.prerelease.isEmpty, b.prerelease.isEmpty) {
        case (true, true), (true, false): return false
        case (false, true): return true
        case (false, false): break
        }
        for (x, y) in zip(a.prerelease, b.prerelease) where x != y {
            switch (Int(x), Int(y)) {
            case let (m?, n?): return m < n
            case (_?, nil): return true      // numbers sort before words
            case (nil, _?): return false
            case (nil, nil): return x < y
            }
        }
        return a.prerelease.count < b.prerelease.count
    }

    static func == (a: AppVersion, b: AppVersion) -> Bool { !(a < b) && !(b < a) }
}

/// A release on GitHub (from the releases API), as far as the version check needs it.
struct AppRelease: Decodable, Sendable, Equatable {
    let tagName: String
    let htmlURL: String
    let isPrerelease: Bool
    let isDraft: Bool

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name", htmlURL = "html_url", isPrerelease = "prerelease", isDraft = "draft"
    }

    var version: AppVersion? { AppVersion(tagName) }

    /// The newest release that's newer than `current`. Someone running a beta is offered betas
    /// and releases; someone running a release is only offered releases.
    static func newest(in releases: [AppRelease], after current: AppVersion) -> AppRelease? {
        releases
            .filter { !$0.isDraft && (current.isPrerelease || !$0.isPrerelease) }
            .compactMap { release in release.version.map { (release, $0) } }
            .filter { $0.1.isPrerelease == false || current.isPrerelease }
            .filter { $0.1 > current }
            .max { $0.1 < $1.1 }?.0
    }
}
