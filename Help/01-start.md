---
title: "Getting started"
symbol: sparkles
order: 1
image: overview.png
---

MacServ turns a Mac into a server for websites, databases, file sharing and more. It uses Homebrew to install server software, and a small helper to start and stop it.

1. Install **Homebrew** if MacServ asks (from brew.sh). MacServ installs and updates everything else itself.
1. When MacServ asks, click **Open Login Items…** and turn **MacServ** on under **Allow in the Background**. This lets its helper manage services.
1. Choose what you'd like to use (websites, PHP, databases, containers, file sharing). Databases (MariaDB, PostgreSQL) and Valkey are off until you choose them; change your mind any time in **MacServ › Settings › Components**.
1. In **Settings** (⌘,), turn on **Open MacServ when I log in**, so monitoring and alerts keep working.
1. In **This Mac › Power**, turn on **Prevent sleep**, so the server stays reachable.

## Quick Set-up

**Quick Set-up** in the sidebar sets up a common job in a few questions: a home server, an office file server with Time Machine, family photos, a WordPress website, a team wiki or documents, passwords, or nightly backups. It lists every step before it starts and shows each one as it goes. Everything it makes is ordinary: change it afterwards in its own pane. If a step fails (often the address not reaching this Mac yet, which Let's Encrypt needs), fix the cause and run the wizard again: it skips what's already done.

## Tips

#if ALL_APPS
- If you use Homebrew, you can install and update MacServ with it: in Terminal, `brew tap macoserve/tap`, `brew trust macoserve/tap`, then `brew install --cask macserv`. Later versions arrive with `brew upgrade --cask macserv`.
#endif
- Keep MacServ in your Applications folder. Moving it later means approving the helper again.
- Overview shows everything at a glance, with alerts at the top.
