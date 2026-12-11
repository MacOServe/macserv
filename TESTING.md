# Testing checklist

Things that need checking by hand, on a real Mac, before they count as done. Automated tests
(`xcodebuild … test`) cover the logic; these cover what only a real install shows: macOS
permissions, containers, browsers and other devices.

Tick an item when it's checked (`[x]`), add the date and anything you noticed, and move it to
**Done** at the bottom. Add new items to the top of **To test** as features land.

For "on a fresh Mac" items, `sudo sh scripts/reset-this-mac.sh` resets a development Mac (see DEVELOPING.md).

## To test

### Websites' own PHP kept from the shared PHP (MacServ 1.0.0 beta 3, added 2026-12-11)

- [ ] Upgrade from beta 2 with a website on its own PHP account (such as WordPress) and one on the shared PHP: when MacServ opens, Activity says it's letting only Apache read the first website's folder; both websites still work, including images, uploads and plugin updates.
- [ ] `ls -le` on that website's folder: the entry is for the `_ms…` Apache group, and no `user:_www` entry is left (on the folder and on files inside).
- [ ] `ls -l "/Library/Application Support/MacServ/php/php/"`: the website's socket belongs to its account and the Apache group, mode `srw-rw----`; the shared `fpm.sock` is `_www`'s.
- [ ] A PHP page on the shared-PHP website can't read a file in the other website's folder (`file_get_contents` fails), and can't connect to its socket (`stream_socket_client("unix://…sock")` is refused).
- [ ] `ps -axo user,group,command | grep httpd`: the workers run as `_www` with the `_ms…` group.
- [ ] A new website with its own PHP account works from scratch on a Mac that never had the Apache group.

### Apache without root (branch 1.1, added 2026-12-11)

