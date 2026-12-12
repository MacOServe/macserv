# Developing MacServ

Building, signing and releasing MacServ. For what it does, see the [README](README.md).
<!-- #if ALL_APPS -->
How it works inside is in [ARCHITECTURE.md](ARCHITECTURE.md), and what still needs checking by hand on a real Mac is in [TESTING.md](TESTING.md).
<!-- #endif -->

## Building

Requirements: macOS 15 or later, Xcode, [Homebrew](https://brew.sh) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
brew install xcodegen
xcodegen generate          # re-run after adding or removing files
open MacServ.xcodeproj
```

The `.xcodeproj` is generated from `project.yml` and isn't checked in.

MacServ uses one Swift package, [Yams](https://github.com/jpsim/Yams) (reading YAML), pinned in `project.yml` to the commit of one release. Xcode fetches it the first time you build (so that build needs the internet) and keeps it in the project's DerivedData folder. To fetch it from the command line, or before working offline:

```sh
xcodebuild -scheme MacServ -resolvePackageDependencies
```

If Xcode says **Missing package product 'Yams'** (usually after DerivedData was deleted while the project was open), use **File › Packages › Resolve Package Versions**, or close and reopen the project. **File › Packages › Reset Package Caches** is the last resort.

## Editions and tooling notes

- `scripts/make-edition edition.json <folder>` builds an edition (such as MacServ Mini) from this source. Run `xcodegen generate` in the edition's folder afterwards, or its project is gone. An edition can lay its own files over the copy with `"overlay"` (its app icon, for instance).
- Shared files change every edition: fix a view or a renderer here, then regenerate the editions.
- Checking another app's container from a terminal inside VS Code needs Full Disk Access for **Visual Studio Code**, not for Terminal, and a restart of VS Code afterwards. Without it, reads fail with "Operation not permitted", which looks like a code bug and isn't.
- Names ending in `.localhost` resolve to `::1` first. A server that listens only on `127.0.0.1` looks switched off in the browser, so listen on both (Apache and Caddy sites here do).

## Starting again from a clean Mac

To test MacServ as a new user would see it, `scripts/reset-this-mac.sh` puts a development Mac back to before MacServ:

```sh
sudo sh scripts/reset-this-mac.sh
```

Quit MacServ first. It lists what it's about to delete and asks before doing anything. It removes:
- MacServ's launchd jobs and helper;
- its folders, including MariaDB's and PostgreSQL's databases;
- its hidden accounts and test addresses;
- the containers and volumes it made, and apps' login items;
- your MacServ settings and Xcode's build folders for MacServ (so the next build fetches Yams again).

If MacServ.app is installed it offers to remove that too. It keeps Homebrew and its packages, website folders, file shares, sharing-only accounts and groups. It's for development Macs; on a Mac you use, the app's **Settings › Helper › Remove MacServ from This Mac** removes MacServ more carefully.

## Signing

Signing settings come from `Config/Base.xcconfig`. Without anything else the build is ad-hoc signed ("Sign to Run Locally"), which has two drawbacks:
- the helper can't check who signed the app, so it only accepts the exact build it came with (the app's code hash, read when the helper starts), as anyone can ad-hoc sign a program with MacServ's identifier;
- macOS withdraws the helper's approval every time the helper is rebuilt, so it needs a **Repair Helper** each time.

To sign with your own team, create `Config/Signing.local.xcconfig`. It's ignored by git, so your Team ID stays out of the repository:

```
DEVELOPMENT_TEAM = ABCDE12345
CODE_SIGN_IDENTITY = Apple Development
```

A free Apple ID "Personal Team" (Xcode › Settings › Accounts) is enough for development. The app and helper then pin each other to that team, and the approval survives rebuilds. Distributing to other Macs needs a paid Developer Program membership for a Developer ID certificate and notarisation (the release script drives both, see Making a release).

If Xcode reports the certificate as invalid ("0 valid identities"), the Mac is probably missing Apple's current intermediate certificate, [Apple WWDR G3](https://www.apple.com/certificateauthority/). Download it and double-click it to add it to the login keychain.

## Making a release

Set `MARKETING_VERSION` in `project.yml` first (a beta is `1.2.0-beta.1`).
<!-- #if ALL_APPS -->
Note each change under **Unreleased** in [CHANGELOG.md](CHANGELOG.md) as you go. For a release, rename that heading to the version and date (`## 1.2.0-beta.1 (2026-12-24)`): `make-release.sh` then writes the release notes (`build/MacServ-<version>-notes.md`: installing, what's new, and the disk image's SHA-256) and prints the `gh release create` command.
Publish the release on GitHub with the tag `v` plus that version, marked as a pre-release for a beta: MacServ's update check compares that tag with its own version.
<!-- #endif -->

`scripts/make-release.sh` builds a Release copy and puts it on a disk image (`build/MacServ-<version>.dmg`) with a shortcut to Applications. A drag-to-install disk image suits MacServ better than a `.pkg`: the helper is registered by the app itself (SMAppService) the first time it runs, so an installer would add an administrator password prompt and nothing else.

Releases are signed with a Developer ID and notarised (a build for other people's Macs needs both): `DEVELOPER_ID_TEAM=<team id> NOTARY_PROFILE=<notarytool profile> scripts/make-release.sh`. Both come from your environment; nothing secret is stored in the repository.

<!-- #if ALL_APPS -->
After publishing a release on GitHub, update the Homebrew cask: the steps are in the [tap's README](https://github.com/MacOServe/homebrew-tap#releasing-a-new-version).
<!-- #endif -->

## Signing and notarising a release (one-time setup)

A public release needs a paid Apple Developer Program membership.

1. **Developer ID Application certificate.** In Xcode › Settings › Accounts › Manage Certificates choose **+ › Developer ID Application** (only the Account Holder can). If that isn't available, create the certificate on developer.apple.com from a certificate signing request made on this Mac, then import the downloaded `.cer` together with the request's private key into your login keychain. `security find-identity -v -p codesigning` should list "Developer ID Application: …". Back up the key (Keychain Access › Export as `.p12`): it exists only on the Mac that made the request.
2. **Notary profile.** Make an app-specific password at account.apple.com, then store it once: `xcrun notarytool store-credentials macserv-notary --apple-id <Apple ID> --team-id <team id>`. Use the profile name as `NOTARY_PROFILE`.
3. `DEVELOPER_ID_TEAM=<team id> NOTARY_PROFILE=macserv-notary scripts/make-release.sh` builds, signs, notarises and staples the disk image. Check it with `xcrun stapler validate` and `spctl -a -t open --context context:primary-signature -vv build/MacServ-<version>.dmg`, which should say "Notarized Developer ID".

The script builds for Apple silicon only (`ARCHS: arm64` in `project.yml`) and passes `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO` for Developer ID builds: without it Xcode adds the `get-task-allow` debugging entitlement, and notarisation rejects the app. If a submission is rejected, `xcrun notarytool log <submission id> --keychain-profile macserv-notary` says why.
