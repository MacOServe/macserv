# Roadmap

Where MacServ is going. Nothing after 1.0 is a promise: these are plans and ideas, and they change as people use it. To suggest something, open an issue.

## 1.0: for early adopters and home networks

1.0 is everything below. It suits a home or a small team on one network, run by someone comfortable with a Mac.

| Stage | Scope |
|---|---|
| 0 | Foundations: app shell, privileged helper, Homebrew manager, service framework |
| 1 | Apache: Homebrew `httpd`, taking over from the built-in Apache, general settings, modules, logs, first-run setup assistant |
| 2 | Websites: virtual hosts, aliases and redirects, realms and web users, WebDAV, per-site logs, "local network only" |
| 3 | PHP: several versions through PHP-FPM, a version per website, `php.ini` settings, extensions, each website's PHP as its own account |
| 4 | HTTPS: self-signed certificates, certificate requests, Let's Encrypt with automatic renewal |
| 5 | Monitoring and updates: live status and graphs, alerts, safe upgrades with rollback, prevent sleep |
| 6 | Databases: MariaDB and PostgreSQL (databases, users, backups), Valkey |
| 7 | Containers and proxying: Apple's `container` tool for Linux containers, private and NAT networks, websites for containers and other local apps, caching, `docker-compose.yml` import |
| 8 | File sharing and users: SMB shares, access and Time Machine; sharing-only accounts and groups |
| — | Apps: one-click set-ups, native (WordPress, MediaWiki, Nextcloud…) and in containers, plus community app profiles |
| — | Sign-in (Authelia) in front of apps, with one-time codes, passkeys and email |
| — | This Mac: Built-in Services, Scheduled Tasks, Backups, Power, System Information |
| — | Web dashboard on the local network; removing MacServ from a Mac |

## 1.1: for small businesses

The aim of 1.1 is a server a small office can rely on, run by someone who isn't a server specialist.

**Accounts and security**

- **Use your organisation's accounts.** Sign-in checks passwords against Active Directory or another LDAP directory (Authelia's LDAP backend), so people use the accounts they already have, with groups from the directory deciding who may use what. Sign-in also becomes an OpenID Connect provider, so apps that support it (Nextcloud, Forgejo, Immich, Paperless-ngx, Docmost, Outline and others) log people in through Sign-in rather than keeping passwords of their own. SAML: Authelia doesn't do SAML, and most apps MacServ offers speak OpenID Connect; where an organisation already has a SAML identity provider (Entra ID, AD FS, Okta), apps can usually use it directly. Revisit if people need MacServ itself to be a SAML provider.
- **Nothing from Homebrew runs as root** (done on the 1.1 branch; Apache still needs root to listen on one address on ports below 1024). Apache runs as `_www` (macOS lets any account listen on ports 80 and 443 when listening on every address), and PHP-FPM runs one pool per account, as that account. The helper itself stays root, because creating accounts, installing launchd jobs and changing system settings need it; it only ever runs macOS's own tools.
- **The shared PHP gets an account of its own** (later). Websites without their own PHP account share a PHP-FPM that runs as `_www`, the same user as Apache. Since 1.0.0 beta 3 it can't reach websites that have their own PHP account (their folders and sockets are open to Apache's group, which it doesn't have), but it can still interfere with Apache itself, for example by writing to Apache's cache or stopping its processes. The complete fix is to give the shared PHP an account of its own, which changes file permissions for every website using the shared PHP (uploads, WebDAV folders and anything else PHP writes), so it needs an upgrade path of its own.

**New services**

