---
title: "Keep the server running"
symbol: power
order: 15
---

A server should stay on, and come back by itself after a power cut.

1. In **This Mac › Power**, turn on **Prevent sleep**.
1. Set **Computer sleeps after** to **Never** and turn on **Wake for network access**.
1. If your Mac offers it, turn on **Start up automatically after a power failure**.
1. In **Settings** (⌘,), turn on **Open MacServ when I log in**.

## After a restart

Websites, databases and other services start by themselves when the Mac starts. Container apps are different: they run as you, so they only come back once you're logged in and MacServ is open.

**Settings › General › After a Restart** shows whether that will happen, and MacServ raises an alert if it won't:

- **Automatic login** must be set to your account, in **System Settings › Users & Groups**.
- **FileVault** must be off: while it's on, someone has to type a password at start-up, and macOS turns automatic login off. Turning FileVault off means anyone who takes the Mac can read its disk, so only do it where the Mac is kept safe.
- **Open MacServ when I log in** must be on.
- A Mac managed by an organisation may not allow automatic login at all; ask whoever manages it.

## Tips

- Services keep running when MacServ is closed. MacServ only needs to be open for monitoring, alerts and update checks.
- A small UPS (battery backup) protects against short power cuts.
