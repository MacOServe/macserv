# Changes

What's new in each version of MacServ. Add to **Unreleased** as you go; when making a release, rename it to the version (as in `project.yml`) and the date. `scripts/make-release.sh` turns that section into the release's notes.

## Unreleased

- **Web dashboard.** An optional page of tiles for your apps and websites, with the server's status: uptime, load, memory, disk, services, alerts and updates waiting. Open it from any device on your local network. Turn it on in **Settings › Dashboard**.
- **Websites can be limited to the local network.** **Web › Sites › Options › Only this Mac and the local network** turns away visitors from the internet, even if your router passes them on.
- **Remove MacServ from This Mac.** **Settings › Helper** can now undo everything MacServ set up (services, databases, containers, hidden accounts, test addresses and settings) before you delete the app. Your website folders, shares and Homebrew are kept. A new help topic covers removing MacServ and moving to another Mac.
- **Apps can use folders you already have.** An app can offer to use an existing folder, such as your Calibre library or a downloads folder, read-only where that's all it needs. Some apps show their first password after installing.
- **New community apps:** Audiobookshelf, BentoPDF, An Otter Wiki, Beszel, Calibre-Web, Euro-Office Docs, FreshRSS, Kanboard, qBittorrent and Termix.
- **Uptime Kuma, OpenProject and ONLYOFFICE Docs are now community apps**, from **Check for New Apps**. Apps already installed carry on as they are.
- **App profiles have versions.** When the community repository has a newer version of an app MacServ comes with, MacServ uses it (marked **Updated**), so fixes arrive without a new MacServ.
- **Fixed:** upgrading Go or Caddy failed and rolled back on a Mac where Sign-in wasn't set up.
- **Fixed:** a password-protected area on the default website covering the whole site asked for a password on every other website too.
- **Fixed:** Overview's Power card said "Can sleep" until Power had been opened, even with Prevent sleep on.

## 0.9.0-beta.5 (2026-12-07)

- **The web server now starts on a fresh Mac.** Starting Web failed with "Cannot access directory '/Library/Logs/MacServ/' for main error log" until some other service had been set up, because nothing had made that folder yet. MacServ's helper now makes it when it starts.
- Help: a new step in **When something goes wrong** for a helper that stays off after an update.

## 0.9.0-beta.4 (2026-12-07)

- **Signed with a Developer ID and notarised by Apple.** MacServ now opens like any other app: no "can't check it" warning and no **Open Anyway** step.
- Help, README and website updated to match.

## 0.9.0-beta.3 (2026-12-07)

- **Containers recover after a power cut.** An unclean shutdown can leave a container network's saved settings half written, and then the container services won't start at all. MacServ now sets that network aside and starts them again, and Activity says which network it was.
- **Import docker-compose.yml… says more about what it leaves out.** Settings an app profile has no place for (such as `command`, `entrypoint`, `user`, `extra_hosts` and `privileged`) are now listed, with what leaving each out means for the app.
- Help and README updates.

## 0.9.0-beta.2 (2026-12-04)

- MacServ checks for new versions of itself.
- Install with Homebrew, from the MacOServe tap.
- Help and README updates.

## 0.9.0-beta.1 (2026-12-04)

The first public beta: websites with Apache, HTTPS, PHP, MariaDB, PostgreSQL and Valkey, apps (built in and from app profiles), Sign-in, containers, file sharing, and This Mac's backups, tasks, power, built-in services, system information and monitoring.
