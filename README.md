# MacServ

A Mac-native admin app that brings back much of macOS Server — web hosting, databases, file sharing and directory services — built on Homebrew-installed open-source servers.

- **Website and help:** [macoserve.github.io](https://macoserve.github.io/)
- **Apps:** built in, WordPress, MediaWiki, Nextcloud, Vaultwarden, Paperless-ngx, Docmost, Immich, Forgejo, SFTPGo, AdGuard Home and Jellyfin; from the community [app profiles](https://github.com/MacOServe/macserv-apps#apps) (which anyone can add to), Audiobookshelf, BentoPDF, An Otter Wiki, Beszel, Calibre-Web, Euro-Office Docs, FreshRSS, Kanboard, ONLYOFFICE Docs, OpenProject, qBittorrent, Termix and Uptime Kuma
- **Web dashboard:** optional tiles for your apps and websites, with the server's status, for any device on your local network
- **Download:** [Releases](https://github.com/MacOServe/macserv/releases) (public beta), or install with [Homebrew](#with-homebrew)

<img src="Help/images/overview.png" alt="MacServ's Overview: services, alerts and this Mac at a glance" width="820">

## Installing

1. Download `MacServ-<version>.dmg` from [Releases](https://github.com/MacOServe/macserv/releases), open it, and drag **MacServ** to **Applications**. (If MacServ is opened from anywhere else, it offers to move itself there, because its helper's approval is tied to where it is.)
2. Open MacServ. Its setup assistant installs Homebrew's command line tools if needed, and asks you to allow MacServ's helper in **System Settings › General › Login Items & Extensions**.
3. Choose **Help › MacServ Help** for common tasks: hosting a website, HTTPS, databases, sharing folders, Time Machine, containers, scheduled tasks, keeping the server running, and reaching it from the internet.

MacServ is signed with a Developer ID and notarised by Apple, so it opens like any other app. Then allow its helper as below.

### With Homebrew

If you already have [Homebrew](https://brew.sh), you can install MacServ from the [MacOServe tap](https://github.com/MacOServe/homebrew-tap) instead of downloading it:

```sh
brew tap macoserve/tap
brew trust macoserve/tap
brew install --cask macserv
```

Homebrew asks you to trust a tap before it installs anything from it that isn't Homebrew's own. Then open MacServ from Applications and carry on from step 2 above. Later versions arrive with `brew upgrade --cask macserv`. `brew uninstall --cask macserv` removes the app and its helper but leaves your websites, databases and apps alone; add `--zap` to remove MacServ's own settings, caches and logs too. To undo everything MacServ set up (services, databases, containers, hidden accounts), use **Settings › Helper › Remove MacServ from This Mac…** first.

Requires an Apple silicon Mac with macOS 15 or later (containers need macOS 26). Server software comes from [Homebrew](https://brew.sh), and MacServ installs and updates it.

## Building and releasing

To build MacServ from source, sign it, or make a release, see [DEVELOPING.md](DEVELOPING.md). What's changed in each version is in [CHANGELOG.md](CHANGELOG.md).

## How it fits together

How the app, its privileged helper and each service work inside is in [ARCHITECTURE.md](ARCHITECTURE.md).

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
| 8 | File sharing and users: **8a** File Sharing with macOS's SMB server (shares, access, Time Machine); **8b** users and groups (sharing-only accounts, SMB passwords); **8c** Samba domain services | 8a and 8b **done**; 8c after 1.0 |
| 9+ | DNS, DHCP, mail, CalDAV, VPN (WireGuard), firewall (pf), and more | After 1.0 (DNS for the local network: AdGuard Home, as an app) |
| 7b | Containers on their own local-network address, via an IP alias on the Mac's interface plus root port forwarding (Apache for web, a forwarder for other ports); `docker-compose.yml` import; socktainer (Docker-compatible API) | Compose import **done**; the rest after 1.0 |
| Apps | One-click set-ups built on the stages above, some native (with PHP and MariaDB) and some in containers behind a proxied website (the list is at the top) | **Done** |
| — | Built-in Services (Content Caching, Remote Login, Screen Sharing, Printer Sharing) and Scheduled Tasks | **Done** |
| — | Apps: catalog, native WordPress installer; per-website PHP accounts | **Done** |
| — | Backups (This Mac): rsync copies and .tar.gz archives on a schedule; Time Machine status; System Information; firewall state | **Done** |
| — | Power (This Mac): prevent sleep, energy settings, start-up/shut-down schedules, one-off restarts | **Done** |
| — | Web dashboard: tiles for the apps and websites, and the server's status, on the local network | **Done** |

**1.0** is everything marked done above. Anything marked after 1.0 is a possibility for later releases, not a promise.

Mac OS X Server 10.4's reference manuals were the guide for what to bring back; keep your own copies in `Manuals/` (ignored by git, not redistributed).

## Editions

`Shared/Edition.swift` and `Config/Edition.xcconfig` say what a build includes. This repository is the full edition. `scripts/make-edition EDITION.json DESTINATION` makes a cut-down copy of the source, for example for an organisation that only approves some apps or doesn't want features that could clash with its network:

```json
{ "approved_apps": ["docmost"], "community_profiles": false, "features": [], "keep": ["README.md"] }
```

- **features** keeps any of `SIGN_IN` (Sign-in with Authelia), `TEST_ADDRESSES` (“Just on this Mac” addresses in `/etc/hosts`), `DNS_SERVER` (AdGuard Home) and `DASHBOARD` (the web dashboard). Their code is fenced with `#if` compilation conditions, and the copy has it removed with `unifdef`, along with files that only held it.
- **approved_apps** limits the catalog (and the profiles and help topics copied); leave it out for every app. **community_profiles** turns Check for New Apps on or off.
- Help topics (`Help/*.md`) use the same `#if` lines, plus `ALL_APPS` and `COMMUNITY_APPS`, and front matter `requires:` (a feature) or `app:` (an app id).

Re-running it refreshes an existing copy, keeping its `.git`, the edition file and the `keep` files. Build and test the copy as usual; tests of apps it doesn't offer are skipped. To check this repository builds without the optional features: `xcodebuild … MACSERV_FEATURES=""`.

## Help and the website

The help topics are Markdown files in `Help/`, shown in the app (Help › MacServ Help) and published as the website's help pages: `scripts/export-site ../macoserve.github.io` copies them, with every feature, into the [site repository](https://github.com/MacOServe/macoserve.github.io)'s `_help` folder.

## Licence

MacServ is free software: you can redistribute it and/or modify it under the terms of the GNU General Public License as published by the Free Software Foundation, version 3 of the License or (at your option) any later version. It's distributed in the hope that it will be useful, but **without any warranty**; see [LICENSE](LICENSE) for details.

MacServ uses [Yams](https://github.com/jpsim/Yams) (MIT licence) to read YAML. The server software MacServ installs (Apache, PHP, MariaDB, lego, Apple's container tool and others) comes from Homebrew under each project's own licence.

