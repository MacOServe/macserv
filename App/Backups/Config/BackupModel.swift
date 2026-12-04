import Foundation

/// A backup MacServ runs on a schedule: a copy of folders kept up to date with rsync, or dated
/// compressed archives (tar.gz). It runs as a scheduled task (a launchd job), so it gets the
/// same logs, Run Now and failure alerts.
struct BackupJob: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, CaseIterable, Sendable, Identifiable {
        case copy, archive
        var id: Self { self }
        var title: String { self == .copy ? "Copy (keep an up-to-date copy)" : "Archive (dated .tar.gz files)" }
    }

    var id = UUID()
    var name = ""
    var kind = Kind.copy
    var sources: [String] = []
    var destination = ""
    var schedule = ScheduledTask.Schedule.daily(hour: 2, minute: 30)
    /// Root can read every file (other people's included); otherwise it runs as you.
    var runAsRoot = true
    /// Archives: how many to keep.
    var keep = 7
    /// Copies: delete files from the copy that were deleted from the original.
    var mirrorDeletions = false
    /// Patterns to leave out, such as *.tmp or .DS_Store.
    var excludes: [String] = [".DS_Store"]
    var isEnabled = true
    var alertOnFailure = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = BackupJob()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? d.id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? d.kind
        sources = try c.decodeIfPresent([String].self, forKey: .sources) ?? d.sources
        destination = try c.decodeIfPresent(String.self, forKey: .destination) ?? d.destination
        schedule = try c.decodeIfPresent(ScheduledTask.Schedule.self, forKey: .schedule) ?? d.schedule
        runAsRoot = try c.decodeIfPresent(Bool.self, forKey: .runAsRoot) ?? d.runAsRoot
        keep = try c.decodeIfPresent(Int.self, forKey: .keep) ?? d.keep
        mirrorDeletions = try c.decodeIfPresent(Bool.self, forKey: .mirrorDeletions) ?? d.mirrorDeletions
        excludes = try c.decodeIfPresent([String].self, forKey: .excludes) ?? d.excludes
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? d.isEnabled
        alertOnFailure = try c.decodeIfPresent(Bool.self, forKey: .alertOnFailure) ?? d.alertOnFailure
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, kind, sources, destination, schedule, runAsRoot, keep, mirrorDeletions, excludes, isEnabled, alertOnFailure
    }

    /// "nightly-photos" from "Nightly photos": archive file names start with this.
    var fileStem: String {
        let cleaned = name.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
        let stem = String(cleaned).split(separator: "-").joined(separator: "-")
        return stem.isEmpty ? "backup" : String(stem.prefix(40))
    }

    func validate() throws {
        guard (1...64).contains(name.count), !name.contains(where: \.isNewline) else { throw MacServError("Give the backup a name of up to 64 characters.") }
        guard !sources.isEmpty else { throw MacServError("Choose at least one folder to back up.") }
        for path in sources + [destination] {
            guard PathPolicy.isCleanAbsolutePath(path), !path.contains(where: \.isNewline), path != "/" else {
                throw MacServError("Use full folder paths, such as /Users/Shared/Projects (and not the whole disk).")
            }
        }
        for source in sources {
            let within = { (inner: String, outer: String) in inner == outer || inner.hasPrefix(outer + "/") }
            guard !within(destination, source), !within(source, destination) else {
                throw MacServError("The destination can't be inside a folder being backed up, or the other way round.")
            }
        }
        if kind == .copy {
            // rsync puts each folder in the copy under its own name: two called Docs would mix.
            let names = sources.map { ($0 as NSString).lastPathComponent }
            guard Set(names).count == names.count else {
                throw MacServError("Two of the folders have the same name, so their copies would be mixed together. Back them up separately, or as an archive.")
            }
        }
        guard (1...1000).contains(keep) else { throw MacServError("Keep 1 to 1000 archives.") }
        for pattern in excludes where pattern.contains(where: \.isNewline) || pattern.count > 200 {
            throw MacServError("“\(pattern)” isn't a pattern MacServ can use.")
        }
        try task.validate()
    }

    /// The commands, which ScheduledTask wraps with start and finish lines.
    var commands: String {
        let q = LegoScript.quote
        let check = """
            DEST=\(q(destination))
            if [ ! -d "$DEST" ]; then
                echo "The destination $DEST isn't available. If it's on an external disk, connect it."
                exit 1
            fi
            """
        let excludeArguments = excludes.filter { !$0.isEmpty }.map { "--exclude \(q($0))" }.joined(separator: " ")
        switch kind {
        case .copy:
            return """
                \(check)
                /usr/bin/rsync -a\(mirrorDeletions ? " --delete" : "") \(excludeArguments) -- \(sources.map(q).joined(separator: " ")) "$DEST/"
                """
        case .archive:
            let relative = sources.map { q(String($0.dropFirst())) }.joined(separator: " ")
            return """
                \(check)
                FILE="$DEST/\(fileStem)-$(/bin/date +%Y-%m-%d-%H%M%S).tar.gz"
                # Written under another name until it's complete, so a failed run leaves nothing
                # that looks like a backup (or counts towards the ones kept).
                if ! /usr/bin/tar -czf "$FILE.partial" \(excludeArguments) -C / \(relative); then
                    /bin/rm -f "$FILE.partial"
                    echo "The archive couldn't be made (see above), so nothing was kept from this run."
                    exit 1
                fi
                /bin/mv "$FILE.partial" "$FILE" || exit 1
                echo "Made $FILE ($(/usr/bin/du -h "$FILE" | /usr/bin/cut -f1))"
                # Only this backup's dated archives (not another backup whose name starts the same).
                /bin/ls -1t "$DEST"/\(fileStem)-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]-[0-9][0-9][0-9][0-9][0-9][0-9].tar.gz 2>/dev/null | /usr/bin/tail -n +\(keep + 1) | while read -r old; do
                    /bin/rm -f "$old" && echo "Removed the older archive $old"
                done
                """
        }
    }

    /// The scheduled task that runs it.
    var task: ScheduledTask {
        var task = ScheduledTask()
        task.id = id
        task.name = "Backup: \(name)"
        task.script = commands
        task.runAs = runAsRoot ? .root : .me
        task.schedule = schedule
        task.isEnabled = isEnabled
        task.alertOnFailure = alertOnFailure
        task.managedBy = "backups"
        return task
    }
}