- [ ] Upgrade from a 1.0 install with Apache running, HTTPS websites (one Let's Encrypt, one self-signed or imported) and a PHP website: when 1.1 opens, Activity says Apache was started again as `_www`; `ps -axo user,command | grep httpd` shows no root httpd; every website, HTTPS and PHP still work.
- [ ] `ls -l "/Library/Application Support/MacServ/certificates/"*/key.pem`: each key used by a website is `root` with the `_ms…` Apache group, mode 640 (keys of certificates no website uses stay 600).
- [ ] As a website's own PHP account and as the shared PHP (a PHP page that tries `file_get_contents` on a `key.pem`): it can't read it.
- [ ] Let's Encrypt **Renew Now** (forced, or a new certificate): the new `key.pem` is 640 with the Apache group, and Apache picks it up.
- [ ] `/Library/Logs/MacServ/apache-*.log` belong to `_www` (group admin); add a website with logging on and its log appears and fills.
- [ ] Give a website a specific address on port 80: General shows the orange note, Save restarts Apache as root (Activity says why), and it serves on that address. Change it back to every address: Apache runs as `_www` again.
- [ ] Graceful restart still works (Save with Apache running: no dropped requests, `ps` shows the same main process).
- [ ] WebDAV, the server cache, realms with web users, proxy websites (apps), sign-in and the dashboard all still work.

### PHP without root (branch 1.1, added 2026-12-11)

- [ ] Upgrade from a 1.0 install with PHP running, a website using the shared PHP and one with its own PHP account: when 1.1 opens, Activity says the PHP-FPM jobs were started again; `ps -axo user,command | grep php-fpm` shows no root php-fpm, one master as `_www` and one as the website's account; both websites run PHP.
- [ ] Web › PHP › Logs shows each PHP-FPM's log, and a PHP warning (such as `trigger_error`) appears there.
- [ ] Add a website with its own PHP account: its job (`com.macserv.service.<version>-ms…-fpm`) appears and its PHP works. Remove the website: the job goes.
- [ ] Add and remove a PHP version: its jobs come and go. Stop and Start PHP: all of them stop and start.
- [ ] WordPress (its own account) can upload media and update plugins.
- [ ] `ls -l "/Library/Application Support/MacServ/php/php/"`: `_www`'s folder belongs to `_www` (group `_www`) and each `_ms…` folder to its account with the `_ms…` Apache group, mode 0750; the sockets inside are mode 0660. The shared PHP can't connect to a website's socket.

### Move to another Mac (branch 1.1, added 2026-12-11)

Needs two Macs (or a spare user account and a fresh Mac/VM for the import side), with MacServ set up on both.

- [ ] Export from a Mac with a static website, WordPress, a container app with PostgreSQL (such as Docmost), MariaDB, a backup job, a share and a file-sharing account: the file appears, Activity lists what's left out, the container app was stopped and started again, and no copy is left in the temporary folder.
- [ ] Open the export with a wrong passphrase: it says so. Change one byte of the file: it says it was changed.
- [ ] Import on a fresh MacServ: the summary lists the services, databases, folders, volumes and notes; **Import and Open Again** reopens MacServ and Finish Import appears.
- [ ] Make the file-sharing account again, then Finish Import: services install and start, the databases come back (WordPress logs in with its MariaDB user), the static site and WordPress serve over HTTP, the container app starts with its data, the backup job and other tasks are scheduled, and the share is back with the account's access.
- [ ] Get a certificate for a website and turn HTTPS on: it works.
- [ ] Run Finish Import again: every step is skipped. **End Import** removes `~/Library/Application Support/MacServ/Import`.
- [ ] Try to import into a MacServ that has a website: it refuses.
- [ ] A website that runs PHP as its own account: check uploads still work after the import (its files belong to you after unpacking).

### Quick Set-up (branch 1.1, added 2026-12-11)

- [ ] Home server with a real address whose port 80 reaches the Mac: Web is installed if needed, the certificate arrives, the website shows its first page over HTTPS, and the dashboard turns on. Run it again: every step says it was skipped.
- [ ] Home server with HTTPS off: an http website, no certificate step.
- [ ] Office file server with two people and a Time Machine folder on another disk: both accounts can connect from another Mac (Finder › Go › Connect to Server), read and write the share, and Time Machine on that Mac offers the Time Machine share.
- [ ] Family photos, passwords and team documents (Docmost and MediaWiki): each installs with its certificate; Apps shows the next steps.
- [ ] WordPress website: Web, PHP and MariaDB are turned on and started if they weren't, and WordPress installs.
- [ ] Backups to a disk in /Volumes: the job appears in Backups with the suggested folders; Run Now copies them, including MariaDB's backups folder.
- [ ] Make a step fail (an address that doesn't reach the Mac): the wizard stops there with the reason, Activity says the same, and Try Again carries on after fixing it.
- [ ] In a build without apps (`MACSERV_FEATURES=""`), wizards whose apps aren't there are hidden.

### App updates bring a newer profile (branch 1.1, added 2026-12-10)

- [ ] Install a container app from a profile in `~/Library/Application Support/MacServ/Profiles` (a copy of a small one, such as Uptime Kuma), then raise its `version` and change its image tag, a plain setting and its memory. Check for New Apps or relaunch: Apps shows **Newer profile**, and Manage › Update… lists the image, the setting by name and the memory, with no values.
- [ ] Update it: the container keeps its name, port and data, the app still signs in, and **Newer profile** goes away. Raise the memory in Containers first and check it's kept.
- [ ] An app with PostgreSQL (such as Docmost): add a setting that uses `{{postgres.password}}` under a new name; Update says the database gets a new password, and the app still works afterwards.
- [ ] Change a setting so a secret is built into it differently (such as `base64:{{secret.x}}`): Update says it can't apply the profile, updates only the image, and Activity explains.

### Docker-compatible API (branch 1.1, added 2026-12-10)

- [ ] Containers › Settings: turn on Docker-compatible API: socktainer installs if needed, Status says Answering.
- [ ] Install docker and docker compose (if offered), then `docker context use socktainer`; `docker run --rm alpine echo hi` prints hi; `docker compose up -d` with a small compose file works, and the containers show in `container list`.
- [ ] Log out and in: it's answering again without opening MacServ.
- [ ] MacServ's own containers and their networks are untouched after socktainer starts.
- [ ] Turn it off: the socket stops answering and ~/Library/LaunchAgents/com.macserv.socktainer.plist is gone. Remove MacServ also turns it off.

### Let's Encrypt through DNS, and wildcards (branch 1.1, added 2026-12-10)

- [ ] With a domain at Cloudflare (or another listed provider) and a DNS-edit token: request `example.com *.example.com` with Check › Through DNS, on the staging server first: it's issued, and Certificates shows "Checked through: DNS, with Cloudflare".
- [ ] Then for real: a website at another name under the domain can use it with no warning.
- [ ] /Library/Application Support/MacServ/certificates/<id>/dns has the token file, owned by root with lego's group, mode 640; lego.sh has the file's path, not the token.
- [ ] A wildcard name with Check › Through the website says it needs a DNS check.
- [ ] Change DNS Credentials… with a wrong token, then Renew Now: it fails with the provider's error; with the right one it renews.
- [ ] Port 80 closed on the router: a DNS-checked certificate still issues and renews.

### Dashboard checks, Full Disk Access and removing (branch 1.1, added 2026-12-10)

- [ ] Dashboard: a website with HTTPS and Redirect to HTTPS shows up; stop its app (or point it at a folder that errors) and it shows down within a minute. A website bound to one address (Web › Sites › its address) shows up.
- [ ] The helper updates to version 20 by itself.
- [ ] Settings › Helper shows Full Disk Access Off; Show Helper selects MacServHelper inside the app in the Finder; drag it into Full Disk Access, switch it on, Check Again: On.
- [ ] Without it, removing an app with a hidden account (WordPress with its own PHP, Forgejo, SFTPGo) says the account was left, with the buttons; with it, the account is deleted.
- [ ] Users & Groups: deleting a sharing user without it shows the same help.
- [ ] Remove MacServ (on a spare Mac or VM): without Full Disk Access it warns first; with "Energy settings to macOS's defaults" ticked, pmset -g shows the defaults and pmset -g sched no repeat; with "macOS's own Apache" ticked, http://localhost/ shows "It works!" from macOS's Apache.

### Settings › Email and alert emails (branch 1.1, added 2026-12-10)

- [ ] On a Mac where Sign-in already sent email: Settings › Email is filled in from it and asks for the password again; Sign-in keeps sending until then.
- [ ] Set up a real mail server (for example your email provider's SMTP with an app password): Send Test Email arrives, with the From name and address you chose.
- [ ] Turn on Email alerts (warnings), then cause one (stop MariaDB's process so it keeps stopping, or fill the disk below the limit): one email arrives within a minute, and no more for the same alert within 6 hours.
- [ ] With "Every alert", an app's next steps reminder is emailed too.
- [ ] Change the mail server in Settings › Email: Sign-in (with email on) uses the new one, its Email pane shows it, and a code email from Authelia arrives.
- [ ] Remove the mail server: Sign-in's email turns off and its messages go to Codes.
- [ ] A wrong password: Settings › Email shows "Last alert email failed…", and Activity says so once.
- [ ] Keychain Access shows "MacServ: Mail server"; Remove MacServ from This Mac deletes it.

### Next steps stay in view (branch 1.1, added 2026-12-10)

- [ ] Install an app with next steps (Baïkal or Kanboard): the install sheet shows them in a Next steps box.
- [ ] After closing it, Apps shows "Next steps:" under the app with a Done button, and within a few seconds Overview has "Finish setting up …".
- [ ] Clicking Done removes both, and they stay gone after quitting and reopening MacServ.
- [ ] Apps installed before this version show no next steps.
- [ ] The first-run assistant (on a fresh Mac, or from Overview) has a 4th step, Keep it running, whose Open Settings… opens Settings.

### Baïkal (macserv-apps, added 2026-12-10)

- [ ] Check for New Apps lists Baïkal; installing it at an address with HTTPS finishes, and the site opens Baïkal's installer.
- [ ] Finish the installer (time zone, admin password, SQLite): the site then says "Baïkal is running alright." and the admin page logs in.
- [ ] Add a user, then add the account on an iPhone or Mac (Settings › Calendar › Accounts › Other › CalDAV, using just the site's address): calendars sync both ways. Same for contacts (CardDAV).
- [ ] DAVx⁵ on Android or Thunderbird finds the calendars from the site's address alone (`/.well-known/caldav`).
- [ ] Remove the app and install it again at the same address: the users and calendars are still there.

### After a Restart (branch 1.1, added 2026-12-10)

- [ ] Settings › General › After a Restart lists automatic login, FileVault, opening at login and (on a desktop Mac) restart after a power cut, each matching System Settings.
- [ ] The Users & Groups… and FileVault… buttons open the right System Settings pages.
- [ ] Turning Open MacServ when I log in on or off updates its row straight away.
- [ ] With a container app set to keep running and automatic login off (or FileVault on), Overview shows "Container apps won't start again after a restart" within a few minutes, saying what to change. With no containers kept running, there's no alert.
- [ ] On a Mac mini/Studio/iMac with "Start up automatically after a power failure" off, an info alert says the Mac stays off after a power cut; on a laptop there's none.
- [ ] Set automatic login on a spare Mac with FileVault off, restart it, and container apps come back by themselves.

### Sign-in email (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] **Sign-in › Email** with a real mail server (STARTTLS on 587, and TLS on 465 if you have one): **Send Test Email** arrives; a wrong password says why.
- [ ] Save, then set up a one-time code for someone with an address in **People**: the code arrives by email, and **Codes** says messages go by email.
- [ ] Turn email off and save: the next code is in **Codes** again, and `sudo ls /Library/MacServ/signin/secrets` no longer lists `smtp-password`.
- [ ] With the mail server unreachable (a wrong name), Sign-in still starts.
- [ ] Fresh Sign-in set-up, before any website needs sign-in: **Start** works.

### Turning the dashboard off, and deleting accounts (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] **Settings › Dashboard › Turn Off** works with no error; Turn On again works and reuses the account (`dscl . -read /Groups/com.macserv.siteaccounts GroupMembership` still lists it).
- [ ] Without Full Disk Access, removing an app with its own account says to give MacServ Full Disk Access, and the account is still in `com.macserv.siteaccounts`.
- [ ] With Full Disk Access for MacServ, removing that app deletes the account (does the helper inherit the app's permission?).
- [ ] Deleting a sharing-only account and a group in Users & Groups, with and without Full Disk Access.

### A stricter helper (MacServ 0.9.0 beta 6, added 2026-12-10)

The helper now does its file work through open folders (helper protocol 19), so check the everyday things it does still work:

- [ ] After updating, the helper is replaced (Settings › Helper shows it running) without a reinstall prompt that won't go away.
- [ ] Save a change in Web (writes Apache's config) and a website's password (writes the users file, group `_www`).
- [ ] Turn caching on and off in Web › Settings › Caching (makes and deletes the cache folder).
- [ ] Turn on Valkey, MariaDB and PostgreSQL on a Mac where they weren't set up (their data folders are made for their accounts).
- [ ] Give a user read-only access to a shared folder, then read & write, then none: in Terminal, `ls -le` on the folder and a file inside shows one entry, then the other, then none.
- [ ] A website with its own PHP account: change "Apache can read it" both ways; `ls -le` on the folder shows the `_www` entry come and go, and the admin entry once.
- [ ] Sign-in › Codes still shows the latest message.
- [ ] Delete a scheduled task, a backup and a Let's Encrypt certificate (removes their files).
- [ ] Release build (Developer ID): the app still connects to its helper. A development build of the same version should not be able to use a release helper.

### Homebrew programs off root (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] MariaDB on a fresh Mac: **Install** sets it up (mariadb-install-db now runs as `_mysql`).
- [ ] MariaDB **Back Up Now** and a scheduled backup both work, and **Restore…** restores a database (the tools run as your account).
- [ ] MariaDB: after a Homebrew upgrade of MariaDB, **Upgrade** passes (mariadb-upgrade runs as your account).
- [ ] PostgreSQL **Back Up Now**, a scheduled backup, and **Restore…** (including a deleted database) all work. Scheduled backups probably failed before this version: the root job connected as a role called `root`.
- [ ] Let's Encrypt: a new certificate is issued, and **Renew Now** works on an existing one (lego now runs as its own hidden account; its data folder is handed over at the first run). `ls -l` on the certificate's `acme` folder shows the `_ms…` account, and `cert.pem`/`key.pem` are root's.

### Removing MacServ (MacServ 0.9.0 beta 6, added 2026-12-10) — on a spare Mac or a VM only

- [ ] Set up a few things first: Web with a website, MariaDB with a database, an app in a container, a test address, Sign-in or Valkey (hidden accounts), the dashboard and Prevent sleep.
- [ ] **Settings › Helper › Remove MacServ from This Mac…**: the button stays disabled until REMOVE is typed; Cancel changes nothing.
- [ ] After removing: no `com.macserv.service.*` plists in `/Library/LaunchDaemons`, nothing left in `/Library/MacServ` or `/Library/Application Support/MacServ`, no `_ms…` accounts (`dscl . -list /Users | grep _ms`), no MacServ block in `/etc/hosts`, no MacServ test certificates trusted (Keychain Access), no containers or volumes (`container ls -a`, `container volume ls`), and `~/Library/Application Support/MacServ` gone.
- [ ] Website folders, chosen app folders, file shares and sharing-only accounts are still there.
- [ ] Opening MacServ again starts from the setup assistant, like a new install.
- [ ] Help topic "Move to another Mac, or remove MacServ": a MariaDB backup copied to a second Mac's backups folder restores there.

### Overview's Power card (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] With Prevent sleep on, quit and reopen MacServ: Overview's Power card says **Preventing sleep** straight away (or within 30 seconds), without opening Power.

### Web dashboard (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] **Settings › Dashboard › Turn On** with the suggested `<mac-name>.local` address: the page opens with **Open**, from this Mac.
- [ ] From a phone or another Mac on the same network, the address opens the dashboard.
- [ ] From outside the network (for example a phone on mobile data, through a router that forwards port 80 or 443), the page says **Forbidden**.
- [ ] Every installed app and website has a tile that opens it; stopping an app turns its dot to **Not answering** within a minute or two.
- [ ] Uptime, load, memory and disk look right compared with Activity Monitor; each service shows **Running** or **Stopped** correctly.
- [ ] Quit MacServ: the server status keeps updating (the "Checked" time moves on); the footer's "as of" time for apps and alerts stays where it was.
- [ ] An alert in MacServ (for example an update waiting) appears on the page within a minute.
- [ ] Changing the address or title and clicking **Save** moves the dashboard; **Turn Off** removes the website, the job (`com.macserv.service.dashboard`), `/Library/MacServ/dashboard` and its hidden account.
- [ ] Deleting the dashboard's website in **Web › Sites** turns the rest of the dashboard off within a minute.
- [ ] Light and dark appearance both look right; tiles can be reached with Tab and opened with Return.
- [ ] A realm on the default website covering `/` asks for a password on the default website only, not on the dashboard or other websites (it used to cover them all).
- [ ] Any other website: **Options › Only this Mac and the local network** blocks visitors from outside, including on a website with a realm.

### Upgrades of a service that isn't set up (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] With Sign-in never set up (no sign-in page address), upgrading go or caddy in MacServ succeeds instead of saying "The upgrade failed its checks, so MacServ is going back". First run `brew unpin go` if an earlier failed upgrade pinned it.
- [ ] With Sign-in set up and running, a go or caddy upgrade still checks the new version and rolls back if it fails.

### Profile versions, and apps moved to the repository (MacServ 0.9.0 beta 6, added 2026-12-10)

- [ ] Uptime Kuma, OpenProject and ONLYOFFICE Docs appear in **Apps**, marked **Community**, after launch (MacServ fetches the repository's profiles by itself when they're over a day old).
- [ ] An app installed from one of those three before this version keeps its status light and controls (MacServ fetches the repository at launch when an installed app's profile is missing).
- [ ] Offline, on a Mac that has never fetched the repository: the five shipped container apps (Nextcloud, Vaultwarden, Paperless-ngx, Docmost, Immich) are still offered.
- [ ] Raise a shipped app's `version` in the repository (say Docmost to 2): after **Check for New Apps** it's marked **Updated** and installs from the repository's copy; with equal versions it isn't.
- [ ] Profiles downloaded by an earlier version (in `~/Library/Caches/MacServ/CommunityProfiles`) move to `~/Library/Application Support/MacServ/CommunityProfiles`.
- [ ] Your own profiles (**Yours**) still win over both. (Delete your test copies of published apps from `~/Library/Application Support/MacServ/Profiles` to see the **Community** ones.)

### Folders you choose, and values from an app's log (MacServ 0.9.0 beta 6, added 2026-12-10)

Test with a build from Xcode until beta 6 is released.

- [ ] Installer shows **Folders** for a profile with `choose:`; **Choose…** and **Use a New Folder** work, and the path shown is right.
- [ ] A chosen folder is used as it is; an unchosen one is made in `/Users/Shared/Apps/<address>/`.
- [ ] A chosen folder in **Documents**, **Desktop** or **Downloads**: can the app read it? (macOS privacy protection may block the container. Note what happens.)
- [ ] A chosen folder on an external drive: can the app read it?
- [ ] `read_only: true`: the app can read the folder but not write to it.
- [ ] **Update** (a new image and a recreated container) keeps using the chosen folder.
- [ ] Removing the app leaves the chosen folder and its files alone.
- [ ] Choosing a folder that's refused (a Library folder, the whole home folder) gives a clear message.
- [ ] `log_value`: the value (such as a first-run password) is shown once after installing (test with qBittorrent).
- [ ] `log_value` when the value isn't in the log: the installer says where to look, and doesn't fail.

### Community apps (macserv-apps, added 2026-12-10)

For each: install (a test address is fine), check the status light is green, use the app a little,
then Stop, Start, Update and Remove.

- [ ] **Audiobookshelf**: choose an existing audiobooks folder, leave Podcasts new; create the root account; add a library at `/audiobooks` and see the books; play one on a phone with its app.
- [ ] **Calibre-Web**: choose an existing Calibre library (the folder with `metadata.db`); log in as admin/admin123 and change the password; enter `/books` as the library; read and download a book; edit a book's details and check Calibre on the Mac sees the change (it runs as root in its container to write to the library: check the files stay yours); remove it and check the library is untouched.
- [ ] **qBittorrent**: the installer shows "Temporary password (user admin)"; log in and set your own; download a small legal torrent and check it lands in the chosen folder, owned by you; restart it and your password still works; remove it and the downloads stay. (No incoming port, so some torrents are slow.)
- [ ] **BentoPDF**: merge and split PDFs. *(Basic install checked 2026-12-10.)*
- [ ] **An Otter Wiki**: register (first account is administrator), edit a page, see its history.
- [ ] **Kanboard**: log in as admin/admin and change the password; create a board. Its data should be in PostgreSQL (a database named `app_kanboard`).
- [ ] **FreshRSS**: the administrator you entered can log in; add a feed; feeds refresh by themselves (twice an hour). Use a password without spaces.
- [ ] **Beszel**: create the administrator; add a system and run its agent there; figures appear.
- [ ] **Termix**: needs HTTPS; create the first account, turn off sign-ups, connect to a host over SSH.
- [ ] **Euro-Office Docs**: the secret is shown once; in Nextcloud, the Euro-Office integration app connects, and a document opens and saves.

### New versions and Homebrew (MacServ 0.9.0 beta 2, added 2026-12-04)

- [ ] On a Mac running an older version: Overview shows "MacServ X is available", and **What's New…** opens the release page.
- [ ] **MacServ › Check for Updates…** says "up to date" on the newest version, and explains when GitHub can't be reached.
- [ ] Menu bar menu shows the new version when there is one.
- [ ] Installed with Homebrew: the banner suggests `brew upgrade --cask macserv` instead of downloading.
- [ ] On another Mac: `brew tap macoserve/tap`, `brew trust macoserve/tap`, `brew install --cask macserv` installs and opens without the Gatekeeper warning (now that releases are notarised).
- [ ] `brew upgrade --cask macserv` moves to a newer release, and the helper keeps working (or Help's "helper stays off" steps fix it).
- [ ] `brew uninstall --cask --zap macserv` removes the app, its helper, settings and logs, and leaves websites, databases and apps alone.

### Building from this repository (added 2026-12-10)

- [ ] Run from Xcode in `MacOServe/macserv`: signed with your team (from `Config/Signing.local.xcconfig`), and the helper's approval survives a rebuild.

## Known bugs to check

None at the moment.

## Done

- [x] **BentoPDF**: installs, opens and works. *(2026-12-10)*
- [x] An Otter Wiki, Beszel, Euro-Office Docs, FreshRSS, Kanboard and Termix: approved after a first look, before publishing. *(2026-12-10)*
- [x] **Audiobookshelf** with a chosen folder: first look. *(2026-12-10)*
- [x] **Calibre-Web** and **qBittorrent**: basic test. *(2026-12-10)*
