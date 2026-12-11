import Foundation

/// Implements the helper's XPC interface. Runs as root, so everything is validated first.
final class HelperService: NSObject, MacServHelperProtocol {
    /// Names of files the helper never reads back.
    private static let unreadableNames: Set<String> = ["key.pem", "privkey.pem"]
    private static let allowedSignals: Set<Int32> = [SIGHUP, SIGUSR1, SIGUSR2, SIGTERM, SIGWINCH]

    func quit(reply: @escaping @Sendable () -> Void) {
        reply()
        // Give the reply a moment to reach the app; launchd starts the current helper next time.
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { exit(0) }
    }

    func protocolVersion(reply: @escaping @Sendable (Int) -> Void) {
        reply(MSConstants.helperProtocolVersion)
    }

    func hasFullDiskAccess(reply: @escaping @Sendable (Bool) -> Void) {
        let descriptor = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if descriptor >= 0 { close(descriptor) }
        reply(descriptor >= 0)
    }

    func installDaemon(specJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let spec = try JSONDecoder().decode(DaemonSpec.self, from: specJSON)
            try spec.validate()
            if let program = spec.programArguments.first, program.hasPrefix(MSConstants.appsRootDirectory + "/") {
                try Self.checkRootOwned(program)
            }
            try Self.prepareLogFile(at: spec.logPath, owner: spec.userName)
            for path in spec.logFiles ?? [] { try Self.prepareLogFile(at: path, owner: spec.userName) }
            try SafeFiles.writeFile(spec.plistData(), to: spec.plistPath, mode: 0o644)
        })
    }

    func removeDaemon(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DaemonSpec.validate(label: label)
            if Launchctl.isLoaded(label) { try Launchctl.bootoutAndWait(label) }
            let path = DaemonSpec.plistPath(for: label)
            if FileManager.default.fileExists(atPath: path) {
                try FileManager.default.removeItem(atPath: path)
            }
        })
    }

    func startDaemon(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let path = try Self.installedPlistPath(for: label)
            try Launchctl.enable(label)
            if Launchctl.isLoaded(label) {
                try Launchctl.kickstart(label)
            } else {
                try Launchctl.bootstrapReliably(plistPath: path, label: label)
                // A job that doesn't run at load (one-shot jobs) has to be started explicitly.
                // (Not scheduled jobs, which wait for their time.)
                if let plist = NSDictionary(contentsOfFile: path), plist["RunAtLoad"] as? Bool == false,
                   plist["StartCalendarInterval"] == nil, plist["StartInterval"] == nil {
                    try Launchctl.kickstart(label)
                }
            }
        })
    }

    func stopDaemon(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DaemonSpec.validate(label: label)
            if Launchctl.isLoaded(label) { try Launchctl.bootoutAndWait(label) }
            try Launchctl.disable(label)
        })
    }

    func restartDaemon(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            // Booting out and back in (rather than kickstart -k) makes launchd re-read a changed plist.
            let path = try Self.installedPlistPath(for: label)
            if Launchctl.isLoaded(label) { try Launchctl.bootoutAndWait(label) }
            try Launchctl.enable(label)
            try Launchctl.bootstrapReliably(plistPath: path, label: label)
        })
    }

    func signalDaemon(label: String, signal: Int32, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try DaemonSpec.validate(label: label)
            guard Self.allowedSignals.contains(signal) else {
                throw MacServError("Signal \(signal) isn't allowed.")
            }
            try Launchctl.kill(signal, label)
        })
    }

    func daemonStatus(label: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        do {
            try DaemonSpec.validate(label: label)
            let result = Launchctl.printService(label)
            let status = DaemonStatus.parse(
                launchctlOutput: result.output,
                launchctlExitCode: result.status,
                plistExists: FileManager.default.fileExists(atPath: DaemonSpec.plistPath(for: label))
            )
            reply(try JSONEncoder().encode(status), nil)
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    func disableSystemService(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            guard MSConstants.conflictingSystemServices.contains(label) else {
                throw MacServError("MacServ isn't allowed to switch off “\(label)”.")
            }
            if Launchctl.isLoaded(label) { try Launchctl.bootoutAndWait(label) }
            try Launchctl.disable(label)
        })
    }

    func enableSystemService(label: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            guard MSConstants.conflictingSystemServices.contains(label) else {
                throw MacServError("MacServ isn't allowed to switch on “\(label)”.")
            }
            try Launchctl.enable(label)
            if !Launchctl.isLoaded(label) { try Launchctl.bootstrap(plistPath: "/System/Library/LaunchDaemons/\(label).plist") }
        })
    }

    func writeFile(path: String, contents: Data, mode: Int, group: String?, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PathPolicy.checkWritable(path)
            try Self.checkMode(mode)
            if let group { try PathPolicy.checkGroup(group) }
            let groupID = try group.map(Self.groupID) ?? 0
            // Only in folders no other account can change, so nothing can be swapped in underneath.
            try SafeFiles.writeFile(contents, to: path, mode: mode_t(mode), group: groupID, create: true)
        })
    }

    func shareKey(path: String, group: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            guard PathPolicy.isCertificateKey(path) else { throw MacServError("“\(path)” isn't a certificate's key.") }
            // Only MacServ's own hidden accounts' groups: not _www, which websites' PHP shares.
            try SiteAccounts.validate(name: group)
            let groupID = try Self.groupID(group)
            let parent = try SafeFiles.openRootOnlyParent(path)
            defer { close(parent) }
            let fd = openat(parent, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw MacServError("Couldn't open “\(path)”: \(String(cString: strerror(errno)))") }
            defer { close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == 0, info.st_nlink == 1 else {
                throw MacServError("“\(path)” isn't a key MacServ wrote.")
            }
            guard fchown(fd, 0, groupID) == 0, fchmod(fd, 0o640) == 0 else {
                throw MacServError("Couldn't let the web server read “\(path)”.")
            }
        })
    }

    func createDirectory(path: String, mode: Int, owner: String?, group: String?, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PathPolicy.checkWritable(path)
            try Self.checkMode(mode)
            if let owner { try PathPolicy.checkOwner(owner) }
            if let group { try PathPolicy.checkGroup(group) }
            let userID = try owner.map(Self.userID) ?? 0
            let groupID = try group.map(Self.groupID) ?? 0
            // Through descriptors, never following links: some of these folders are inside
            // folders a service's account can change.
            try SafeFiles.makeDirectory(path, mode: mode_t(mode), owner: userID, group: groupID)
        })
    }

    func readConfigFile(path: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        do {
            try PathPolicy.checkWritable(path)
            #if SIGN_IN
            guard !path.hasPrefix(SignInFiles.secretsDirectory + "/") else { throw MacServError("Sign-in's secrets can't be read back.") }
            #endif
            // Private keys never come back out, whichever folder they're in.
            guard !Self.unreadableNames.contains((path as NSString).lastPathComponent) else {
                throw MacServError("Private keys can't be read back.")
            }
            let parent = try SafeFiles.openRootOnlyParent(path)
            defer { close(parent) }
            let fd = openat(parent, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { reply(nil, nil); return }
                throw MacServError("Couldn't open “\(path)”: \(String(cString: strerror(errno)))")
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            // Only files the helper wrote: root-owned, ordinary, not a hard link to something else.
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == 0, info.st_nlink == 1,
                  info.st_size <= 1_048_576 else {
                throw MacServError("“\(path)” isn't a configuration file MacServ wrote.")
            }
            // Files only root may read and that aren't scripts (mode 600) hold secrets.
            guard info.st_mode & 0o777 != 0o600 else { throw MacServError("“\(path)” holds secrets, so it can't be read back.") }
            reply(try handle.readToEnd() ?? Data(), nil)
        } catch {
            reply(nil, error.localizedDescription)
        }
    }

    func removeFile(path: String, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PathPolicy.checkWritable(path)
            // The folder it's in must be root's alone; what's inside it may belong to a service,
            // so it's deleted through descriptors, deleting links rather than following them.
            var info = stat()
            if lstat(path, &info) != 0, errno == ENOENT { return }   // already gone
            try SafeFiles.checkParentIsRootOnly(path)
            try SafeFiles.removeTree(path)
        })
    }

    // MARK: - Helpers

    static func perform(_ body: () throws -> Void) -> String? {
        do {
            try body()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func installedPlistPath(for label: String) throws -> String {
        try DaemonSpec.validate(label: label)
        let path = DaemonSpec.plistPath(for: label)
        guard FileManager.default.fileExists(atPath: path) else {
            throw MacServError("\(label) isn't installed.")
        }
        // Checked again each time it's started, not just when it was installed.
        if let program = (NSDictionary(contentsOfFile: path)?["ProgramArguments"] as? [String])?.first,
           program.hasPrefix(MSConstants.appsRootDirectory + "/") {
            try checkRootOwned(program)
        }
        return path
    }

    /// Refuses paths whose parent resolves elsewhere through a symlink, or that are themselves symlinks.
    static func checkNoSymlinks(_ path: String) throws {
        let directory = (path as NSString).deletingLastPathComponent
        guard URL(fileURLWithPath: directory).resolvingSymlinksInPath().path == directory else {
            throw MacServError("“\(directory)” passes through a symbolic link.")
        }
        if let type = try? FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType,
           type == .typeSymbolicLink {
            throw MacServError("“\(path)” is a symbolic link.")
        }
    }

    /// A program MacServ put in its own folder: it and every folder above it must belong to root
    /// and be writable by nobody else, so no other account can swap it before it runs as root.
    static func checkRootOwned(_ program: String) throws {
        var path = program
        while path != "/" {
            var info = stat()
            let acl = acl_get_link_np(path, ACL_TYPE_EXTENDED)
            defer { if let acl { acl_free(UnsafeMutableRawPointer(acl)) } }
            guard lstat(path, &info) == 0, info.st_uid == 0, info.st_mode & 0o022 == 0,
                  info.st_mode & S_IFMT == (path == program ? S_IFREG : S_IFDIR),
                  !(acl.map(SafeFiles.aclLetsOthersWrite) ?? false) else {
                throw MacServError("“\(path)” must belong to root and only be writable by root.")
            }
            path = (path as NSString).deletingLastPathComponent
        }
    }

    private static func checkMode(_ mode: Int) throws {
        guard (0...0o777).contains(mode), mode & 0o022 == 0 else {
            throw MacServError("Mode \(String(mode, radix: 8)) isn't allowed (writable by others, or invalid).")
        }
    }

    static func userID(_ name: String) throws -> UInt32 {
        guard let entry = getpwnam(name) else { throw MacServError("There's no user called “\(name)”.") }
        return entry.pointee.pw_uid
    }

    static func groupID(_ name: String) throws -> UInt32 {
        guard let entry = getgrnam(name) else { throw MacServError("There's no group called “\(name)”.") }
        return entry.pointee.gr_gid
    }

    /// The folder for MacServ's logs. Apache's own configuration check fails if the folder
    /// named for its error log isn't there, and that check can run before any service has been
    /// installed (which is what used to create it), so the helper makes it when it starts.
    static func ensureLogsDirectory() throws {
        try FileManager.default.createDirectory(
            atPath: MSConstants.logsDirectory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o755, .ownerAccountID: 0, .groupOwnerAccountID: 0]
        )
    }

    /// launchd opens the log as the job's user, so the file must exist and belong to them.
    private static func prepareLogFile(at path: String, owner: String?) throws {
        let manager = FileManager.default
        try ensureLogsDirectory()
        if !manager.fileExists(atPath: path) {
            guard manager.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o640]) else {
                throw MacServError("Couldn't create the log file “\(path)”.")
            }
        }
        try checkNoSymlinks(path)
        // Readable by administrators (MacServ shows logs), not by other accounts: logs of root
        // jobs such as backups and restores can say more than they should.
        var ownerID: uid_t = 0
        if let owner {
            guard let entry = getpwnam(owner) else { throw MacServError("There's no user called “\(owner)”.") }
            ownerID = entry.pointee.pw_uid
        }
        guard lchown(path, ownerID, 80) == 0, chmod(path, 0o640) == 0 else {   // 80: admin
            throw MacServError("Couldn't set up the log file “\(path)”.")
        }
    }
}
