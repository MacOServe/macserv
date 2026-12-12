---
title: "Getting started"
symbol: sparkles
order: 1
image: overview.png
---

#if SYSTEM_SERVICES
MacServ turns a Mac into a server for websites, databases, file sharing and more. It uses Homebrew to install server software, and a small helper to start and stop it.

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
#else
MacServe Mini serves websites from folders on this Mac, to this Mac and to other devices on your network. Everything runs as you, and only touches the folders you choose.

1. Open **Web**, then **Settings**, and click **Add Website…** to choose a folder. Put an **index.html** in it.
1. Click **Start** on Web's Overview, then **Open** (or visit the address shown).
1. In **Settings** (⌘,), turn on **Open MacServe Mini when I log in**. The websites run only while MacServe Mini is open, and start again by themselves when it opens.

## Tips

- Each website has its own port (8080, 8081…) and starts out answering only on this Mac. Turn on **Share on the local network** for a website and other devices use this Mac's address followed by the port.
- Overview shows everything at a glance, with alerts at the top.
#endif
