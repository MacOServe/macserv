---
title: "Install other apps"
symbol: square.grid.2x2
requires: SYSTEM_SERVICES
order: 8
image: apps.png
---

MacServ sets up web apps, each with its own website. **Apps** lists the ones this copy of MacServ offers.

#if ALL_APPS
It comes with MediaWiki (a wiki), Nextcloud (files and calendars), Vaultwarden (passwords), Paperless-ngx (scanned documents), Docmost (wiki), Immich (photos), Forgejo (Git hosting), SFTPGo (file transfer) and Jellyfin (media streaming). Many more, such as Uptime Kuma, OpenProject and ONLYOFFICE Docs, come from **Check for New Apps**.
#if DNS_SERVER
It can also set up AdGuard Home, which blocks ads for your whole network.
#endif
#endif

1. Open **Apps** and click **Install…** next to the app.
#if TEST_ADDRESSES
1. Enter the address people will use, such as vault.example.com, and point it at your server first. Or tick **Just on this Mac** and use an address such as vault.home.localhost.
#else
1. Enter the address people will use, such as docs.example.com, and point it at your server first.
#endif
1. Fill in any administrator details it asks for, and click **Install**.
1. When it's done, follow the first steps shown (most apps ask you to create their administrator straight away), then click **Open**.

## Tips

#if ALL_APPS
#if TEST_ADDRESSES
- Vaultwarden needs HTTPS: get a certificate for its address in **Certificates** first (test addresses get one automatically).
#else
- Vaultwarden needs HTTPS: get a certificate for its address in **Certificates** first.
#endif
#endif
- Apps in containers only run while you're logged in, so for a server turn on automatic login.
- Some apps (such as Docmost) use this Mac's PostgreSQL and Valkey: the installer turns them on and lets containers connect.
#if ALL_APPS
- Jellyfin, a Mac app, also only runs while you're logged in.
- Immich keeps your photos in a folder on this Mac (Manage › Show Files).
- Forgejo shows its administrator's one-time password when it finishes. Note it down: you choose your own when you first log in.
#endif
- Some apps can use folders you already have, such as a library of books or audiobooks: click **Choose…** next to the folder in the installer. MacServ never deletes a folder you chose, even when you remove the app.
- If an app has **next steps**, such as finishing its own set-up page, do them straight away: until then, anyone who can reach its website may be able to do them first. They stay beside the app in **Apps**, and in Overview, until you click **Done**.
- **Manage › Update…** gets a newer version of an app. When its profile has changed (**Newer profile** shows beside it), the update also applies the new profile, and lists what changes before you confirm. Its data, passwords and secret keys are kept.
- Removing an app keeps container data volumes (and any PostgreSQL database it had), so installing it again brings its data back.
#if COMMUNITY_APPS
- Click **Check for New Apps** to get app profiles other people have written, from the MacServ apps repository. They're marked **Community**. MacServ also checks by itself once a day. Fixes to the apps MacServ comes with arrive the same way, marked **Updated**.
#endif
#if ALL_APPS
- To run another app, click **Import docker-compose.yml…** and choose the app's compose file. MacServ makes an app profile from it for you to check and save; it's marked **Yours**. Profiles are described in the MacServ apps repository.
#endif