- **Remote access with WireGuard.** A VPN set up for you, with a QR code or file for each person's phone or laptop, so people reach the server's apps away from the office without opening them to the internet. Only one port to forward on the router, which MacServ explains (and checks from outside where it can).
- **Off-site backups.** Encrypted, scheduled backups of databases, app data and chosen folders to cloud storage (Backblaze B2, S3, OneDrive, another Mac), with restore tests. [Kopia](https://kopia.io) is the likely choice: encryption, deduplication and many destinations, a desktop app and web interface that suit people who'd rather see their snapshots than type commands, and a command line MacServ can set up. restic is the leaner alternative; Duplicati was considered, but it brings its own scheduler and passwords to manage beside MacServ's, and has a history of local-database problems.
  - **Not as root.** Reading other people's files usually means root, but Kopia comes from Homebrew, which your own account can change. Instead it runs as a hidden backup account, and MacServ gives that account read access (inherited access entries, as for shares) to each folder chosen for backing up. On a home server that only backs up your own files, it can simply run as you.
  - **macOS's privacy protection** still applies: Desktop, Documents, Downloads, iCloud Drive and the Photos library need Full Disk Access for Kopia, even as root, so MacServ explains how to give it. A check before each backup lists files the backup account can't read (some tools copy files with permissions that drop inherited entries), rather than skipping them quietly.
  - **Databases and containers:** MacServ's database backups, and container volumes (archived as **Settings › Move** does, which also covers apps such as Baïkal that keep their data in volumes), go into a folder the backup account can read. The repository password is in a file only that account can read.
- **Calendars and contacts.** Done as a community app: [Baïkal](https://sabre.io/baikal/), a CalDAV and CardDAV server with a web page for accounts, that Calendar and Contacts on Macs, iPhones and iPads set up from an address. Still to do: back up its data (it lives in container volumes, which folder backups don't reach) and accounts from Sign-in or the directory.
- **Alerts by email** (done on the 1.1 branch). **Settings › Email** holds one mail server for MacServ's alerts and Sign-in's messages. Still to do: an email when an alert clears, and a daily summary.

**Easier to run**

- **Quick set-up wizards** (done on the 1.1 branch, except remote access) for the common jobs, each a few questions then done: a home server (websites, HTTPS, dashboard), an office file server (shares, people, Time Machine), family photos (Immich), a website with WordPress, a team wiki or documents (Docmost, MediaWiki), passwords (Vaultwarden), and backups. Remote access (WireGuard) waits for a WireGuard app.
- **Next steps stay in view** (done on the 1.1 branch). An app's next steps (such as finishing its own installer) stay beside it in **Apps**, with a reminder in Overview, until you mark them done. The first-run assistant points to keeping the server running.
- **Ready after a restart** (done on the 1.1 branch). Apple's container services only run while someone is logged in, so container apps need automatic login. MacServ checks how the Mac is set up (automatic login, opening at login, power after a power cut, FileVault, which turns automatic login off) and helps put it right, explaining the trade-offs, and says on Overview when container apps won't come back by themselves.
- **Export and import** (done on the 1.1 branch; certificates are requested again rather than copied, so their private keys never leave the Mac). Save MacServ's settings, websites, certificates, databases and app data to one file, and bring them into MacServ on another Mac: for moving to a new Mac, or recovering after losing one.
- **Docker-compatible API** (done on the 1.1 branch). [socktainer](https://github.com/socktainer/socktainer) (in Homebrew) puts Docker's API in front of Apple's `container`. A switch in **Containers** runs it, so the `docker` command and `docker compose` work on the server, and so do tools that run on the Mac and expect Docker, such as VS Code Dev Containers and Testcontainers. socktainer only covers part of Docker's API, so each tool needs trying, and like `container` it only runs while you're logged in.
- **Portainer: on hold.** It has no macOS build, and Apple's `container` can't pass the Mac's socket into a container, so it would need a TLS bridge on the container network plus a way for profiles to give an app arguments. Anyone signed in to Portainer as its administrator would also get your container powers, including reading your files through mounts. Not worth it for now; the same applies to Dozzle and other tools that watch the Docker socket from inside a container.
- **App updates bring a newer profile** (done on the 1.1 branch). Today **Update** pulls a newer image for an installed app, but changes in a newer profile (an image tag, settings, extra steps) only reach new installs. Update would show what changes, then recreate the container with the new profile, keeping its data.
- **Smaller things left from 1.0:** done on the 1.1 branch: dashboard checks that follow HTTPS and websites bound to one address; help granting Full Disk Access where macOS needs it to delete accounts; an option for the remover to put back macOS's own Apache and Power settings. Let's Encrypt wildcard certificates through DNS providers are done too.

## 1.2: a companion app

An app for iPhone, iPad and Mac that shows one or more MacServ servers' status, alerts and apps (the dashboard's data, on the local network or through the VPN), with simple actions later. It needs no root and installs nothing, so unlike MacServ it can be in the App Store.

MacServ itself won't be in the Mac App Store: the [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/) require apps to be sandboxed, and don't allow root privileges, code installed in shared places or downloaded to add features, or services left running after the app quits (2.4.5, 2.5.2), and those are what a server needs. It stays signed with a Developer ID, notarised, and installed from the website or Homebrew.

## Later

Possibilities after that, roughly in order of how often they're asked for:

- **DNS and DHCP** for the office network (AdGuard Home already does DNS, and can do DHCP), and local names for the server's apps without editing every computer.
- **Containers on their own local-network address** (needs Apple's restricted `com.apple.vm.networking` entitlement for bridged networking, or an address alias on the Mac with forwarding).
- **Firewall rules** (pf), beyond macOS's application firewall.
- **Older PHP versions** (the `shivammathur/php` tap) for older websites.
- **More apps:** Outline, Mattermost, Ghost; and, when they fit, CryptPad, Mastodon, RustDesk, Home Assistant and Syncthing.
- **Managing it from elsewhere:** admin actions in the dashboard or the companion app, or MacServ managing another Mac's MacServ.
- **Samba domain services** and **mail**: big, specialist jobs. Hosted mail and an existing directory are usually the better choice for a small office, so these are last.

## What a small business might still miss

Compared with a typical small-business server, even after 1.1:

- **Containers run only while someone is logged in.** Apple's container services are per-user. 1.1 helps set up automatic login, but with FileVault on (which turns automatic login off) container apps wait for someone to log in after a restart. Native services (Web, PHP, databases, Sign-in) don't have this limit.
- **No device management.** Mac OS X Server's Profile Manager has no equivalent here; use an MDM service.
- **No high availability.** One Mac is one server: a spare Mac and good backups are the plan, not failover.
- **No UPS integration** beyond what macOS does itself (shutting down on low battery); MacServ doesn't yet show the UPS's state or warn people.
- **Single administrator.** Anyone who can use MacServ on the Mac can change everything; there are no roles or audit log.
