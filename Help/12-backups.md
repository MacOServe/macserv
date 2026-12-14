---
title: "Back up folders"
symbol: externaldrive.badge.timemachine
requires: SYSTEM_SERVICES
order: 12
image: backups.png
---

Backups copy folders (such as your websites and shares) to another disk or a network share on a schedule.

1. Connect the disk to back up to (or mount the network share).
1. Open **This Mac › Backups** and click **New Backup…**.
1. Choose **Copy** to keep an up-to-date copy, or **Archive** for dated .tar.gz files (choose how many to keep).
1. Add the folders to back up, choose the destination and when it runs, then click **Save**.
1. Click **Back Up Now** to try it, and **Log…** to see what was copied.

## Moving to another Mac

**Settings › Move › Export…** saves everything into one file, encrypted with a passphrase you choose: MacServ's settings, websites' and apps' files, a fresh backup of every database, container volumes, and the passwords MacServ keeps in your keychain. Apps stop for a moment while their volumes are copied. Keep the passphrase safe: without it the file can't be opened, and with it anyone can read the passwords inside.

On the new Mac, set MacServ up (Homebrew and the helper), then **Settings › Move › Import…**. Use a MacServ with no websites or apps yet. It puts the settings back and opens again, then **Finish Import** installs the services and puts back the databases, files, volumes, containers, apps, scheduled tasks, backups and shares. Run it again after fixing anything that stopped it: it skips what's already done.

Some things stay behind, and Finish Import lists them:

- **Certificates.** Their private keys never leave the old Mac. Websites use HTTP until you get certificates again in **Certificates**, once their addresses point at the new Mac; then turn HTTPS on for each in **Web › Sites**.
- **Accounts for file sharing.** Their passwords can't be copied. Make them again in **Users & Groups** before Finish Import, so shares include them.
- **Sign-in, the dashboard and Power's schedule.** Set them up again. Websites that needed sign-in are switched off until you do.
- **Folders of yours that apps use**, and apps that aren't in containers (such as Forgejo or Jellyfin): move or install them again.

## Tips

- For databases, turn on **MariaDB › Settings › Backups** and include its backup folder: copying a running database's files isn't safe.
- macOS protects some folders (such as Desktop, Documents and Downloads in home folders). To back those up, give /bin/zsh Full Disk Access in **System Settings › Privacy & Security**, or keep server data elsewhere, such as /Users/Shared.
- If the disk isn't connected when a backup runs, that run fails and MacServ alerts you. Keep at least one copy away from this Mac too, such as Time Machine to another disk.
