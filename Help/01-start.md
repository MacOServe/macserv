---
title: "Getting started"
symbol: sparkles
order: 1
image: overview.png
---

MacServ turns a Mac into a server for websites, databases, file sharing and more. It uses Homebrew to install server software, and a small helper to start and stop it.

1. **The first time you open it (beta):** macOS says it can't check MacServ, because beta builds aren't notarised by Apple yet. Click **Done**, open **System Settings › Privacy & Security**, scroll down to the message about MacServ and click **Open Anyway**.
1. Install **Homebrew** if MacServ asks (from brew.sh). MacServ installs and updates everything else itself.
1. When MacServ asks, click **Open Login Items…** and turn **MacServ** on under **Allow in the Background**. This lets its helper manage services.
1. Choose what you'd like to use (websites, PHP, databases, containers, file sharing). Databases (MariaDB, PostgreSQL) and Valkey are off until you choose them; change your mind any time in **MacServ › Settings › Components**.
1. In **Settings** (⌘,), turn on **Open MacServ when I log in**, so monitoring and alerts keep working.
1. In **This Mac › Power**, turn on **Prevent sleep**, so the server stays reachable.

## Tips

#if ALL_APPS
- If you use Homebrew, you can install and update MacServ with it: in Terminal, `brew tap macoserve/tap`, `brew trust macoserve/tap`, then `brew install --cask macserv`. Later versions arrive with `brew upgrade --cask macserv`.
#endif
- Keep MacServ in your Applications folder. Moving it later means approving the helper again.
- Overview shows everything at a glance, with alerts at the top.
