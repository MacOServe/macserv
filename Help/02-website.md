---
title: "Host a website"
symbol: globe
order: 2
image: web.png
---

#if SYSTEM_SERVICES
Web serves websites from folders on this Mac.

1. Open **Web** and click **Install**, then **Start**.
1. Put your site's files (starting with **index.html**) in the web folder shown in **Settings › Sites › Default**, or choose another folder there.
1. To host more sites, click **+** in **Settings › Sites** and give each one its own domain name and folder.
1. Click **Save**. Open the site with **Open in Browser** on Web's Overview.

## Tips

- Other computers reach the site at this Mac's address (shown at the top of Overview).
- To test a domain name before it's on the internet, add it to /etc/hosts on the computer you're testing from.
- Leave a website's address empty so it answers on every address. Apache then runs as the `_www` account, not as root. Choosing one address on port 80 or 443 makes it run as root, because macOS only lets root do that.
- Right-click a website in **Settings › Sites** and choose **Back Up Folder…** to save a zip of its web folder.
- In a website's **Options**, **CORS** lets pages on other addresses read it (for APIs), and **Browser caching** can switch caching off while you work on a site.
- A website that serves **An app (proxy)** has a **Framework** menu that fills in the usual port for Vite, Rails, Django, Flask and others.
- A website set to **This Mac only** (address 127.0.0.1) also answers on the IPv6 address ::1, so names ending in .localhost work in the browser.
#else
Web serves websites from folders on this Mac.

1. Open **Web**, then **Settings**, and click **Add Website…**. Choose the folder that holds the site (starting with **index.html**).
1. Each website gets its own port, and answers only on this Mac until you turn on **Share on the local network**. Change the port, turn **Show folder listing** on if the folder has no index file (not for a website that runs PHP), or turn the website off, in the same list.
1. Click **Start** on Web's Overview. Open a site with **Open**.
1. To remove a website, click **Remove**. Its folder isn't touched.

## More for each website

- **Use HTTPS** serves it with a certificate from MacServ Mini's own authority. Browsers warn about it until you trust it: click **Export HTTPS Certificate…**, double-click the saved file, and in Keychain Access set it to **Always Trust**. Other devices need the same file installed to trust it.
- **Ask for a password** makes visitors sign in with a user name and password you choose. Only a scrambled form of the password is kept. Turn on HTTPS too when the site is shared, or the password crosses your network unprotected.
- **Back Up…** saves a zip of the website's folder wherever you choose, named for the folder and the time. Restore by unzipping it back in place.
- **Site Options…** sets a page to show for missing files (a file in the folder, like 404.html), addresses that send visitors elsewhere (/old-page to /new-page, or to another site), compression, CORS (for development APIs), browser caching (switch it off while developing) and an **access log** that appears in the Logs tab.
- **Host name** makes a website answer only to that name. Names ending in .localhost, such as myapp.localhost, work on this Mac with nothing else to set up.
- **Forward to an App…** (beside Add Website) makes a website that passes requests to an app already running, such as a Node, Python or Ruby development server. Pick a framework (Vite, Rails, Django…) to fill in its usual port; ones already running are marked.

## Tips

- Once a site is shared, other devices on your network reach it at this Mac's address and its port, such as http://your-mac.local:8080/. The **Sharing** page lists those links, and opens the System Settings pages for macOS's own sharing (File Sharing, Remote Login and so on).
- **Websites** in the sidebar lists every website with a green dot when it's answering, and buttons to open it or copy its link.
- **Databases** in the sidebar shows PostgreSQL, MariaDB, MySQL and Valkey servers already running on this Mac, with their addresses. A website that runs PHP can use them, and can also use SQLite, which needs nothing running: keep the database file in the website's own folder.
- Caching (Valkey), if your copy of MacServ Mini includes it, is a fast in-memory store for apps (caching, sessions, queues). Start it from its own page; apps connect with the password shown there.
- MacServ Mini can only read the folders you choose. If a folder is moved or deleted, remove the website and add it again.
#endif
