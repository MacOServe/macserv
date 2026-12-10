import Foundation
import Security

/// Helpers for the code-signing requirements the app and helper place on each other's XPC connections.
enum CodeSigning {
    /// The team ID this process is signed with, or nil for an ad-hoc ("Sign to Run Locally") build.
    static func teamIdentifierOfCurrentProcess() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// A requirement for the peer with the given signing identifier, pinned to our own team when we have one.
    ///
    /// Ad-hoc builds have no team, and anyone can ad-hoc sign a program with any identifier, so
    /// the identifier alone proves nothing. With `adHocBundle` (the app bundle that contains this
    /// process), an ad-hoc build pins that exact build's code hash instead; if it can't be read,
    /// the requirement matches nothing.
    static func requirement(forIdentifier identifier: String, adHocBundle: URL? = nil) -> String {
        if let team = teamIdentifierOfCurrentProcess() {
            let base = #"identifier "\#(identifier)" and anchor apple generic and certificate leaf[subject.OU] = "\#(team)""#
            // A release (Developer ID) only trusts other release builds, not development builds
            // from the same team, which can be debugged and so made to do anything.
            return currentProcessMatches(developerID) ? base + " and " + developerID : base
        }
        guard let adHocBundle else { return #"identifier "\#(identifier)""# }
        guard let hash = codeHash(of: adHocBundle) else { return #"identifier "\#(identifier)" and never"# }
        return #"identifier "\#(identifier)" and cdhash H"\#(hash)""#
    }

    /// Signed with a Developer ID Application certificate (the marker Apple puts in it).
    static let developerID = "certificate leaf[field.1.2.840.113635.100.6.1.13]"

    static func currentProcessMatches(_ requirementText: String) -> Bool {
        var code: SecCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(("anchor apple generic and " + requirementText) as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }

    /// The code directory hash (hex) of the bundle or program at `url`, for this Mac's architecture.
    static func codeHash(of url: URL) -> String? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess,
              let dictionary = info as? [String: Any],
              let unique = dictionary[kSecCodeInfoUnique as String] as? Data, !unique.isEmpty else { return nil }
        return unique.map { String(format: "%02x", $0) }.joined()
    }
}
