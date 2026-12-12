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

## Tips

- Services keep running when MacServ is closed. MacServ only needs to be open for monitoring, alerts and update checks.
- A small UPS (battery backup) protects against short power cuts.
#else
A server should stay on, and come back by itself after a power cut.

1. In **System Settings**, stop the Mac sleeping while it's plugged in, and turn on **Wake for network access** and **Start up automatically after a power failure** if they're offered.
1. In **Settings** (⌘,), turn on **Open MacServe Mini when I log in**, so the websites come back after a restart.

## Tips

- The websites run only while MacServe Mini is open. If you quit it, they stop; they start again when it opens.
- A small UPS (battery backup) protects against short power cuts.
#endif
