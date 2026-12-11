import Foundation

/// The XPC interface exported by the privileged helper.
///
/// Replies carry `nil` on success or a human-readable error message. Every operation is
/// restricted to launchd jobs labelled `MSConstants.managedLabelPrefix…` and to files under
/// `PathPolicy.writableRoots`, so the helper can't be used as a general "run as root" service.
@objc protocol MacServHelperProtocol {
    func protocolVersion(reply: @escaping @Sendable (Int) -> Void)
    /// Exits straight after replying, so an updated app can replace an outdated helper at once
    /// instead of waiting for it to go idle. (Helpers from protocol 7 on.)
    func quit(reply: @escaping @Sendable () -> Void)
    /// Whether macOS has given the helper Full Disk Access, which it needs to delete accounts
    /// (macOS checks the helper itself, not the app). Found by reading macOS's own privacy
    /// database, which even root can't without it; nothing is read back. (Protocol 20 on.)
    func hasFullDiskAccess(reply: @escaping @Sendable (Bool) -> Void)

    /// Writes (or replaces) the job's plist in /Library/LaunchDaemons. Doesn't start it.
    func installDaemon(specJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    /// Stops the job and deletes its plist.
    func removeDaemon(label: String, reply: @escaping @Sendable (String?) -> Void)

    /// Enables the job (so it also runs at boot) and starts it.
    func startDaemon(label: String, reply: @escaping @Sendable (String?) -> Void)
    /// Stops the job and disables it, so it stays stopped after a reboot.
    func stopDaemon(label: String, reply: @escaping @Sendable (String?) -> Void)
    /// Reloads the job from its plist and starts it again.
    func restartDaemon(label: String, reply: @escaping @Sendable (String?) -> Void)
    /// Sends a signal (for example SIGUSR1 for an Apache graceful restart).
    func signalDaemon(label: String, signal: Int32, reply: @escaping @Sendable (String?) -> Void)
    /// Replies with a JSON-encoded `DaemonStatus`, or an error message.
    func daemonStatus(label: String, reply: @escaping @Sendable (Data?, String?) -> Void)

    /// Stops and disables one of macOS's own services listed in `MSConstants.conflictingSystemServices`.
    func disableSystemService(label: String, reply: @escaping @Sendable (String?) -> Void)
    /// Turns one of those back on and starts it (when MacServ is removed, for someone who used
    /// macOS's own Apache before). (Protocol 20 on.)
    func enableSystemService(label: String, reply: @escaping @Sendable (String?) -> Void)
    /// Puts energy settings back to macOS's defaults and cancels the repeating power schedule.
    /// (Protocol 20 on.)
    func restorePowerDefaults(reply: @escaping @Sendable (String?) -> Void)

    /// Writes a root-owned file under `PathPolicy.writableRoots`. `group` (for example "_www")
    /// lets a service read a file that shouldn't be world-readable; nil means wheel.
    func writeFile(path: String, contents: Data, mode: Int, group: String?, reply: @escaping @Sendable (String?) -> Void)
    /// Lets the web server's group read a certificate's private key: root-owned, mode 640, the
    /// group one of MacServ's own hidden accounts. Only `<certificates>/<folder>/key.pem`, and
    /// only a file the helper could have written (root's, ordinary, one link). (Protocol 21 on.)
    func shareKey(path: String, group: String, reply: @escaping @Sendable (String?) -> Void)
    /// Creates (or fixes the ownership of) a folder under `PathPolicy.writableRoots`, owned by
    /// `owner`:`group` (nil means root:wheel), for services that need to write their own files.
    func createDirectory(path: String, mode: Int, owner: String?, group: String?, reply: @escaping @Sendable (String?) -> Void)
    func removeFile(path: String, reply: @escaping @Sendable (String?) -> Void)
    /// Reads back a configuration file MacServ wrote (root-owned, under its folders), so a failed
    /// change can restore files the app can't read itself. Data nil and error nil: no such file.
    func readConfigFile(path: String, reply: @escaping @Sendable (Data?, String?) -> Void)

    // File Sharing (macOS's SMB server). Shares are made with `sharing`; access changes are
    // limited to folders that are shared.
    func setFileSharing(enabled: Bool, reply: @escaping @Sendable (String?) -> Void)
    func saveShare(specJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    func removeShare(name: String, reply: @escaping @Sendable (String?) -> Void)
    func setShareAccess(path: String, accessJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    func setSMBServerSettings(settingsJSON: Data, reply: @escaping @Sendable (String?) -> Void)

    // Accounts and groups (OpenDirectory). MacServ may only change accounts and groups it made;
    // enabling SMB for another account needs that account's own password. Passwords travel as
    // data over this connection, never as command-line arguments.
    func createSharingAccount(specJSON: Data, password: Data, reply: @escaping @Sendable (String?) -> Void)
    func setSharingAccountPassword(shortName: String, password: Data, reply: @escaping @Sendable (String?) -> Void)
    func deleteSharingAccount(shortName: String, reply: @escaping @Sendable (String?) -> Void)
    func enableSMB(shortName: String, password: Data, reply: @escaping @Sendable (String?) -> Void)
    /// Replies with a JSON list of those accounts that can use SMB.
    func smbAccounts(namesJSON: Data, reply: @escaping @Sendable (Data?, String?) -> Void)
    func createGroup(specJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    func deleteGroup(name: String, reply: @escaping @Sendable (String?) -> Void)
    func setGroupMembers(name: String, membersJSON: Data, reply: @escaping @Sendable (String?) -> Void)

    // macOS's built-in sharing services (only those in BuiltInService).
    func setBuiltInService(name: String, enabled: Bool, reply: @escaping @Sendable (String?) -> Void)
    func setContentCacheLimit(bytes: Int64, reply: @escaping @Sendable (String?) -> Void)
    func flushContentCache(reply: @escaping @Sendable (String?) -> Void)
    func setPrinterShared(name: String, shared: Bool, reply: @escaping @Sendable (String?) -> Void)
    #if TEST_ADDRESSES
    /// Replaces MacServ's block of test addresses in /etc/hosts (names point at this Mac).
    func setLocalHostNames(namesJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    #endif

    #if SIGN_IN
    /// The end of Sign-in's message file (one-time codes Authelia would otherwise email), which
    /// only Authelia's account can read. Only that one file.
    func readSignInMessages(reply: @escaping @Sendable (Data?, String?) -> Void)
    #endif

    // Website accounts: one hidden account per website for its PHP; only MacServ's own.
    func createSiteAccount(name: String, reply: @escaping @Sendable (String?) -> Void)
    func deleteSiteAccount(name: String, reply: @escaping @Sendable (String?) -> Void)
    /// `webServerCanRead`: Apache (_www) may read the files (websites), or not (service apps,
    /// whose folders hold secrets and that Apache only passes requests to).
    func prepareSiteFolder(path: String, account: String, admin: String, webServerCanRead: Bool, reply: @escaping @Sendable (String?) -> Void)

    // Power (pmset).
    func applyPowerSettings(settingsJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    func setPowerSchedule(scheduleJSON: Data, reply: @escaping @Sendable (String?) -> Void)
    func scheduleRestart(date: String, reply: @escaping @Sendable (String?) -> Void)
    func cancelScheduledRestart(date: String, reply: @escaping @Sendable (String?) -> Void)
}
