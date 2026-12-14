---
title: "Keep the server running"
symbol: power
order: 15
---

#if SYSTEM_SERVICES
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

## Alerts by email

MacServ can email you when an alert appears, so you hear about problems when you're not at the Mac.

1. In **Settings › Email**, turn on **Send email through a mail server** and enter your email provider's SMTP settings (server, security, port, user name and password) and the address messages come from.
1. Turn on **Email alerts**, enter your address, and choose warnings only or every alert.
1. Click **Send Test Email** to check it, then **Save**.

Each alert is emailed when it first appears, and the same one at most every 6 hours. Like the other alerts, this only happens while MacServ is open. The password is kept in your login keychain. Sign-in uses the same mail server.

## Tips

- Services keep running when MacServ is closed. MacServ only needs to be open for monitoring, alerts and update checks.
- A small UPS (battery backup) protects against short power cuts.
#else
A server should stay on, and come back by itself after a power cut.

1. In **System Settings**, stop the Mac sleeping while it's plugged in, and turn on **Wake for network access** and **Start up automatically after a power failure** if they're offered.
1. In **Settings** (⌘,), turn on **Open MacServ Mini when I log in**, so the websites come back after a restart.

## Tips

- The websites run only while MacServ Mini is open. If you quit it, they stop; they start again when it opens.
- A small UPS (battery backup) protects against short power cuts.
#endif
