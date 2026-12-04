import Foundation

/// File Sharing through macOS's own SMB server. Everything here is narrow: shares are made with
/// `sharing`, access is changed only on folders that are shared, and only MacServ's own two ACL
/// entry texts are ever added or removed.
extension HelperService {
    private static let smbdLabel = "com.apple.smbd"
    private static let smbdPlist = "/System/Library/LaunchDaemons/com.apple.smbd.plist"
    private static let smbPreferences = "/Library/Preferences/SystemConfiguration/com.apple.smb.server"

    func setFileSharing(enabled: Bool, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            if enabled {
                try Tool.check("/bin/launchctl", ["enable", "system/\(Self.smbdLabel)"])
                if !Launchctl.isLoaded(Self.smbdLabel) {
                    try Launchctl.bootstrapReliably(plistPath: Self.smbdPlist, label: Self.smbdLabel)
                }
                _ = Tool.run("/usr/bin/defaults", ["write", Self.smbPreferences, "EnabledServices", "-array", "disk"])
            } else {
                if Launchctl.isLoaded(Self.smbdLabel) { try Launchctl.bootoutAndWait(Self.smbdLabel) }
                try Tool.check("/bin/launchctl", ["disable", "system/\(Self.smbdLabel)"])
                _ = Tool.run("/usr/bin/defaults", ["write", Self.smbPreferences, "EnabledServices", "-array"])
            }
        })
    }

    func saveShare(specJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let spec = try JSONDecoder().decode(ShareSpec.self, from: specJSON)
            try spec.validate()
            try Self.checkShareableFolder(spec.path)
            let shares = Self.currentShares()
            if let original = spec.originalName, let current = shares.first(where: { $0.name == original }) {
                if original != spec.name || current.path != spec.path {
                    guard !shares.contains(where: { $0.name == spec.name && $0.name != original }) else {
                        throw MacServError("There's already a share called \(spec.name).")
                    }
                    try Tool.check("/usr/sbin/sharing", ["-r", original])
                    try Tool.check("/usr/sbin/sharing", spec.addArguments())
                } else {
                    try Tool.check("/usr/sbin/sharing", spec.editArguments())
                }
            } else {
                guard !shares.contains(where: { $0.name == spec.name }) else {
                    throw MacServError("There's already a share called \(spec.name).")
                }
                try Tool.check("/usr/sbin/sharing", spec.addArguments())
            }
            try Self.setTimeMachineMarker(spec.timeMachine, in: spec.path)
        })
    }

    func removeShare(name: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try ShareSpec.validate(name: name)
            guard let share = Self.currentShares().first(where: { $0.name == name }) else {
                throw MacServError("There's no share called \(name).")
            }
            try Tool.check("/usr/sbin/sharing", ["-r", name])
            try? Self.setTimeMachineMarker(false, in: share.path)
        })
    }

    /// Gives a user or group read-only or read & write access to a shared folder and everything
    /// in it (and to what's added later), or takes MacServ's access away.
    func setShareAccess(path: String, accessJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let access = try JSONDecoder().decode(ShareAccess.self, from: accessJSON)
            try access.validate()
            try ShareSpec.validate(path: path)
            guard Self.currentShares().contains(where: { $0.path == path }) else {
                throw MacServError("MacServ only changes access to shared folders.")
            }
            try Self.checkShareableFolder(path)
            switch access.kind {
            case .user: _ = try Self.userID(access.name)
            case .group: _ = try Self.groupID(access.name)
            }
            // Remove MacServ's entries for them (on the folder and, inherited, inside it). -R
            // doesn't follow symbolic links; "no matching entry" errors are expected.
            for level in [ShareAccess.Level.readOnly, .readWrite] {
                if let entry = access.entry(for: level) {
                    _ = Tool.run("/bin/chmod", ["-R", "-a", entry, path])
                }
            }
            guard let entry = access.entry(for: access.level) else { return }
            try Tool.check("/bin/chmod", ["+a", entry, path])
            // Existing files and folders inside get it as an inherited entry, as new ones will.
            // Only real folders, and files with no other name (a symbolic or hard link could
            // reach outside the share), on the share's own disk.
            _ = Tool.run("/usr/bin/find", [path, "-mindepth", "1", "-xdev", "(", "-type", "d", "-o", "(", "-type", "f", "-links", "1", ")", ")",
                                           "-exec", "/bin/chmod", "-h", "+ai", entry, "{}", "+"])
        })
    }

    func setSMBServerSettings(settingsJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let settings = try JSONDecoder().decode(SMBServerSettings.self, from: settingsJSON)
            try settings.validate()
            try Tool.check("/usr/bin/defaults", ["write", Self.smbPreferences, "NetBIOSName", "-string", settings.netBIOSName])
            try Tool.check("/usr/bin/defaults", ["write", Self.smbPreferences, "Workgroup", "-string", settings.workgroup])
            try Tool.check("/usr/bin/defaults", ["write", Self.smbPreferences, "ServerDescription", "-string", settings.serverDescription])
            // Windows browsing picks up the new name from netbiosd.
            if Launchctl.isLoaded("com.apple.netbiosd") {
                _ = Tool.run("/bin/launchctl", ["kickstart", "-k", "system/com.apple.netbiosd"])
            }
        })
    }

    // MARK: -

    private static func currentShares() -> [ShareInfo] {
        let result = Tool.run("/usr/sbin/sharing", ["-l", "-f", "json"])
        return ShareInfo.parseList(Data(result.output.utf8))
    }

    /// A real folder (not a symbolic link anywhere in its path) in an allowed place.
    private static func checkShareableFolder(_ path: String) throws {
        try ShareSpec.validate(path: path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw MacServError("“\(path)” isn't a folder.")
        }
        var current = ""
        for component in path.split(separator: "/") {
            current += "/\(component)"
            if (try? FileManager.default.destinationOfSymbolicLink(atPath: current)) != nil {
                throw MacServError("“\(path)” goes through a symbolic link; share the real folder instead.")
            }
        }
    }

    /// Time Machine looks for this marker in a share to offer it as a backup destination.
    private static func setTimeMachineMarker(_ on: Bool, in folder: String) throws {
        let marker = "\(folder)/\(ShareSpec.timeMachineMarker)"
        if on {
            if !FileManager.default.fileExists(atPath: marker) {
                guard FileManager.default.createFile(atPath: marker, contents: Data(), attributes: [.posixPermissions: 0o644]) else {
                    throw MacServError("Couldn't mark the folder as a Time Machine destination.")
                }
            }
        } else if FileManager.default.fileExists(atPath: marker),
                  (try? FileManager.default.destinationOfSymbolicLink(atPath: marker)) == nil {
            try FileManager.default.removeItem(atPath: marker)
        }
    }
}

/// Runs a system tool from the helper.
enum Tool {
    static func run(_ executable: String, _ arguments: [String]) -> Launchctl.Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return Launchctl.Result(status: -1, output: error.localizedDescription)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Launchctl.Result(status: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    static func check(_ executable: String, _ arguments: [String]) throws {
        let result = run(executable, arguments)
        guard result.status == 0 else {
            let name = (executable as NSString).lastPathComponent
            throw MacServError("\(name) failed (\(result.status)): \(result.output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }
}
