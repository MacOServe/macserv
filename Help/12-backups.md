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

## Tips

- For databases, turn on **MariaDB › Settings › Backups** and include its backup folder: copying a running database's files isn't safe.
- macOS protects some folders (such as Desktop, Documents and Downloads in home folders). To back those up, give /bin/zsh Full Disk Access in **System Settings › Privacy & Security**, or keep server data elsewhere, such as /Users/Shared.
- If the disk isn't connected when a backup runs, that run fails and MacServ alerts you. Keep at least one copy away from this Mac too, such as Time Machine to another disk.
