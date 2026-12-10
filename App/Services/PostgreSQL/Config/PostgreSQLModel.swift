import Foundation

/// Where PostgreSQL's files live. The data folder belongs to _postgres (macOS's own account for
/// it, which the server runs as); the settings files and scripts are root's; backups are
/// readable by admins.
enum PostgreSQLPaths {
    static var directory: String { MSConstants.rootDataDirectory + "/postgresql" }
    /// Written by the set-up script once the data folder exists.
    static var setUpMarker: String { directory + "/.set-up" }
    static var setupScript: String { directory + "/setup.sh" }
    static var config: String { directory + "/postgresql.conf" }
    static var hbaFile: String { directory + "/pg_hba.conf" }
    static var identFile: String { directory + "/pg_ident.conf" }
    static var dataDirectory: String { directory + "/data" }
    /// The socket folder: the socket is .s.PGSQL.<port> inside it.
    static var runDirectory: String { directory + "/run" }
    static var backupsDirectory: String { directory + "/backups" }
    static var backupScript: String { directory + "/backup.sh" }

    static func binDirectory(formula: String, homebrewPrefix: String) -> String { "\(homebrewPrefix)/opt/\(formula)/bin" }
}

struct PostgreSQLSettings: Codable, Equatable, Sendable {
    /// Homebrew formula. Fixed once the data folder is set up (a new major version needs pg_upgrade).
    var formula = "postgresql@18"
    var isInitialized = false

    var port = 5432
    /// Containers on this Mac (Apple's container network) may connect with a password.
    var allowContainers = false
    /// Other computers may connect with a password.
    var allowNetwork = false
    var maxConnections = 100
    var sharedBuffersMB = 128

    var backupsEnabled = true
    var backupHour = 3
    var backupMinute = 30
    var backupsToKeep = 7

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PostgreSQLSettings()
        formula = try c.decodeIfPresent(String.self, forKey: .formula) ?? d.formula
        isInitialized = try c.decodeIfPresent(Bool.self, forKey: .isInitialized) ?? d.isInitialized
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        allowContainers = try c.decodeIfPresent(Bool.self, forKey: .allowContainers) ?? d.allowContainers
        allowNetwork = try c.decodeIfPresent(Bool.self, forKey: .allowNetwork) ?? d.allowNetwork
        maxConnections = try c.decodeIfPresent(Int.self, forKey: .maxConnections) ?? d.maxConnections
        sharedBuffersMB = try c.decodeIfPresent(Int.self, forKey: .sharedBuffersMB) ?? d.sharedBuffersMB
        backupsEnabled = try c.decodeIfPresent(Bool.self, forKey: .backupsEnabled) ?? d.backupsEnabled
        backupHour = try c.decodeIfPresent(Int.self, forKey: .backupHour) ?? d.backupHour
        backupMinute = try c.decodeIfPresent(Int.self, forKey: .backupMinute) ?? d.backupMinute
        backupsToKeep = try c.decodeIfPresent(Int.self, forKey: .backupsToKeep) ?? d.backupsToKeep
    }

    private enum CodingKeys: String, CodingKey {
        case formula, isInitialized, port, allowContainers, allowNetwork, maxConnections, sharedBuffersMB
        case backupsEnabled, backupHour, backupMinute, backupsToKeep
    }

    /// Versions 17 and later (they have the built-in C.UTF-8 locale MacServ sets up with).
    static let formulaPattern = #"^postgresql@(1[7-9]|[2-9][0-9])$"#

    func validate() throws {
        guard formula.range(of: Self.formulaPattern, options: .regularExpression) != nil else {
            throw MacServError("“\(formula)” isn't a PostgreSQL version MacServ can set up (17 or later).")
        }
        guard (1...65_535).contains(port) else { throw MacServError("The port must be 1 to 65535 (normally 5432).") }
        guard (5...10_000).contains(maxConnections) else { throw MacServError("Maximum connections must be 5 to 10000.") }
        guard (16...262_144).contains(sharedBuffersMB) else { throw MacServError("Shared buffers must be 16 MB to 256 GB.") }
        guard (0...23).contains(backupHour), (0...59).contains(backupMinute) else { throw MacServError("Choose a valid backup time.") }
        guard (1...365).contains(backupsToKeep) else { throw MacServError("Keep 1 to 365 backups.") }
    }
}

