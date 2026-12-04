---
title: "Install WordPress"
symbol: doc.richtext
order: 6
app: wordpress
---

MacServ sets up WordPress for you: its website, its database and WordPress itself.

1. Make sure **Web**, **Web › PHP** and **MariaDB** are installed, and MariaDB is running.
1. If the site will be public, get a certificate for its address first (see “Add HTTPS”), so it's set up with HTTPS.
1. Open **Apps** and click **Install…** next to WordPress.
1. Enter the website's address, a title, and the WordPress administrator's name, email and password. Click **Install**.
1. When it's done, click **Open Dashboard** and log in.

## Tips

#if TEST_ADDRESSES
- To try WordPress without a real domain, tick **Just on this Mac** and use an address such as **blog.home.localhost**. It works in any browser on this Mac, but not on other computers.
#endif
- WordPress updates itself from its dashboard (Dashboard › Updates).
- Its PHP runs as its own hidden account, so it can't read your other websites' files.
- Its database is backed up every night with MariaDB's backups.
