# MacServ

A Mac-native admin app that brings back much of macOS Server — web hosting, databases, file sharing and directory services — built on Homebrew-installed open-source servers.

- **Website and help:** [macoserve.github.io](https://macoserve.github.io/)
- **Apps:** built in, WordPress, MediaWiki, Nextcloud, Vaultwarden, Paperless-ngx, Docmost, Immich, Forgejo, SFTPGo, AdGuard Home and Jellyfin; from the community [app profiles](https://github.com/MacOServe/macserv-apps#apps) (which anyone can add to), Audiobookshelf, Baïkal, BentoPDF, An Otter Wiki, Beszel, Calibre-Web, Euro-Office Docs, FreshRSS, Kanboard, ONLYOFFICE Docs, OpenProject, qBittorrent, Termix and Uptime Kuma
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

1.0 is for early adopters and home networks. 1.1 aims at small businesses: signing in with your organisation's accounts, nothing from Homebrew running as root, a WireGuard VPN, off-site backups, calendars and contacts, export and import, and set-up wizards. 1.2 adds a companion app for iPhone, iPad and Mac. The details are in [ROADMAP.md](ROADMAP.md).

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

MacServ is licensed under the [Apache License, Version 2.0](LICENSE): you may use, change and redistribute it, including in commercial and closed-source products, provided you keep the copyright and licence notices (see [NOTICE](NOTICE)). It comes **without any warranty**. The name "MacServ" and its icons aren't covered by the licence.

Releases up to 1.0.0-beta.4 were published under the GNU General Public License version 3; anyone who has those copies may keep using them under that licence.

MacServ uses [Yams](https://github.com/jpsim/Yams) (MIT licence) to read YAML. The server software MacServ installs (Apache, PHP, MariaDB, lego, Apple's container tool and others) comes from Homebrew under each project's own licence.