/// postgresql.conf, pg_hba.conf and pg_ident.conf. The server is started with
/// -c config_file=…, so the files in the data folder are never read.
enum PostgreSQLConfigRenderer {
    /// Apple's container network, where containers reach this Mac at 192.168.64.1.
    static let containerSubnet = "192.168.64.0/24"
    static let containerGateway = "192.168.64.1"

    struct Paths: Sendable {
        var data = PostgreSQLPaths.dataDirectory
        var hba = PostgreSQLPaths.hbaFile
        var ident = PostgreSQLPaths.identFile
        var run = PostgreSQLPaths.runDirectory
    }

    static func config(_ settings: PostgreSQLSettings, paths: Paths = Paths()) -> String {
        // Containers come from a network that only exists while they run, so for them it listens
        // everywhere and pg_hba.conf admits only this Mac and the container network.
        let listen = settings.allowNetwork || settings.allowContainers ? "*" : "localhost"
        return """
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
            data_directory = '\(paths.data)'
            hba_file = '\(paths.hba)'
            ident_file = '\(paths.ident)'
            listen_addresses = '\(listen)'
            port = \(settings.port)
            unix_socket_directories = '\(paths.run)'
            max_connections = \(settings.maxConnections)
            shared_buffers = \(settings.sharedBuffersMB)MB
            password_encryption = scram-sha-256
            # Messages go to standard error, which launchd writes to MacServ's log.
            log_destination = 'stderr'
            logging_collector = off
            log_line_prefix = '%m [%p] %q%u@%d '

            """
    }

