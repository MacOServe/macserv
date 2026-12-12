# Changes

What's new in each version of MacServ. Add to **Unreleased** as you go; when making a release, rename it to the version (as in `project.yml`) and the date. `scripts/make-release.sh` turns that section into the release's notes.

## Unreleased

## 1.0.0-beta.4 (2026-12-12)

- **Websites can allow other sites to read them (CORS) and control browser caching.** In **Web › Sites › Options**: CORS suits an API that pages on other addresses call, and **Never cache** stops browsers keeping old copies while you work on a site.
- **Back Up Folder.** Right-click a website in **Web › Sites** to save a zip of its web folder.
- **Framework menu for app websites.** A website that serves an app (proxy) has a **Framework** menu that fills in the usual port for Vite, Rails, Django, Flask and others; ones already running are marked.
- **Fixed:** a website set to **This Mac only** (address 127.0.0.1) didn't answer for names ending in `.localhost` in the browser, which tries IPv6 first. It now listens on `::1` too.
- **Opens without a window at login.** When macOS opens MacServ at login it stays in the menu bar.
- **Tidier sidebar and tabs.** System Information is under Maintenance; Valkey is called **Caching**; a service's **Graphs** tab sits next to **Logs**; logs open scrolled to the left edge.

## 1.0.0-beta.3 (2026-12-11)

- **Security: websites with their own PHP account are now kept apart from the shared PHP.** PHP on a website using the shared PHP could read the files of a website whose PHP runs as its own account (such as WordPress's database password), and run PHP as that account through its PHP-FPM socket, because both were open to `_www`, which the shared PHP runs as. Now only Apache can read those folders and use those sockets. MacServ updates existing websites by itself when it first opens; it hands each such folder to its account again, as when the website was set up.

## 1.0.0-beta.2 (2026-12-10)

- **Fixed:** the web dashboard's address didn't work on a Mac whose Bonjour name differs from its computer name, such as `Nathans-Mac-Air-M5-2` when another device already has `Nathans-Mac-Air-M5`: nothing answered for the suggested `.local` address, so browsers just waited. MacServ now suggests this Mac's real Bonjour name (System Settings › General › Sharing › Local hostname), and Settings › Dashboard warns when a `.local` address doesn't match it, with a button to use the right one. If you saw this, open Settings › Dashboard, click **Use…** and then **Save**.

## 1.0.0-beta.1 (2026-12-10)

- **Web dashboard.** An optional page of tiles for your apps and websites, with the server's status: uptime, load, memory, disk, services, alerts and updates waiting. Open it from any device on your local network. Turn it on in **Settings › Dashboard**.
- **Websites can be limited to the local network.** **Web › Sites › Options › Only this Mac and the local network** turns away visitors from the internet, even if your router passes them on.
- **Remove MacServ from This Mac.** **Settings › Helper** can now undo everything MacServ set up (services, databases, containers, hidden accounts, test addresses and settings) before you delete the app. Your website folders, shares and Homebrew are kept. A new help topic covers removing MacServ and moving to another Mac.
- **Apps can use folders you already have.** An app can offer to use an existing folder, such as your Calibre library or a downloads folder, read-only where that's all it needs. Some apps show their first password after installing.
- **New community apps:** Audiobookshelf, BentoPDF, An Otter Wiki, Beszel, Calibre-Web, Euro-Office Docs, FreshRSS, Kanboard, qBittorrent and Termix.
- **Uptime Kuma, OpenProject and ONLYOFFICE Docs are now community apps**, from **Check for New Apps**. Apps already installed carry on as they are.
- **App profiles have versions.** When the community repository has a newer version of an app MacServ comes with, MacServ uses it (marked **Updated**), so fixes arrive without a new MacServ.
- **Sign-in can send email.** Enter a mail server in **Sign-in › Email** and Authelia emails the codes people need to set up a one-time code or passkey, instead of you reading them out from **Codes**. **Send Test Email** checks the settings.
- **Fixed:** Sign-in wouldn't start before at least one website needed sign-in (Authelia rejected the configuration).
- **Security: less runs as root.** Database backups, restores and setup, and Let's Encrypt's lego, now run as an ordinary account (yours, the database's or a hidden one for lego) rather than root. Apache and PHP-FPM still start as root; see ARCHITECTURE.md's known caveat.
- **Security: a stricter helper.** The helper now works on files through open folders, never following links, so another account can't redirect what it writes, deletes or gives access to. It only gives files to MacServ's service accounts, refuses group-writable files, never reads private keys back, and limits what launchd jobs it installs may be given: no privileged groups, and root jobs only get harmless environment variables. A release build only trusts other release builds.
- **Security:** database backups only use database names MacServ itself makes (letters, numbers and _). Backups run as root and name files after the databases, so a database account that had been taken over could otherwise have steered where root wrote.
- **Fixed:** **Erase Data** on an app's container moved folders you'd chosen for the app to the Trash. Folders you choose, and ones an app may only read, are now always left alone.
- **Fixed:** the dashboard turned itself off if Web's settings couldn't be read, and a failed Turn On or Turn Off could leave its status job running.
- **Fixed:** Remove MacServ from This Mac deleted MacServ's database backups. It now keeps them, and says which macOS settings it leaves as they are.
- **Fixed:** checking for new app profiles could delete the ones you had if the download held none MacServ could read.
- **Fixed:** scheduled PostgreSQL backups connected as a role called `root`, which didn't exist, so they failed.
- **Fixed:** turning the dashboard off failed with "Operation was denied because the current credentials do not have the appropriate privileges". macOS doesn't let MacServ delete accounts without Full Disk Access, so the dashboard now keeps its hidden account, and MacServ says what's needed when it can't delete one.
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
