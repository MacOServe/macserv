---
title: "Move to another Mac, or remove MacServ"
symbol: trash
requires: SYSTEM_SERVICES
order: 20
---

**Remove MacServ from This Mac** undoes what MacServ set up, so you can delete the app and leave the Mac as it was.

1. Back up anything you want to keep: databases (MariaDB or PostgreSQL › **Back Up Now**, then copy the backup folder somewhere safe) and each app's own data, using the app's own export where it has one.
1. Open **MacServ › Settings › Helper** and click **Remove MacServ from This Mac…**. Read what's deleted and what's kept, type **REMOVE** and click **Remove MacServ**.
1. When it's finished, click **Quit MacServ** and move MacServ to the Bin. If you installed it with Homebrew, run `brew uninstall --cask macserv` instead.

## Tips

- To delete its hidden accounts, macOS needs MacServ's helper to have **Full Disk Access**. **Settings › Helper** says whether it has it: click **Open Full Disk Access…** and **Show Helper**, then drag **MacServHelper** into the list and make sure it's on. Without it, everything else is removed and MacServ lists the accounts it couldn't delete, with how to delete them yourself.
- It deletes MacServ's services, databases, containers and their volumes, hidden accounts, test addresses, its settings and the passwords it kept in your keychain. It keeps your website folders, folders you chose for apps, file shares, sharing-only accounts, groups, Homebrew's packages, and the database backups MacServ made (in /Library/MacServ/mariadb/backups and /Library/MacServ/postgresql/backups).
- Settings MacServ changed in macOS itself stay as they are unless you choose otherwise when removing: **Energy settings to macOS's defaults** puts Power back as on a new Mac, with no schedule, and **macOS's own Apache** switches it back on (only if you used it before MacServ: it's off on a new Mac).
- To stop using MacServ for a while instead, stop each service on its Overview (they stay stopped after a restart) and quit MacServ. Everything is kept, and starting the services again picks up where you left off.
- Homebrew's packages stay installed in case you use them for something else. To remove them too, run `brew uninstall` with the names listed in MacServ's **Homebrew** page.
- To move to another Mac, install MacServ there and set up the same services. Copy your website folders across, and make the websites again in **Web › Sites**.
- To move a database, click **Back Up Now** on the old Mac. On the new one, after its first backup, copy the old backup's dated folder into the same place (`/Library/MacServ/mariadb/backups` or `/Library/MacServ/postgresql/backups`, which needs an administrator), then restore each database from it.
- For apps, install each one on the new Mac, then bring its data across with the app's own export and import, such as Nextcloud's or Vaultwarden's.
