import Foundation

/// Switches macOS's own sharing services. Only the four in BuiltInService, only on or off.
extension HelperService {
    func setBuiltInService(name: String, enabled: Bool, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            guard let service = BuiltInService(rawValue: name) else { throw MacServError("“\(name)” isn't a service MacServ manages.") }
            if let job = service.launchdJob {
                if enabled {
                    try Tool.check("/bin/launchctl", ["enable", "system/\(job.label)"])
                    if !Launchctl.isLoaded(job.label) { try Launchctl.bootstrapReliably(plistPath: job.plist, label: job.label) }
                } else {
                    if Launchctl.isLoaded(job.label) { try Launchctl.bootoutAndWait(job.label) }
                    try Tool.check("/bin/launchctl", ["disable", "system/\(job.label)"])
                }
                return
            }
            switch service {
            case .contentCaching:
                try Tool.check("/usr/bin/AssetCacheManagerUtil", [enabled ? "activate" : "deactivate"])
            case .printerSharing:
                try Tool.check("/usr/sbin/cupsctl", [enabled ? "--share-printers" : "--no-share-printers"])
            default:
                break
            }
        })
    }

    /// 0 means no limit.
    func setContentCacheLimit(bytes: Int64, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            guard bytes == 0 || (bytes >= 10_000_000_000 && bytes <= 100_000_000_000_000) else {
                throw MacServError("Choose no limit, or a limit of at least 10 GB.")
            }
            try Tool.check("/usr/bin/defaults", ["write", "/Library/Preferences/com.apple.AssetCache", "CacheLimit", "-int", String(bytes)])
            _ = Tool.run("/usr/bin/AssetCacheManagerUtil", ["reloadSettings"])
        })
    }

    func flushContentCache(reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try Tool.check("/usr/bin/AssetCacheManagerUtil", ["flushCache"])
        })
    }

    func setPrinterShared(name: String, shared: Bool, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            try PrinterNames.validate(name)
            guard PrinterNames.parse(lpstat: Tool.run("/usr/bin/lpstat", ["-p"]).output).contains(name) else {
                throw MacServError("There's no printer called \(name).")
            }
            try Tool.check("/usr/sbin/lpadmin", ["-p", name, "-o", "printer-is-shared=\(shared ? "true" : "false")"])
        })
    }
}

#if TEST_ADDRESSES
/// MacServ's block of test addresses in /etc/hosts; nothing else in the file is changed.
extension HelperService {
    func setLocalHostNames(namesJSON: Data, reply: @escaping @Sendable (String?) -> Void) {
        reply(Self.perform {
            let names = try JSONDecoder().decode([String].self, from: namesJSON)
            guard names.count <= 200 else { throw MacServError("That's too many test addresses.") }
            for name in names { try LocalHostNames.validate(name) }
            let path = LocalHostNames.hostsPath
            let current = try String(contentsOfFile: path, encoding: .utf8)
            let updated = LocalHostNames.render(hosts: current, names: names)
            guard updated != current else { return }
            // Write beside it and rename, so the file is never half written; keep root:wheel 0644.
            let temporary = path + ".macserv-\(UUID().uuidString)"
            try Data(updated.utf8).write(to: URL(fileURLWithPath: temporary))
            do {
                try FileManager.default.setAttributes([.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0], ofItemAtPath: temporary)
                guard rename(temporary, path) == 0 else { throw MacServError("Couldn't update \(path).") }
            } catch {
                try? FileManager.default.removeItem(atPath: temporary)
                throw error
            }
            _ = Tool.run("/usr/bin/dscacheutil", ["-flushcache"])
            _ = Tool.run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
        })
    }
}
#endif

#if SIGN_IN
/// Sign-in's message file, which only Authelia's account can read.
extension HelperService {
    func readSignInMessages(reply: @escaping @Sendable (Data?, String?) -> Void) {
        let path = SignInFiles.messages
        do {
            // Sign-in's account owns the folder, so check what's opened really is its own file
            // (not a link to another file somewhere else, nor a pipe that would never end).
            let folder = try SafeFiles.openDirectory((path as NSString).deletingLastPathComponent)
            defer { close(folder) }
            let fd = openat(folder, (path as NSString).lastPathComponent, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { reply(Data(), nil); return }
                throw MacServError("Couldn't read the messages: \(String(cString: strerror(errno)))")
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  let account = getpwuid(info.st_uid), (try? SiteAccounts.validate(name: String(cString: account.pointee.pw_name))) != nil else {
                throw MacServError("The messages file isn't Sign-in's own.")
            }
            let size = try handle.seekToEnd()
            try handle.seek(toOffset: size > UInt64(SignInFiles.messagesTailBytes) ? size - UInt64(SignInFiles.messagesTailBytes) : 0)
            reply(try handle.readToEnd() ?? Data(), nil)
        } catch {
            reply(nil, error.localizedDescription)
        }
    }
}
#endif