    /// Through the socket, Mac accounts log in as the database role of the same name, and root
    /// and _postgres (backups, the server's own account) as the administrator. Over the
    /// network, every role needs its password.
    static func hba(_ settings: PostgreSQLSettings) -> String {
        var lines = [
            "# Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.",
            "# TYPE  DATABASE  USER  ADDRESS  METHOD",
            "local   all       all            peer map=macserv",
            "host    all       all   127.0.0.1/32  scram-sha-256",
            "host    all       all   ::1/128       scram-sha-256",
        ]
        if settings.allowContainers { lines.append("host    all       all   \(containerSubnet)  scram-sha-256") }
        if settings.allowNetwork {
            lines.append("host    all       all   0.0.0.0/0     scram-sha-256")
            lines.append("host    all       all   ::/0          scram-sha-256")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func ident(adminName: String) -> String {
        """
        # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
        # MAP      MAC ACCOUNT   DATABASE ROLE
        macserv    "\(adminName)"   "\(adminName)"
        macserv    _postgres     "\(adminName)"
        macserv    root          "\(adminName)"
        macserv    /^(.*)$       \\1

        """
    }
}

/// Builds SQL from checked names and quoted strings, so nothing typed in MacServ can change
/// what a statement does.
enum PostgreSQLSQL {
    static let systemDatabases: Set<String> = ["postgres", "template0", "template1"]

    /// Lower-case names, as PostgreSQL folds unquoted names; letters, digits and underscores.
    static func validate(name: String, what: String = "name") throws {
        guard name.range(of: "^[a-z_][a-z0-9_]{0,62}$", options: .regularExpression) != nil else {
            throw MacServError("Use up to 63 lower-case letters, numbers and underscores for the \(what), starting with a letter.")
        }
        guard !name.hasPrefix("pg_") else { throw MacServError("Names starting with pg_ are PostgreSQL's own.") }
    }

    static func validate(password: String) throws {
        guard password.count >= 8, password.count <= 200, !password.contains("\0"), !password.contains(where: \.isNewline) else {
            throw MacServError("Use a password of 8 to 200 characters.")
        }
    }

    static func identifier(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
    static func string(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    /// A database owned by a login role of the same name.
    static func createDatabase(_ name: String, password: String) -> String {
        """
        CREATE ROLE \(identifier(name)) LOGIN PASSWORD \(string(password));
        CREATE DATABASE \(identifier(name)) OWNER \(identifier(name));
        """
    }

    static func createDatabaseOnly(_ name: String) -> String { "CREATE DATABASE \(identifier(name));" }
    static func dropDatabase(_ name: String) -> String { "DROP DATABASE IF EXISTS \(identifier(name)) WITH (FORCE);" }
    static func dropRole(_ name: String) -> String { "DROP ROLE IF EXISTS \(identifier(name));" }
    static func setPassword(_ role: String, password: String) -> String { "ALTER ROLE \(identifier(role)) PASSWORD \(string(password));" }

    static let listDatabases = """
        SELECT d.datname, pg_database_size(d.datname), pg_get_userbyid(d.datdba)
        FROM pg_database d WHERE NOT d.datistemplate AND d.datname <> 'postgres' ORDER BY 1;
        """
    static let listRoles = "SELECT rolname FROM pg_roles WHERE rolcanlogin AND NOT rolsuper AND rolname !~ '^pg_' ORDER BY 1;"
    static let status = "SELECT (SELECT count(*) FROM pg_stat_activity WHERE backend_type = 'client backend'), (SELECT sum(xact_commit + xact_rollback) FROM pg_stat_database), version();"

    /// psql -A -t -F '\t' output.
    static func rows(_ output: String) -> [[String]] {
        output.split(separator: "\n", omittingEmptySubsequences: true).map { $0.components(separatedBy: "\t") }
    }
}

/// One backup: a dated folder with a custom-format dump per database, and the roles.
struct PostgreSQLBackup: Identifiable, Equatable, Sendable {
    let folder: String
    let date: Date
    let databases: [String]
    let bytes: Int64
    var id: String { folder }
    var name: String { (folder as NSString).lastPathComponent }
}

/// The script launchd runs as root for backups and restores. Root itself runs only macOS's own
/// tools: PostgreSQL's (from Homebrew, which your account can change) run as `runAs` (_postgres),
/// which pg_ident.conf maps to the administrator role, named with -U. Root writes the backup
/// files, and restores read them through standard input, so _postgres needs no access to them.
/// Its last line is "MACSERV-RESULT ok" or "… failed".
///
/// - `backup`: pg_dump every database (custom format) into a new dated folder, with the roles
///   from pg_dumpall --globals-only, then keep only the newest N folders.
/// - `restore <file>`: dump that database first, then load the file with pg_restore --clean.
enum PostgreSQLBackupScript {
    /// `runAs` nil runs PostgreSQL's tools directly (tests, which run as you).
    static func render(_ settings: PostgreSQLSettings, homebrewPrefix: String, adminName: String, runAs: String?,
                       run: String = PostgreSQLPaths.runDirectory, backups: String = PostgreSQLPaths.backupsDirectory) -> String {
        let q = LegoScript.quote
        // sudo clears the environment, so the connection settings go through env.
        let prefix = (runAs.map { "/usr/bin/sudo -u \(q($0)) " } ?? "")
            + "/usr/bin/env PGHOST=\(q(run)) PGPORT=\(settings.port) PGGSSENCMODE=disable PGUSER=\(q(adminName)) LC_ALL=C"
        return """
            #!/bin/sh
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
            BIN=\(q(PostgreSQLPaths.binDirectory(formula: settings.formula, homebrewPrefix: homebrewPrefix)))
            DIR=\(q(backups))
            KEEP=\(settings.backupsToKeep)
            umask 027

            pg() { tool=$1; shift; \(prefix) "$BIN/$tool" "$@"; }
            sql() { pg psql -X -A -t -v ON_ERROR_STOP=1 -d postgres "$@"; }

            # The names come from PostgreSQL, which runs as another account, and root writes the
            # file: only names MacServ itself would make, so a name can't lead out of $2.
            dump_database() {
                case "$1" in
                    ""|*[!A-Za-z0-9_]*) echo "Not a database name MacServ uses: $1"; return 1 ;;
                esac
                pg pg_dump -Fc "$1" > "$2/$1.dump"
            }

            finish_folder() {
                /usr/bin/chgrp -R admin "$1" 2>/dev/null
                /bin/chmod -R g+rX "$1"
            }

            backup() {
                dest="$DIR/$(/bin/date +%Y-%m-%d-%H%M%S)"
                /bin/mkdir -p "$dest" || return 1
                dbs=$(sql -c "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres'") || { echo "Couldn't connect to PostgreSQL."; return 1; }
                # One name per line, never split or expanded as file patterns.
                while IFS= read -r db; do
                    case "$db" in
                        "") continue ;;
                        *[!A-Za-z0-9_]*) echo "Skipped $db: not a database name MacServ uses."; continue ;;
                    esac
                    dump_database "$db" "$dest" || { echo "Couldn't back up $db."; return 1; }
                    echo "Backed up $db."
                done <<NAMES
            $dbs
            NAMES
                pg pg_dumpall --globals-only > "$dest/roles.sql" || { echo "Couldn't back up the roles."; return 1; }
                finish_folder "$dest"
                /bin/ls -1d "$DIR"/20*-[0-9][0-9][0-9][0-9][0-9][0-9] 2>/dev/null | /usr/bin/sort -r | /usr/bin/tail -n +$((KEEP + 1)) | \\
                    while read -r old; do /bin/rm -rf "$old"; echo "Removed old backup $(/usr/bin/basename "$old")."; done
                return 0
            }

            restore() {
                case "$1" in
                    "$DIR"/*/*.dump) ;;
                    *) echo "Not a MacServ backup file: $1"; return 1 ;;
                esac
                [ -f "$1" ] || { echo "Backup file not found: $1"; return 1; }
                db=$(/usr/bin/basename "$1" .dump)
                case "$db" in
                    ""|*[!a-z0-9_]*) echo "Not a database name MacServ uses: $db"; return 1 ;;
                esac
                if sql -c "SELECT 1 FROM pg_database WHERE datname = '$db'" | /usr/bin/grep -q 1; then
                    safety="$DIR/$(/bin/date +%Y-%m-%d-%H%M%S)-before-restore"
                    /bin/mkdir -p "$safety" && dump_database "$db" "$safety" || { echo "Couldn't make a safety copy of $db, so nothing was restored."; return 1; }
                    finish_folder "$safety"
                    echo "Saved the current $db as $(/usr/bin/basename "$safety")."
                    pg pg_restore --clean --if-exists -d "$db" < "$1" || return 1
                else
                    # A deleted database: put back missing roles (existing ones just report that
                    # they exist), then recreate it with its owner.
                    roles="$(/usr/bin/dirname "$1")/roles.sql"
                    [ -f "$roles" ] && pg psql -X -q -d postgres < "$roles" >/dev/null 2>&1
                    pg pg_restore --create -d postgres < "$1" || return 1
                fi
                echo "Restored $db."
            }

            echo "$(/bin/date): $1"
            case "$1" in
                backup) backup ;;
                restore) restore "$2" ;;
                *) echo "Usage: $0 backup | restore <file>"; false ;;
            esac
            if [ $? = 0 ]; then echo "\(LegoScript.resultMarker) ok"; exit 0; else echo "\(LegoScript.resultMarker) failed"; exit 1; fi

            """
    }
}

/// Creates the data folder, run once by launchd as root: initdb runs as _postgres (it refuses
/// root), with your Mac account as the administrator role. Only an empty folder is set up.
enum PostgreSQLSetupScript {
    static func render(_ settings: PostgreSQLSettings, homebrewPrefix: String, adminName: String,
                       data: String = PostgreSQLPaths.dataDirectory, marker: String = PostgreSQLPaths.setUpMarker) -> String {
        let q = LegoScript.quote
        let bin = PostgreSQLPaths.binDirectory(formula: settings.formula, homebrewPrefix: homebrewPrefix)
        return """
            #!/bin/sh
            # Generated by MacServ. Don't edit this file: MacServ rewrites it whenever settings change.
            DATA=\(q(data))
            MARKER=\(q(marker))
            # launchd gives no locale, without which PostgreSQL's programs can stop at start-up.
            export LC_ALL=C

            set_up() {
                if [ -f "$DATA/PG_VERSION" ]; then
                    echo "PostgreSQL's data folder is already set up."
                    /usr/bin/touch "$MARKER"
                    return 0
                fi
                if [ -n "$(/bin/ls -A "$DATA" 2>/dev/null)" ]; then
                    echo "The data folder $DATA isn't empty, so MacServ won't set it up:"
                    /bin/ls -A "$DATA"
                    return 1
                fi
                cd /tmp || return 1
                /usr/bin/sudo -u _postgres \(q(bin + "/initdb")) -D "$DATA" -U \(q(adminName)) --auth-local=peer --auth-host=scram-sha-256 \\
                    -E UTF8 --locale-provider=builtin --builtin-locale=C.UTF-8 || return 1
                [ -f "$DATA/PG_VERSION" ] || { echo "initdb finished, but the data folder wasn't created."; return 1; }
                /usr/bin/touch "$MARKER"
                echo "PostgreSQL is set up."
            }

            if set_up; then echo "\(LegoScript.resultMarker) ok"; exit 0; else echo "\(LegoScript.resultMarker) failed"; exit 1; fi

            """
    }
}
