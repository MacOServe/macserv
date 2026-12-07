# MacServ

A Mac-native admin app that brings back much of macOS Server — web hosting, databases, file sharing and directory services — built on Homebrew-installed open-source servers.

- **Website and help:** [macoserve.github.io](https://macoserve.github.io/)
- **App profiles** (more apps for MacServ, which anyone can add to): [MacOServe/macserv-apps](https://github.com/MacOServe/macserv-apps)
- **Download:** [Releases](https://github.com/MacOServe/macserv/releases) (public beta), or install with [Homebrew](#with-homebrew)

<img src="Help/images/overview.png" alt="MacServ's Overview: services, alerts and this Mac at a glance" width="820">

## Installing

1. Download `MacServ-<version>.dmg` from [Releases](https://github.com/MacOServe/macserv/releases), open it, and drag **MacServ** to **Applications**. (If MacServ is opened from anywhere else, it offers to move itself there, because its helper's approval is tied to where it is.)
2. Open MacServ. Its setup assistant installs Homebrew's command line tools if needed, and asks you to allow MacServ's helper in **System Settings › General › Login Items & Extensions**.
3. Choose **Help › MacServ Help** for common tasks: hosting a website, HTTPS, databases, sharing folders, Time Machine, containers, scheduled tasks, keeping the server running, and reaching it from the internet.

**Beta builds aren't notarised by Apple yet**, so the first time you open MacServ macOS says it can't check it. Click **Done**, then go to **System Settings › Privacy & Security**, scroll down to the message about MacServ and click **Open Anyway** (you're asked for your password). You only need to do this once per download. (Or, in Terminal: `xattr -dr com.apple.quarantine /Applications/MacServ.app`.) Then allow its helper as below.

### With Homebrew

If you already have [Homebrew](https://brew.sh), you can install MacServ from the [MacOServe tap](https://github.com/MacOServe/homebrew-tap) instead of downloading it:

```sh
brew tap macoserve/tap
brew trust macoserve/tap
brew install --cask macserv
```

Homebrew asks you to trust a tap before it installs anything from it that isn't Homebrew's own. Then open MacServ from Applications and carry on from step 2 above (the beta still needs **Open Anyway** the first time). Later versions arrive with `brew upgrade --cask macserv`. `brew uninstall --cask macserv` removes the app and its helper but leaves your websites, databases and apps alone; add `--zap` to remove MacServ's own settings, caches and logs too.

Requires an Apple silicon Mac with macOS 15 or later (containers need macOS 26). Server software comes from [Homebrew](https://brew.sh), and MacServ installs and updates it.

### Making a release

Set `MARKETING_VERSION` in `project.yml` first (a beta is `1.2.0-beta.1`) and publish the release with the tag `v` plus that version, marked as a pre-release for a beta: MacServ's update check compares that tag with its own version.

`scripts/make-release.sh` builds a Release copy and puts it on a disk image (`build/MacServ-<version>.dmg`) with a shortcut to Applications. A drag-to-install disk image suits MacServ better than a `.pkg`: the helper is registered by the app itself (SMAppService) the first time it runs, so an installer would add an administrator password prompt and nothing else.

For other people's Macs, sign with a Developer ID and notarise: `DEVELOPER_ID_TEAM=<team id> NOTARY_PROFILE=<notarytool profile> scripts/make-release.sh`. Both come from your environment; nothing secret is stored in the repository.

After publishing a release on GitHub, update the Homebrew cask: the steps are in the [tap's README](https://github.com/MacOServe/homebrew-tap#releasing-a-new-version).

## Building

Requirements: macOS 15 or later, Xcode, [Homebrew](https://brew.sh) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate          # re-run after adding or removing files
open MacServ.xcodeproj
```

The `.xcodeproj` is generated from `project.yml` and isn't checked in.

### Signing

Signing settings come from `Config/Base.xcconfig`. Without anything else the build is ad-hoc signed ("Sign to Run Locally"), which has two drawbacks:
- the helper can't check who signed the app, so it only accepts the exact build it came with (the app's code hash, read when the helper starts), as anyone can ad-hoc sign a program with MacServ's identifier;
- macOS withdraws the helper's approval every time the helper is rebuilt, so it needs a **Repair Helper** each time.

To sign with your own team, create `Config/Signing.local.xcconfig`. It's ignored by git, so your Team ID stays out of the repository:

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

A free Apple ID "Personal Team" (Xcode › Settings › Accounts) is enough for development. The app and helper then pin each other to that team, and the approval survives rebuilds. Distributing to other Macs needs a paid Developer Program membership for a Developer ID certificate and notarisation.

If Xcode reports the certificate as invalid ("0 valid identities"), the Mac is probably missing Apple's current intermediate certificate, [Apple WWDR G3](https://www.apple.com/certificateauthority/). Download it and double-click it to add it to the login keychain.

## How it fits together

```
MacServ.app (runs as you)                     MacServHelper (root, started by launchd on demand)
├─ SwiftUI: Overview, Services, Homebrew,     ├─ writes /Library/LaunchDaemons/com.macserv.service.*.plist
│  Helper, Activity                           ├─ launchctl bootstrap / bootout / enable / disable / kill
├─ Homebrew: install, upgrade, update         ├─ reports job status (launchctl print)
├─ ServiceModule per service                  └─ writes root-owned files under
├─ ConfigTransaction: write → check →             /Library/Application Support/MacServ
│  roll back on failure
└─ HelperClient ── XPC (code-signing checked both ways) ──┘
```

- **Homebrew runs as you.** Homebrew refuses to run as root, so installs and upgrades happen in the app, and their output streams to the Activity pane.
- **The helper only does what needs root.** It accepts connections only from the MacServ app. It manages only launchd jobs labelled `com.macserv.service.*`, runs only programs from Homebrew or system locations, and writes only inside `/Library/Application Support/MacServ`. It builds launchd plists itself from a validated `DaemonSpec`, so the app never passes it a raw plist. It exits after 30 seconds without connections, and launchd restarts it when the app next connects.
- **Services are modules.** Each service implements `ServiceModule`: the Homebrew formulae it needs, its launchd jobs, how to write and check its configuration, its log files and its settings view. `ServiceController` handles installing, starting, stopping and status the same way for every module.
- **MacServ owns the config files it generates.** When the app launches, it regenerates the configuration of running services and reloads them if anything changed, so fixes in a new version apply without a manual Save. Configuration changes go through `ConfigTransaction`, which writes the files, runs the service's own check (for Apache, `apachectl configtest`) and puts the previous files back if the check fails.
- **Start and stop survive reboots.** Start enables the job, so it also runs at boot. Stop disables it, so it stays stopped after a reboot. This matches how Server Admin behaved.
- **Logs** go to `/Library/Logs/MacServ/<label>.log`.

### Apache

- **MacServ writes the whole config.** It generates the complete `httpd.conf` in `/Library/Application Support/MacServ/apache/` (root-owned, written through the helper) and runs Homebrew's `httpd -D FOREGROUND -f` with it. Homebrew's own `/opt/homebrew/etc/httpd/httpd.conf` is never used or changed.
- **Settings live in `~/Library/Application Support/MacServ/apache.json`.** Saving validates every field, generates the config, runs `httpd -t` on it, and puts the previous file back if the check fails. If Apache is running, it then gets a graceful restart (`SIGUSR1`), which lets current requests finish.
- **Modules load in a safe order.** They follow the order of Homebrew's sample config (`etc/httpd/original/httpd.conf`), so modules load before the ones that depend on them.
- **Your own directives** go in `/Library/Application Support/MacServ/apache/custom/*.conf`, which MacServ includes but never touches.
- **Websites** (Settings › Sites) are name-based virtual hosts, one generated file each in `apache/sites/`. Files for deleted websites are removed as part of the same config check, so they come back if the check fails.
  - Each website has Server Admin's panes: General, Options (folder listing, CGI, SSI, `.htaccess`, WebDAV), Aliases & redirects, Realms, and Logging.
  - The **default website** is the first entry in Sites, with the same panes as any other website (it has no address, port or Logging pane, because it answers on every port and uses the main logs). Its name is the server's `ServerName`. Its settings are generated into `apache/default-site.conf`, which is included at the top level of `httpd.conf` and inside the default virtual host that comes first on every address and port a website uses. So it answers any request that matches no website, whichever port that request arrives on.
  - **WebDAV needs write access.** Apache serves files as `_www`, so the site editor shows whether `_www` can change the web folder. It offers to fix that when WebDAV is turned on, or a folder is chosen for a WebDAV site. The fix is an inherited ACL entry for `_www`, added as you, so it only works on folders you own.
  - In WebDAV folders, index pages are only used for GET, HEAD and POST. Otherwise WebDAV clients would get the index page instead of the folder, and Finder would decide the server has no WebDAV.
  - Listen directives cover every website's port, and specific addresses already covered by "all addresses" are dropped.
  - Modules a website's features need (for example `dav` and `dav_fs` for WebDAV) are switched on automatically and shown as "Used by a website".
- **Web users** (Settings › Users) can log in to realms. Their passwords are hashed with Apache's `htpasswd` (bcrypt), with the password sent through standard input. The hashes go into `apache/auth/web-users.htpasswd`, owned by `root:_www` with mode 0640. Realms separate browsing (GET, HEAD, OPTIONS, PROPFIND, POST) from authoring (all other methods, which is what WebDAV uses to change files). Stage 7's directory will replace this user list.
- **Clash checks before Apache starts:** macOS's built-in Apache (`org.apache.httpd`, which MacServ can switch off), Homebrew's own `brew services` Apache, and other programs on the configured ports.
- **Logs** go to `/Library/Logs/MacServ/apache-error.log` and `apache-access.log`.

### MariaDB

- **Version:** MacServ installs a long-term-support (LTS) version by default (`mariadb@11.8`). You can choose another in Settings › General before the first start. After that the version is fixed, because MariaDB can't move data back to an older version.
- **Runs as `_mysql`**, with `mariadbd --defaults-file=/Library/MacServ/mariadb/my.cnf`, so no stray `/etc/my.cnf` is read. The data is in `/Library/MacServ/mariadb/data` (owned by `_mysql`, mode 0750), and the socket is `/Library/MacServ/mariadb/run/mysqld.sock`. MariaDB lives in `/Library/MacServ` rather than under "Application Support" because `mariadb-install-db` is a shell script that breaks on spaces in paths. The helper may write to both places. Errors go to MacServ's log for the job. Every change is checked with `mariadbd --help --verbose` against a copy of the config pointing at a temporary folder.
- **No stored passwords for administration.** On first start, a generated `setup.sh` runs once as a root launchd job. It runs `mariadb-install-db` with `--auth-root-authentication-method=socket --auth-root-socket-user=<you>`, then checks that MariaDB's system tables really exist before writing the `.set-up` marker the app relies on. If a failed earlier attempt left only MariaDB's own files, the script clears them first; anything else in the data folder makes it stop rather than touch it. Your Mac account then logs in through the socket as an administrator with no password, and so does root (used for backups). The app's SQL goes to the `mariadb` client through standard input, so passwords never appear in a process listing. Database, user and host names are checked against strict patterns, and every string is quoted.
- **Network:** MariaDB listens on 127.0.0.1 only, unless you choose "Allow other computers to connect". Even then, each database user must also be allowed to connect from "Anywhere". PHP-FPM's `mysqli`/`pdo_mysql` default socket is MariaDB's socket, so a website's database host of `localhost` just works.
- **Settings panes:**
  - **Databases:** create (optionally with a matching user and a generated password, shown once), see sizes, delete.
  - **Users:** create, set full / read-only / no access per database, set passwords, delete. MariaDB's own accounts and yours are protected.
  - **Backups:** the schedule, Back Up Now, and per-database restore.
- **Backups:** a daily root launchd job (`com.macserv.service.mariadb-backup`, at a time you choose) runs `mariadb/backup.sh`, so it works with MacServ closed.
  - Each database is dumped with `mariadb-dump --single-transaction --routines --events --triggers` to its own `.sql.gz`, plus the user accounts (`--system=users`).
  - The dumps go in a dated folder in `mariadb/backups` (group `admin`, so the app can list them). Only the newest N folders are kept.
  - Restore works one database at a time. It saves the database's current contents first, in a "before-restore" folder, so a restore can be undone. Only files inside the backups folder are accepted.
- **Upgrades** use the safe upgrade. After the new version passes its health check (`mariadb-admin ping`), `mariadb-upgrade` updates MariaDB's own tables.
- **Graphs** add queries per second and open connections.

### PostgreSQL (optional component, off until chosen)

- **Version:** `postgresql@18` by default (17 or later can be chosen before the first start). After that the version is fixed, because a new major version needs `pg_upgrade`.
- **Runs as macOS's own `_postgres` account**, with `postgres -c config_file=/Library/MacServ/postgresql/postgresql.conf`. That file sets `data_directory`, `hba_file` and `ident_file`, so the copies initdb leaves in the data folder are never read. The data is in `/Library/MacServ/postgresql/data` (owned by `_postgres`, mode 0700) and the socket folder is `/Library/MacServ/postgresql/run`. The launchd job sets `LC_ALL=C`: without a locale, macOS's libraries start a thread during start-up and PostgreSQL stops with "postmaster became multithreaded". Every change is checked first with `postgres -C` against a copy of the config pointing at an empty folder.
- **No stored passwords for administration.** A generated `setup.sh` runs once as a root launchd job: `sudo -u _postgres initdb -U <you> --auth-local=peer --auth-host=scram-sha-256 -E UTF8 --locale-provider=builtin --builtin-locale=C.UTF-8`, only into an empty folder. Through the socket, `pg_ident.conf` maps your Mac account, root (backups) and `_postgres` to the administrator role, and other Mac accounts to roles of their own name. SQL goes to `psql` through standard input with `ON_ERROR_STOP`, names are checked and quoted, and strings are quoted.
- **Network:** `localhost` only by default. "Allow containers" listens on all addresses but `pg_hba.conf` admits only this Mac and Apple's container network (192.168.64.0/24; containers reach the Mac at 192.168.64.1). "Allow other computers" admits everyone. Every TCP login needs a SCRAM password; nothing is `trust`.
- **Databases:** Add Database creates a database owned by a new login role of the same name with a random password, shown once with the connection details. Roles can be given a new password. Deleting a database also removes its role if it owns nothing else.
- **Backups** (daily, as root): `pg_dump -Fc` for each database into a dated folder, plus `pg_dumpall --globals-only` for the roles; the newest N are kept. Restoring a database first dumps its current contents to a `…-before-restore` folder, then runs `pg_restore --clean --if-exists`. A database that's been deleted is recreated with its owner (`pg_restore --create`), putting back missing roles from the same backup.

### Valkey (optional component, off until chosen)

- Valkey (the open-source continuation of Redis), from Homebrew's `valkey`, for apps' caches, sessions and queues.
- **Runs as its own hidden account** (a website-style `_ms…` account with a fixed ID). The config `/Library/MacServ/valkey/valkey.conf` is root's, mode 0640, readable by that account's group, because it holds the password. The data is in `/Library/MacServ/valkey/data`.
- **Always has a password.** MacServ makes a random one on first start and keeps it in your login keychain (service "MacServ", account "valkey"). Settings shows it, copies it, and can make a new one (Valkey restarts). `valkey-cli` gets it through `REDISCLI_AUTH`, never on the command line.
- **Network:** 127.0.0.1 and ::1 by default. "Allow containers and other computers" listens on all addresses; Valkey can't tell the two apart, so the password is what keeps others out.
- **Memory:** a maximum (default 256 MB) with least-recently-used eviction, and optional snapshots to disk. Changes are checked by starting a copy with networking off: a bad setting stops Valkey at once with "FATAL CONFIG FILE ERROR".

### Sign-in (optional component, off until chosen)

- **One sign-in in front of websites and apps**, with [Authelia](https://www.authelia.com). People sign in with a password, plus a one-time code (TOTP) or a passkey where a website asks for it, and stay signed in across every protected website in the same domain.
- **How requests flow:** browser → Apache (HTTPS, as for any website) → a Caddy that listens on 127.0.0.1:9092 only → Authelia (127.0.0.1:9091) is asked whether this person may see this website (`forward_auth`) → the app. Apache has no clean way to ask Authelia itself (its `mod_authnz_fcgi` route doesn't work with PHP-FPM), and Caddy is one of the web servers Authelia supports. One Caddy serves every protected website. Caddy replaces any `Remote-User`, `Remote-Groups`, `Remote-Email` or `Remote-Name` headers the browser sends with Authelia's. Apache never caches a protected website's pages.
- **Authelia is built by MacServ.** There's no Homebrew formula or macOS release, so MacServ builds it with Go: `go mod download` fetches the source and checks it against Go's public checksum database, and the web pages come from the release, checked against its `checksums.sha256`. The program goes in Homebrew's `var/macserv/signin`. Settings › General checks for and builds new versions.
- **Runs as one hidden account** (a website-style `_ms…` account), as two launchd jobs. The files are in `/Library/MacServ/signin`: `configuration.yml` and `users.yml` (root's, readable by that account), `Caddyfile`, and `data` (that account's only: the SQLite database and messages). The session, storage and reset secrets are random files made once in `secrets`, passed to Authelia through `…_FILE` environment variables, and never read by MacServ. Every change is checked with `authelia config validate` and `caddy validate` against copies with stand-in secrets.
- **People are managed in MacServ** (Sign-in › People): name, full name, email, groups, and a password stored as a bcrypt hash made with Apache's `htpasswd` (through standard input). People can't reset or change their own passwords in Authelia.
- **Protecting a website** (Sign-in › Websites): any website that passes requests to an app on this Mac, such as those Apps installs. Choose which groups may use it and whether it needs a second factor. Apache then sends it through Caddy; if Sign-in is stopped, the website can't be reached rather than opening up. Protected websites must be in the sign-in page's domain (auth.example.com → example.com and its subdomains), because they share its cookie.
- **The sign-in page** is a website MacServ makes (HTTPS, passing requests to Authelia). A test address gets an /etc/hosts entry and a self-signed certificate trusted on this Mac.
- **Codes:** setting up a one-time code or passkey needs a code Authelia would email. MacServ doesn't send email yet, so Sign-in › Codes shows the latest message (read through the helper, the only file it reads for Sign-in).

### Monitoring, alerts and updates

- **While MacServ is open** (in a window or just the menu bar), it checks every 5 seconds. Services keep running when it's closed; turn on Settings › Open MacServ when I log in to keep it watching.
  - **Resources:** each running service's CPU and memory, added up over its launchd job's whole process tree (`ps`), so Apache's and PHP-FPM's `_www` workers count too.
  - **Apache's own figures:** requests per second, busy workers and traffic sent, read from its status page `/macserv-status?auto`. That page is generated after any realms and skips the HTTPS redirect, and `Require local` means only this Mac can read it. The `status` and `authz_host` modules are always loaded for it.
  - **Graphs:** each service has a Graphs tab covering the last 15 minutes or hour (history is kept in memory), with one measure per chart and a hover read-out. Overview cards show the latest figures.
- **Alerts** appear in Overview (with a count in the sidebar), in the menu bar, and as macOS notifications the first time each one appears. An alert must be seen in two checks in a row, so a restart doesn't raise one. Dismissed alerts come back if the problem clears and then returns. They cover:
  - a job launchd has loaded but whose program keeps stopping;
  - clashes;
  - certificates in use within 21 days of expiry, and Let's Encrypt certificates that haven't renewed with 20 days left;
  - less than 5 GB (or 5%) of free disk space;
  - updates for MacServ's packages.
- **Update checks:** a daily check (`brew update`, then looking at MacServ's packages) can be switched off in Settings. It only looks; upgrading is always your choice.
- **New versions of MacServ:** once a day (Settings › General), and from MacServ › Check for Updates…, MacServ reads its GitHub releases (`api.github.com/repos/MacOServe/macserv/releases`) and compares their tags with its own version (`CFBundleShortVersionString`, from `MARKETING_VERSION`) as semantic versions, so `0.9.0-beta.2` < `0.9.0`. Drafts are skipped; betas are only offered to someone running a beta. A newer version shows on the Overview and in the menu bar with a link to its release page; if Homebrew's cask installed MacServ (`Caskroom/macserv` exists), it suggests `brew upgrade --cask macserv` instead. It never downloads or installs anything itself. Cut-down editions don't check, since they'd be offered the full edition.
- **Safe upgrade:** a service's Upgrade button and Homebrew › Upgrade MacServ's Packages do the following:
  1. remove older kept versions;
  2. upgrade with `HOMEBREW_NO_INSTALL_CLEANUP`, so the version being replaced stays installed;
  3. check the configuration with the new version;
  4. if the service was running, restart it, wait for launchd to report it running, and run the module's health check (Apache must answer its status page; PHP's sockets must appear).
  
  If anything fails, MacServ rolls back. **Roll Back** does the same by hand while a previous version is kept. Rolling back removes the newer version from the Cellar and points Homebrew back at the previous one: `brew link`, or the `opt/` link directly for keg-only formulae such as `php@8.4`. It then pins the formula, so upgrades leave it alone until you click Unpin. Rollback covers the service's own formulae, not dependencies upgraded alongside them.
- **Prevent sleep** (Overview › This Mac) runs `/usr/bin/caffeinate -dims` as the launchd job `com.macserv.service.keep-awake`. It keeps the Mac and its display awake, preventing system sleep on mains power only. It survives MacServ quitting and restarts, until switched off.

### File Sharing (sidebar › File Sharing)

- **macOS's own SMB server**, as macOS Server's File Sharing used, rather than Samba. Users log in with Mac accounts, it works with Finder and Time Machine, and it survives macOS updates. Samba is kept for the domain services later.
- **On/off:** the helper enables and bootstraps (or boots out and disables) Apple's `com.apple.smbd` launchd job, and sets `EnabledServices` in `com.apple.smb.server`. MacServ reads the state with `launchctl print system/com.apple.smbd`, which needs no root.
- **Shares** are macOS share points, made with `sharing -a <folder> -S <name> -n <name> -s 001 -g <guest> -R <read-only> -E <encrypted>`, edited with `sharing -e`, and removed with `sharing -r`. Renaming a share or moving it to another folder removes and re-adds it. Shared folders must be inside /Users or /Volumes, with no symbolic link in their path. **Time Machine destination** is the `.com.apple.timemachine.supported` marker file in the folder (the same one macOS's SharePointManagement uses).
- **Access** gives a user or group read-only or read & write access with ACL entries on the folder. They're added with `chmod +a`, and inherited by existing contents (`find … -type f -o -type d -exec chmod +ai`) and by anything added later. Taking access away removes exactly MacServ's two entry texts (`chmod -R -a`), so ACL entries MacServ didn't make are never touched. The helper only changes access on folders that are currently shared, never follows symbolic links, and refuses `root` and `wheel`. A test runs these exact steps on a real folder.
- **Server settings:** the computer name for Windows (NetBIOS), workgroup and description, written to `com.apple.smb.server`. netbiosd is restarted so network browsing updates.

### System Information (sidebar › This Mac)

A Webmin-style page, refreshed every 3 seconds and read directly from macOS without running any commands (sysctl, Mach host statistics, `getmntinfo`/`statfs`):
- **System:** names, macOS and kernel version, model, uptime and start time, processes;
- **Processor:** chip, performance and efficiency cores, load averages, and CPU use (user and system) between readings;
- **Memory:** used of total, app memory, wired, compressed, free, and swap (virtual memory);
- **Disks and mounts:** the startup disk, other disks and network volumes, with type, device and usage. macOS's internal system volumes are left out;
- **Network:** IPv4 addresses by interface.

Bars turn orange at 80% and red at 95%, and the figures are always written out too.

### Built-in Services (sidebar › This Mac)

- **Content Caching:** `AssetCacheManagerUtil activate` or `deactivate`. The status comes from `-j status` (no root needed). The size limit is `CacheLimit` in `com.apple.AssetCache` followed by `reloadSettings`, and Empty Cache is `flushCache`.
- **Remote Login (SSH and SFTP)** and **Screen Sharing:** Apple's `com.openssh.sshd` and `com.apple.screensharing` launchd jobs, enabled and bootstrapped, or booted out and disabled. They're on when loaded. The page shows the `ssh`/`sftp`/`vnc://` addresses, and who may use SSH (the `com.apple.access_ssh` group, if there is one).
- **Printer Sharing:** `cupsctl --share-printers` or `--no-share-printers`, plus `lpadmin -p <printer> -o printer-is-shared=…` for each printer (only printers `lpstat` lists).
- **Firewall:** macOS's application firewall state (on/off, stealth mode, block-all), read with `socketfilterfw`, with a link to its settings.
- **Utilities:** opens Directory Utility, Keychain Access, Activity Monitor, Console, Disk Utility and Terminal.
- The helper only switches these four services (helper protocol 10). Managed Macs may have some of them restricted by a profile; MacServ shows the error.

### Power (sidebar › This Mac)

- **Always on:** Prevent sleep (`caffeinate -dims` as a launchd job), moved here from Overview, plus the current power source.
- **Energy:** computer and display sleep (or Never), wake for network access (`womp`), Power Nap and, on Macs that support it (`pmset -g cap` lists `autorestart`; laptops don't), starting up after a power failure. Applied with `pmset -a`.
- **Schedule:** `pmset repeat` with one start-up/wake event and one sleep/shut-down/restart event, each on chosen days at a chosen time. MacServ keeps its copy of the schedule in `power-schedule.json`, because pmset's own listing is hard to read back.
- **One-off restart:** `pmset schedule restart "MM/dd/yy HH:mm:ss"`. Restarts MacServ scheduled are listed with Cancel (`pmset schedule cancel restart <date> pmset`), and other power events (macOS's own wake-ups) can be shown.
- The helper only runs these pmset commands, built from checked values (protocol 12).

### Scheduled Tasks (sidebar › This Mac)

- **A task is a script with a schedule**, installed by the helper as a launchd **daemon** (`com.macserv.service.task-<id>`), so it runs whether or not anyone is logged in, even after a restart. It runs as you (the job's `UserName`) or as root.
- **Schedules:** every N minutes (`StartInterval`, new in helper protocol 11), hourly, daily, weekly or monthly (`StartCalendarInterval`, monthly limited to days 1–28), or at startup (`RunAtLoad`).
- **The script** is written to `/Library/Application Support/MacServ/tasks/task-<id>.sh`, wrapped so your commands run in a subshell between "started" and "finished, exit code N" lines. The log is `/Library/Logs/MacServ/<label>.log`. The page shows the last run, its result and the log. **Run Now** kickstarts the job. Changing a schedule unloads and reloads the job without running it.
- **Alerts:** a task set to alert, whose last run failed (non-zero exit code), raises a "Scheduled task failed" alert.
- **Other scheduled jobs:** a read-only list of your crontab, and of other software's jobs in `~/Library/LaunchAgents`, `/Library/LaunchAgents` and `/Library/LaunchDaemons`, with each schedule summarised. **Edit Your Crontab in Terminal…** opens `crontab -e` with nano.

### Backups (sidebar › This Mac)

- **A backup job is a scheduled task** that MacServ writes the script for (the task is marked `managedBy: "backups"`, so Scheduled Tasks lists it but sends you to Backups to edit or delete it). Jobs are kept in `backups.json`; it gets the task's log, Run Now and failure alerts.
- **Copy:** `/usr/bin/rsync -a [--delete] [--exclude …] -- <folders> <destination>/` (macOS's openrsync), so each folder is copied into the destination by name and only changes are sent. Mirroring deletions is off by default.
- **Archive:** `tar -czf <destination>/<name>-<date-time>.tar.gz -C / <folders>`, then removes all but the newest N archives with that name.
- **Every run first checks the destination folder exists**, and fails with a clear message if not (a disconnected disk), rather than filling the startup disk at an empty mount point. Jobs run as root by default, so they can read everyone's files.
- The page also shows this Mac's own Time Machine (with links to its settings and to the Time Machine shares for other Macs in Built-in Services) and a link to MariaDB's database backups.

### Settings (MacServ › Settings…, ⌘,)

- **Three tabs:** General (open at login, the menu bar icon, alert notifications, daily update checks), Components and Helper. It opens from the app menu, the menu bar menu, or Settings… at the bottom of the sidebar.

### Components (Settings › Components)

- **Each component can be switched off:** Web, PHP, MariaDB, PostgreSQL, Valkey, Sign-in, Containers, and File Sharing with Users & Groups. Turning one off stops it, after a confirmation, then hides it from the sidebar, Overview and menu bar. It's then left out of monitoring, alerts, start-up configuration checks, keep-running and update checks. Its settings, data and Homebrew package are kept, so turning it back on restores it. This is stored per Mac (`disabledComponents` in user defaults).
- **New installs start with MariaDB, PostgreSQL, Valkey and Sign-in off.** The setup assistant's third step, "Choose what to use", turns components on or off before anything is installed. A Mac where one is already set up keeps it on. MacServ records which components each Mac has seen (`knownComponents`), so components added in later versions start off on existing Macs too.
- Planned alternatives (Nginx or Caddy, PostgreSQL, Samba, a Docker-compatible API) are listed against each component, ready for when they're added, alongside Apps.

### Users & Groups (sidebar › Users & Groups)

- **Sharing-only accounts**, as macOS Server had: they log in to shares from Macs and Windows but can't log in to the Mac. They're made through **OpenDirectory** in the helper, never `sysadminctl` or `dscl -passwd`, so passwords travel as data over the code-signed XPC connection and never appear as command-line arguments. Each gets the next free ID from 501, primary group `staff`, shell `/usr/bin/false` and home `/var/empty`. If any step fails, the half-made account is deleted.
- **SMB passwords:** SMB needs an extra password hash (SMB-NT). MacServ turns it on with `pwpolicy -u <name> -sethashtypes SMB-NT on` and then sets the password, which creates it. For accounts MacServ made, setting the password does this. For any other account, "Allow File Sharing" needs **that account's own password**: macOS checks it (`verifyPassword`), then sets it to itself, so the password doesn't change. Whether each account has SMB is read through the helper (`pwpolicy -gethashtypes`).
- **MacServ only changes what it made.** Accounts it creates join the hidden group `com.macserv.users`; only those can have their password set or be deleted (they're removed from every group first). Groups it creates carry the comment "Managed by MacServ"; only those can have their members changed or be deleted. The helper enforces both. System accounts (`_…`, IDs under 500) and reserved names such as `root`, `admin` and `staff` are refused.
- **Groups** get the next free ID from 501. Members are added and removed with OpenDirectory (`addMemberRecord`), which keeps both GroupMembership and GroupMembers right. Give a group access to a share in File Sharing, then manage who's in it here.
- **Reading** the accounts and groups needs no special rights: `dscl -plist . -readall`.

### Containers (sidebar › Containers)

- **Apple's `container` tool** (Homebrew `container`) runs each container in its own lightweight Linux VM. Its services are **per-user launch agents**, so containers run while you're logged in. For a server that comes back by itself, turn on automatic login and Settings › Open MacServ when I log in. MacServ runs `container` as you; the helper isn't involved.
- **MacServ keeps a description of each container** in `~/Library/Application Support/MacServ/containers.json` and creates the container from it (`container create`, labelled `com.macserv.id=<id>`). Changing a setting replaces the container, because `container` can't change one in place, so data belongs in mounted folders. Environment values go through a temporary `--env-file` (mode 0600, deleted straight afterwards), never on the command line.
- **Run from `opt/container`:** MacServ runs `<prefix>/opt/container/bin/container` and starts the services with `--install-root <prefix>/opt/container`. `container` 1.7 works out its install folder from where it's run from, and run from `bin/` it looks for its plugins in Homebrew's root, where they aren't. It then fails with "cannot find any plugins with type network" and restarts every 10 seconds.
- **Every `container` command has a time limit:** 10 seconds for status, up to 15 minutes for creating a container, which may download an image. A service that's loaded but not answering shows as "not responding", with **Restart Services**: MacServ unloads your `com.apple.container.apiserver` launch agent, waits for it to go, and starts it again. The keep-running check does this automatically, at most every 10 minutes.
- **Stopping the services never uses `container system stop`:** in 1.7.1 that deletes every container (found while testing). MacServ instead runs `container stop --all`, so no VMs are left behind, then unloads the `com.apple.container.apiserver` launch agent and waits for it to go. Any `container-runtime-linux` VM still running after that, for example when the service was stuck, is ended, because it can't be managed any more and makes `container start` report "expected to be in created state, got: running".
- **Starting the services** first unloads a service that's loaded but not answering (`container system start` otherwise waits on it forever). It then starts with `--install-root`, checks the service answers, and tries once more from a clean slate if it doesn't. Before that second try it sets aside any network whose `networks/<name>/entity.json` isn't readable JSON: an unclean shutdown can leave it empty or half-written, and container-apiserver then fails every start ("entity already exist"). The folder moves to `~/Library/Application Support/MacServ/container-quarantine`, and Activity names it; `default` is recreated when the services start, while other networks need making again. Stop Services counts as a deliberate stop: Keep running leaves containers stopped until Start Services.
- **Upgrading `container`** (from Homebrew's page) stops the containers and services first, as Apple requires, then starts them and the containers set to keep running.
- **Keep running:** `container` has no restart policy. MacServ starts containers marked Keep running when it launches (starting the container services if needed), and the monitor restarts them every 30 seconds if they've stopped, except ones you stopped yourself.
- **Kept data:** each container can keep data in **volumes** (`container volume create`, mounted with `--mount type=volume,…`) or in **folders** on the Mac (bind mounts). Both survive the container being replaced or deleted; tested by writing to a volume, deleting and recreating the container, and reading the file back. A volume is an ext4 disk image that only takes the space actually used. MacServ creates missing volumes before creating the container, labelled with the container's id.
  - **Check Image** pulls the image for `linux/arm64` and reads its OCI config from `container`'s content store, `<app root>/content/blobs/sha256`. `container image inspect` leaves out `Volumes` and `ExposedPorts`. MacServ adds a volume for each declared data path (`VOLUME`) and a port for each exposed one (`EXPOSE`). Saving a new container does this automatically and asks you to review what it added.
  - **Warnings:** the editor warns when one of the image's data paths isn't kept (a mount at that path or a parent covers it), with **Keep in Volumes**. Saving changes to an existing container that would lose such data asks first. A container with no volumes or folders gets a warning.
  - **Deleting a container** keeps its volumes unless you choose "Delete Container and Its Volumes", which skips volumes other containers use. Folders on the Mac are always kept. Containers › Volumes lists every volume with the space it uses and the containers using it, and deletes unused ones.
- **Each container has its own page** (click it in the list):
  - actions: Start, Stop, Restart, **Shell**, Logs, Edit, and More › Force Stop / Delete;
  - live CPU, memory and process count;
  - network, address and ports, with Open in Browser;
  - kept data with sizes and Show in Finder (a volume shows its disk image);
  - image and options.
- **Graphs and logs:** the Containers page has Containers | Graphs | Logs tabs. Graphs show all containers' CPU, memory and processes together; Logs shows the container services' own log (`container system logs --last 1h`). Each container's page has Overview | Graphs | Logs, with its own graphs and output (`container logs -n 300`), refreshed every 5 seconds. The monitor reads `container stats` every 10 seconds while MacServ is open and keeps an hour of history.
- **The sidebar light** is red only when the container services are in trouble, grey when they're stopped, yellow ("Some stopped") when they're fine but any container is stopped (often on purpose), and green when every container is running.
- **Shell** opens Terminal inside the container (bash if the image has it, otherwise sh). It works through a temporary `.command` file run by Terminal, not AppleScript, so macOS doesn't ask for automation permission. The file is deleted afterwards.
- **Erase Data** is behind a padlock on the container's page. It stops and deletes the container, deletes its volumes (except ones another container uses), moves its folders to the Trash, then recreates it empty.
- **Advanced options:** Intel (amd64) images with Rosetta (`--arch amd64 --rosetta`), run-as user, working folder, an init process (`--init`) and a read-only system disk (`--read-only`).
- **Container Settings** (toolbar): defaults for new containers (CPUs, memory, keep running, and whether Check Image keeps data in volumes or in folders under a base folder, `/Users/Shared/Containers/<name>/…` by default), plus disk space from `container system df` and **Remove Unused Images** (`image prune --all`). `container` 1.7.1 has no command for setting its own defaults, so these are MacServ's.
- **Ports** are published either on 127.0.0.1 ("This Mac only", for proxied apps) or on every address ("Other computers too"). They must be 1024 or above, because `container` runs as you and lower ports need root ("Binding to ports below 1024 requires root privileges"). Apache provides 80 and 443 through proxy websites. MacServ picks free ports from 20000 up.
- **Networks** (Containers › Networks): `default` is NAT. You can add NAT networks, or **private** ones (`--internal`, vmnet host-only) with your choice of subnet. Tested: this Mac reaches a container on a private network by its own IP (for example 192.168.77.2) and through published ports, while the container can't reach the internet. Each container joins one network.
- **Own address on the local network:** not possible with `container` 1.6.1. Its vmnet plugin supports only NAT and host-only (`com.apple.security.virtualization`); vmnet's bridged mode needs the restricted `com.apple.vm.networking` entitlement. See the roadmap.
- **Proxy websites** (Web › Sites › General › Serves: An app):
  - The website sends every request to an app, `http://127.0.0.1:<port>` for a container, picked from a menu.
  - The config uses `ProxyPass / … upgrade=websocket`, `ProxyPassReverse`, `ProxyPreserveHost On` and `X-Forwarded-Proto`; `X-Forwarded-For` is added by `mod_proxy`.
  - Let's Encrypt's checks, MacServ's status page and the website's aliases are excluded.
  - HTTPS, realms and caching apply in front of the app.
  - Tested against a container: headers reach the app, Let's Encrypt's checks are served by Apache, and realms still ask for a password.

### Caching (Web › Settings › Caching)

- **Compression** (on by default) uses `AddOutputFilterByType BROTLI_COMPRESS;DEFLATE` for text types, so Brotli is used when the browser accepts it, otherwise gzip. Images, video and archives are left alone.
- **Browser caching** (on by default, 1 week) sets `mod_expires` lifetimes, which also send `Cache-Control: max-age`, for images, fonts, CSS, JavaScript and media. HTML isn't covered, so page edits show straight away.
- **Server cache** (off by default) uses `mod_cache_disk` in `apache/cache` (owned by `_www`).
  - Pages are kept for a lifetime you choose. `CacheIgnoreNoLastMod` and `CacheDefaultExpire` let PHP output be cached too.
  - **`CacheQuickHandler off`**, so access control (realms) always runs before a cached copy is served.
  - Requests with a `Cookie` or `Authorization` header set `no-cache`, so anyone who might be logged in gets a fresh page.
  - `X-Cache` headers show HIT, MISS or REVALIDATE.
  - The size limit is enforced hourly by `htcacheclean`, running as `_www` from the launchd job `com.macserv.service.apache-cache-clean`.
  - **Clear Cache** empties it.
  - A website can opt out in its Options pane, which adds `CacheDisable /`.

  All of this was checked on a running Apache: Brotli and gzip negotiation, expiry headers, MISS then HIT, cookies bypassing the cache, and a protected page still asking for a password after an authenticated request was served.

### Apps (sidebar › Apps)

- **A catalog of apps**, each marked as running natively with Web, PHP and MariaDB, as a Homebrew service, in a container, or as a Mac app, always behind its own website. Available: WordPress, MediaWiki, Nextcloud, Vaultwarden, Uptime Kuma, Paperless-ngx, Docmost, Immich, OpenProject, ONLYOFFICE Docs, Forgejo, SFTPGo, AdGuard Home and Jellyfin.
- **App profiles:** apps that run in a container are described by a YAML profile (an image, its port, volumes, what it needs from this Mac, and its environment with `{{placeholders}}` such as `{{postgres.url}}`), not code. MacServ's own are in `Profiles/`; the format is in the [profiles repository](https://github.com/MacOServe/macserv-apps). Profiles are declarative: they can't run anything on the Mac, and each is checked (`AppProfile.validate()`) before it's used. They come from three places, in rising priority: the profiles repository (**Check for New Apps** downloads its `main` branch; these are marked **Community** and can't replace an app MacServ has), the ones MacServ comes with, and your own in `~/Library/Application Support/MacServ/Profiles` (marked **Yours**).
- **Import docker-compose.yml…** makes a draft profile from a compose file for you to check and save: the service that publishes a port becomes the app; PostgreSQL and Redis/Valkey services become this Mac's PostgreSQL and Valkey (and their host names in the environment become `{{postgres.host}}` and `{{valkey.host}}`); named volumes become volumes, bind mounts become folders under `/Users/Shared/Apps/<address>`, and `mem_limit` becomes its memory. Anything it can't carry over (other services, `env_file`, `${VARIABLES}`, the Docker socket, and settings a profile has no place for, such as `command`, `entrypoint`, `user`, `extra_hosts`, `privileged` and `cap_add`) is listed, with what it means for the app.
- **Every installed app has the same controls**, worked out from a small `controls` entry in its catalog definition (its health page, where updates come from, whether it can be stopped) and its kind: a status light (is what runs it running, and does its health page answer?), Start, Stop and Restart (its container, its launchd jobs, or the Mac app), **Update** (a new container image and a recreated container; `brew upgrade` and a restart; or its own dashboard for WordPress), and its log. Adding a container app means a profile; apps that need their own installer (WordPress, MediaWiki, Forgejo, SFTPGo, AdGuard Home, Jellyfin) are built in.
- **Every app's installer** checks the address isn't already a website; with **Just for testing on this Mac** it adds the address to `/etc/hosts` and makes a self-signed certificate for it, trusted on this Mac, so test sites use HTTPS too. Otherwise it uses HTTPS when a ready certificate covers the address (Vaultwarden requires one). The website proxies to the app on a port on 127.0.0.1 (from 20000 up). If a step fails, what was made is undone in reverse.
- **Vaultwarden and Uptime Kuma** run in containers (`vaultwarden/server:latest`, `louislam/uptime-kuma:2`, both with arm64 images) with their data in a volume named `<app>-data` and their port open to this Mac only. Vaultwarden gets `DOMAIN` set to the site's address. Removing them keeps the volume, so a reinstall picks it up.
- **Nextcloud** runs in a container, because its setup refuses to install on macOS itself. It uses the official `nextcloud:stable-apache` image, which sets itself up on first start with SQLite (fine for a household or small office) and the administrator from the installer. MacServ waits for `/status.php` to say it's installed, then recreates the container without the administrator variables, so the password isn't kept in MacServ's settings or the container's. `TRUSTED_PROXIES` covers private addresses (requests arrive from the container network's gateway; its port is open to this Mac only) and `OVERWRITEPROTOCOL` matches the website. Everything (files and database) is in its `nextcloud-data` volume.
- **Paperless-ngx and Docmost** use this Mac's PostgreSQL and Valkey rather than their own. The installer turns those components on, installs and starts them if needed, lets containers connect (PostgreSQL's “allow containers”; Valkey's “allow other connections”, still password-protected), creates a database and role named after its container (`app_paperless`) with its own password (a reinstall reuses it, like the volumes, with a new password), and gives each app its own numbered Valkey database (1–15). They reach the Mac at the container network's gateway, `192.168.64.1`. Secret keys are random. Paperless's administrator variables are only used for the first start, as with Nextcloud. Removing the app keeps its volumes and its PostgreSQL database, and clears its Valkey database.
- **OpenProject** uses the all-in-one `openproject/openproject:16` image with its own database in its volumes (4 GB of memory, 4 CPUs). The administrator's password is seeded on first start and the variable removed afterwards; MacServ waits for `/health_checks/default` to pass, which can take ten minutes or more.
- **MediaWiki** installs like WordPress: its own MariaDB database and user, an isolated PHP account, and MediaWiki's command-line installer (`maintenance/run.php install`, with the bundled extensions switched on), which reads both passwords from files only you can read, deleted straight after. MacServ picks the newest finished release from releases.wikimedia.org and checks its OpenPGP signature with Sequoia's `sqv` (Homebrew `sequoia-sqv`, installed when needed) against the release keys at mediawiki.org. `sqv` keeps no keyring and applies Sequoia's standard policy, which refuses SHA-1 and DSA-1024; some older MediaWiki releases are signed that way and won't install. MacServ adds to `LocalSettings.php`: anonymous editing and account creation off (reading stays open), uploads on. It's updated by hand (Update opens MediaWiki's upgrade instructions).
- **Immich** (`immich-server:v3`, 3 GB, 4 CPUs) runs only its server in a container. Its database is in this Mac's PostgreSQL with Homebrew's `pgvector` (installed when needed; Homebrew builds it for PostgreSQL 18 and later) and `DB_VECTOR_EXTENSION=pgvector`, as Immich's preferred VectorChord has no Mac build. Your administrator role creates the extensions it needs (vector, cube, earthdistance, pg_trgm, unaccent, uuid-ossp) in its database, since pgvector needs a superuser. Its job queue is in Valkey, and its photos are in `/Users/Shared/Apps/<address>` mounted at `/data` (kept when the app is removed). After the first start MacServ creates the administrator through Immich's API (`/api/auth/admin-sign-up`) and switches machine learning off (faces and smart search need Immich's separate machine-learning service, not set up yet). Websites that pass requests to an app have `LimitRequestBody 0`, as Apache otherwise refuses uploads over 1 GB.
- **AdGuard Home** runs natively as a root launchd job: macOS only lets root use port 53 on a particular address, and AdGuard switches user before it opens its DNS ports, so it can't give up root. MacServ downloads the newest release from GitHub and checks the program's OpenPGP signature (`AdGuardHome.sig` in the zip) with `sqv` against AdGuard's release key, pinned by fingerprint (`28645AC9776EC4C00BCE2AFC0FE641E7235E2EC6`, as AdGuard's “running securely” guide gives it) and fetched from keys.openpgp.org. The helper puts it in `/Library/MacServ/apps/adguard` (root, 0700); programs there may run as root services only if they and every folder above them are root-owned and writable by root alone, checked when the job is installed and each time it starts (helper protocol 18). Its DNS answers on one of the Mac's network addresses, chosen in the installer, because macOS's DNS forwarder for containers (Internet Sharing, started by `container`) holds port 53 on every address; AdGuard's DNS sockets use SO_REUSEADDR and SO_REUSEPORT, so binding one address beside it works. MacServ writes its first settings (web pages on 127.0.0.1 behind the website, the administrator with a bcrypt password, upstream Quad9 over HTTPS as AdGuard's wizard suggests, DHCP off) and AdGuard keeps the file up to date itself. The installer checks DNS answers with an ANY query, which AdGuard answers itself. Its own update check is off; Update downloads and checks the newest release again. Removing it deletes its folder.
- **ONLYOFFICE Docs** (`onlyoffice/documentserver`, 4 GB) has JWT turned on with a random secret, shown once after installing (and in its container's environment), for connecting Nextcloud's ONLYOFFICE app. It needs HTTPS.
- **SFTPGo** comes from Homebrew and runs as a launchd daemon as its own hidden account, with SQLite and people's files in `/Users/Shared/Apps/<address>`. SFTP listens on port 2022 on every network address; its web admin (`/web/admin`) and web client are on 127.0.0.1 behind the website. SFTPGo creates its first administrator only when it starts with `SFTPGO_DEFAULT_ADMIN_*` set, so MacServ runs it once as you with those variables, checks the administrator can sign in (curl reads the password from standard input), stops it, and then starts the service without them, so the password isn't in the world-readable launchd plist. One SFTPGo per Mac.
- **Forgejo** comes from Homebrew and runs as a launchd daemon (`com.macserv.service.app-forgejo-<id>`) as its own hidden account (`_ms…`, like websites' PHP accounts), with SQLite, its files in `/Users/Shared/Apps/<address>`, no SSH (clone over HTTPS) and sign-ups off. Forgejo only runs as its `RUN_USER`, so MacServ writes `app.ini` with you as `RUN_USER`, runs `forgejo migrate` and `forgejo admin user create --random-password --must-change-password` (shown once, never logged), then switches `RUN_USER` to the account and hands it the folder. Secrets come from `forgejo generate secret`, so Forgejo never needs to rewrite `app.ini`. After `brew upgrade forgejo`, the running copy carries on until it restarts (`sudo launchctl kickstart -k system/<label>`, or restarting the Mac); a Restart button is still to do.
- **Jellyfin** is Homebrew's `jellyfin` cask (the server app, which can use the Mac's hardware video encoding). MacServ adds a launch agent (`~/Library/LaunchAgents/com.macserv.app.jellyfin.plist`) that opens it at login, and proxies its port 8096. Removing it leaves the app and its library in place.
- **WordPress installs natively**, because Apple's container services only run while someone is logged in, and because native installs reuse MacServ's website, HTTPS, PHP, MariaDB backups and monitoring. The installer:
  1. checks the requirements (installing WP-CLI from Homebrew if needed);
  2. downloads `latest.tar.gz` from wordpress.org and checks it against the published SHA-1;
  3. unpacks it into `/Users/Shared/Sites/<domain>`;
  4. creates a MariaDB database and user with a random password;
  5. runs `wp config create` (database host `localhost:<MariaDB socket>`) and `wp core install`, with both passwords sent through standard input (`--prompt`). WP-CLI repeats the command with the passwords filled in, so its output is never logged, and any error is redacted;
  6. adds the website, with PHP as its own account, `.htaccess` allowed (which loads `mod_rewrite`) and HTTPS if a certificate covers the domain, then starts PHP and Web if they aren't running.
  
  If a step fails, the database, its user and the folder MacServ made are removed again. WordPress updates itself from its dashboard: its files belong to the website's own account, so it can.
- **Testing on this Mac:** with **Just on this Mac**, the address (such as `blog.home.localhost`) is added to MacServ's own block in `/etc/hosts`, pointing at `127.0.0.1` and `::1` (helper protocol 14, `setLocalHostNames`; `.localhost` names need 17). The helper only rewrites the lines between its `# BEGIN MacServ test addresses` and `# END` markers, writes the file atomically as root:wheel 0644, and flushes the DNS cache. Names must contain a dot; `localhost` and `.local` names are refused (`.local` belongs to Bonjour). The suggested names end in `.home.localhost` (`*.localhost` can never mean another machine; Chrome and Firefox resolve it themselves and Safari uses the hosts line). Sign-in needs its page and the websites it protects under one parent with a dot in it, because Authelia won't set a cookie for plain `localhost`, so “Just on this Mac” Sign-in uses `auth.home.localhost` and protects apps such as `nextcloud.home.localhost`. Removing the app removes its address.
- **Removing** an app deletes its website, database, database user and website account, and moves its folder to the Trash.

### Websites' own PHP accounts (Web › Sites › General › PHP)

- **"Run this website's PHP as its own account"** is on by default when a website gets PHP. The website gets a hidden account and same-named group (`_ms` and 8 characters of its ID, IDs 400–499, shell `/usr/bin/false`, `IsHidden`), made by the helper through OpenDirectory and listed in the hidden group `com.macserv.siteaccounts`. The helper only ever changes accounts in that group.
- **Its PHP gets its own PHP-FPM pool** (`[site-…]`, running as that account, with the version's php.ini settings) on its own socket, `php/<version>/<account>.sock`. Apache sends its `.php` files there.
- **Its folder is handed to the account:** `chown -R -P account:account` (never following symbolic links) and mode 0750, so another website's PHP can't read its files or its database password. Two inherited access entries are added: `_www` may read (so Apache serves images and CSS), and **you** may read and write (so you can still manage the files in the Finder). This happens when the account first gets the folder, or when the folder changes, not on every Save. Such folders must be inside /Users (not a whole home folder), on another disk, or in Homebrew's `var/www`.
- **Order matters:** `php-fpm -t` checks that each pool's account and group exist, so saving a website makes the account (Apache's step) before PHP's configuration is updated.

### Certificates and HTTPS

- **Certificates** (in the sidebar) are kept for all services, though only websites use them so far. Each has a root-owned folder in `/Library/Application Support/MacServ/certificates/<id>/` holding `cert.pem` (0644) and `key.pem` (0600, root only; Apache reads it before switching to `_www`). Keys are made with Homebrew's OpenSSL in a private temporary folder, written into place through the helper, and the temporary copy is deleted. The list itself is in `~/Library/Application Support/MacServ/certificates.json`.
- **Ways to get one:**
  - **Self-signed:** ECDSA P-256, valid for 825 days (the most macOS accepts for a certificate you trust yourself). **Trust on This Mac** adds it to your login keychain with `security add-trusted-cert`.
  - **Certificate request:** MacServ makes the key and a CSR. When the signed certificate comes back, MacServ checks it matches the request before using it.
  - **Import:** a PEM certificate (plus optional intermediates) and an unencrypted key. MacServ checks the key belongs to the certificate.
  - **Let's Encrypt:** uses [lego](https://go-acme.github.io/lego/), installed from Homebrew when first needed, and the HTTP-01 check (described below).
- **How Let's Encrypt works here:** MacServ writes a script (`lego.sh`) into the certificate's folder and runs it once as a root launchd job (`com.macserv.service.cert-<id>-issue`). The app watches the job's log for the script's last line. Let's Encrypt fetches a token from `http://<domain>/.well-known/acme-challenge/`, which Apache serves on every website from `/Library/Application Support/MacServ/acme`. That path skips realm logins and the HTTP-to-HTTPS redirect. A daily job (`…-renew`, via `StartCalendarInterval`) runs `lego run`, which renews only when due. When the certificate changes, the script installs it as `cert.pem`/`key.pem` and gives Apache a graceful restart. If the first request fails, nothing is left behind.
- **HTTPS for websites:** each website's HTTPS pane, the default website's included, has a certificate, a port (normally 443) and an optional HTTP-to-HTTPS redirect.
  - Each HTTPS website gets a second `<VirtualHost>` with the same content.
  - The configuration allows only TLS 1.2 and 1.3 (Mozilla's "intermediate" profile), with an `shmcb` session cache.
  - Each HTTPS port gets a default `<VirtualHost>` that serves the default website. It uses the default website's certificate, or MacServ's own self-signed fallback certificate if the default website has none.
  - The editor warns when a certificate doesn't name the website, and Web won't apply settings that refer to a missing certificate.

### PHP (Web › PHP)

- PHP has no sidebar entry of its own: it's the **PHP** tab of Web's page, which embeds PHP's own page (status, Start/Stop, settings, graphs, logs). Links to PHP, for example from Overview, open that tab.

- **One PHP-FPM service per PHP version.** Settings › Versions lists Homebrew's `php` (the current release, which moves to each new release when upgraded) and its versioned formulae (`php@8.4` and so on). Adding a version installs it with Homebrew. Each version runs as its own launchd job (`com.macserv.service.php84-fpm`), started as root by launchd, with PHP code running as `_www`.
- **Websites choose a version** in their General pane. Apache hands their `.php` files to that version's Unix socket (`/Library/Application Support/MacServ/php/<version>/fpm.sock`) through `mod_proxy_fcgi`, but only for files that exist. Apache's `proxy` and `proxy_fcgi` modules are switched on automatically. Nothing listens on a network port.
- **Homebrew's `php.ini` and `php-fpm.conf` are never changed.** MacServ generates `php-fpm.conf` in the version's folder. The php.ini settings (limits, errors, time zone, OPcache, number of workers) go into the pool as `php_value` and `php_admin_value`. Extensions are loaded from MacServ's own ini folder, which is added through `PHP_INI_SCAN_DIR`.
- **Checks:** every change runs `php-fpm -t` on a copy of the configuration whose socket, pid and log point to a temporary folder (the app can't create files in the real, root-owned folders). Saving sends `SIGUSR2`, PHP-FPM's graceful reload, and starts any newly added versions. Versions removed from the list have their jobs stopped and removed.
- **Extensions:** the Extensions pane lists what each version has built in, and builds APCu, Redis, Imagick, MongoDB or Xdebug with that version's `pecl`. Builds run with `php_ini` blanked, so PECL doesn't edit Homebrew's `php.ini`. Extensions often lag a brand-new PHP release; when a build fails, the details are in Activity.
- **Logs:** each version's `/Library/Logs/MacServ/<version>-fpm.log` collects PHP-FPM's messages and PHP's errors and warnings.
- **Warnings:** Web's Needs attention section flags websites whose PHP version isn't set up or isn't running. The Versions pane flags versions that are no longer supported, with the date Homebrew stops offering them.

### Known caveat

Service programs run from `/opt/homebrew`, which your user account can write to. In principle, anything running as you could replace a binary that a root service later runs. Plain `sudo brew services` has the same weakness. Services that can drop privileges (Apache, PHP-FPM) are configured to do so. Tightening this further is on the list for the security pass.

## Roadmap

| Stage | Scope | Status |
|---|---|---|
| 0 | Foundations: app shell, privileged helper, Homebrew manager, service framework, test service (darkhttpd) | **Done** |
| 1 | Apache core: Homebrew `httpd`, take over from the built-in Apache, general settings, modules, logs, first-run setup assistant | **Done** |
| 2 | Sites: virtual hosts, aliases and redirects, realms and web users, WebDAV, per-site logs | **Done** |
| 3 | PHP: multiple versions through PHP-FPM, a PHP version per site, `php.ini` settings, extensions | **Done** (versions older than Homebrew's from the `shivammathur/php` tap: later) |
| 4 | HTTPS: self-signed certificates, certificate requests, Let's Encrypt with automatic renewal | **Done** (Let's Encrypt wildcard certificates, which need DNS checks: later) |
| 5 | Monitoring and updates: live status and graphs, alerts, safe upgrade with rollback, prevent sleep | **Done** |
| 6 | MariaDB: databases, users, backups, a database for each site | **Done** |
| 7 | Containers and proxying: Apple's `container` tool to run Linux containers (new; Mac OS X Server never had this); private and NAT networks; reverse-proxy websites for containers and other local apps; a Caching tab for Web | **Done** (own LAN addresses for containers: see below) |
| 8 | File sharing and users: **8a** File Sharing with macOS's SMB server (shares, access, Time Machine); **8b** users and groups (sharing-only accounts, SMB passwords); **8c** Samba domain services | 8a and 8b **done**; 8c to decide |
| 9+ | DNS, DHCP, mail, CalDAV, VPN (WireGuard), firewall (pf), and more | |
| 7b | Containers on their own local-network address, via an IP alias on the Mac's interface plus root port forwarding (Apache for web, a forwarder for other ports); container-compose import; socktainer (Docker-compatible API) | To decide |
| Apps | One-click set-ups built on the stages above, some native (with PHP and MariaDB) and some in containers behind a proxied website: WordPress, Ghost, MediaWiki, Vaultwarden, AdGuard Home, Jellyfin, Gitea / GitLab, and more | Planned (after containers) |
| — | Built-in Services (Content Caching, Remote Login, Screen Sharing, Printer Sharing) and Scheduled Tasks | **Done** |
| — | Apps: catalog, native WordPress installer; per-website PHP accounts | **Done** (more apps next) |
| — | Backups (This Mac): rsync copies and .tar.gz archives on a schedule; Time Machine status; System Information; firewall state | **Done** |
| — | Power (This Mac): prevent sleep, energy settings, start-up/shut-down schedules, one-off restarts | **Done** |

Mac OS X Server 10.4's reference manuals were the guide for what to bring back; keep your own copies in `Manuals/` (ignored by git, not redistributed).

## Editions

`Shared/Edition.swift` and `Config/Edition.xcconfig` say what a build includes. This repository is the full edition. `scripts/make-edition EDITION.json DESTINATION` makes a cut-down copy of the source, for example for an organisation that only approves some apps or doesn't want features that could clash with its network:

```json
{ "approved_apps": ["docmost"], "community_profiles": false, "features": [], "keep": ["README.md"] }
```

- **features** keeps any of `SIGN_IN` (Sign-in with Authelia), `TEST_ADDRESSES` (“Just on this Mac” addresses in `/etc/hosts`) and `DNS_SERVER` (AdGuard Home). Their code is fenced with `#if` compilation conditions, and the copy has it removed with `unifdef`, along with files that only held it.
- **approved_apps** limits the catalog (and the profiles and help topics copied); leave it out for every app. **community_profiles** turns Check for New Apps on or off.
- Help topics (`Help/*.md`) use the same `#if` lines, plus `ALL_APPS` and `COMMUNITY_APPS`, and front matter `requires:` (a feature) or `app:` (an app id).

Re-running it refreshes an existing copy, keeping its `.git`, the edition file and the `keep` files. Build and test the copy as usual; tests of apps it doesn't offer are skipped. To check this repository builds without the optional features: `xcodebuild … MACSERV_FEATURES=""`.

## Help and the website

The help topics are Markdown files in `Help/`, shown in the app (Help › MacServ Help) and published as the website's help pages: `scripts/export-site ../macoserve.github.io` copies them, with every feature, into the [site repository](https://github.com/MacOServe/macoserve.github.io)'s `_help` folder.

## Licence

MacServ is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, version 3 of the License or (at your option) any later version. It's distributed in the hope that it will be useful, but **without any warranty**; see [LICENSE](LICENSE) for details.

MacServ uses [Yams](https://github.com/jpsim/Yams) (MIT licence) to read YAML. The server software MacServ installs (Apache, PHP, MariaDB, lego, Apple's container tool and others) comes from Homebrew under each project's own licence.

