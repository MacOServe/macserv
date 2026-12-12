---
title: "Keep software up to date"
symbol: arrow.down.circle
requires: SYSTEM_SERVICES
order: 17
---

MacServ checks for updates to its server software every day.

1. When updates are available, Overview shows an alert and **Homebrew** shows a count.
1. On a service's Overview, click **Upgrade**. MacServ keeps the old version, checks the new one works, and goes back automatically if it doesn't.
1. If something's wrong later, click **Roll Back** to return to the previous version.


## Tips

#if ALL_APPS
- MacServ also checks for new versions of itself every day, and shows one on the Overview. Click **What's New…** to see what's changed and download it, then drag the new **MacServ** to **Applications**, replacing the old one. Your websites, settings and data stay as they are.
- If you installed MacServ with Homebrew, update it in Terminal with `brew upgrade --cask macserv` instead.
- Check any time with **MacServ › Check for Updates…**, or turn the daily check off in **Settings › General**. If you're using a beta, you're offered newer betas as well as releases.
#endif
