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
#else
Web serves websites from folders on this Mac.

1. Open **Web**, then **Settings**, and click **Add Website…**. Choose the folder that holds the site (starting with **index.html**).
1. Each website gets its own port, and answers only on this Mac until you turn on **Share on the local network**. Change the port, turn **Show folder listing** on if the folder has no index file (not for a website that runs PHP), or turn the website off, in the same list.
1. Click **Start** on Web's Overview. Open a site with **Open**.
1. To remove a website, click **Remove**. Its folder isn't touched.

## Tips

- Once a site is shared, other devices on your network reach it at this Mac's address and its port, such as http://your-mac.local:8080/.
- MacServe Mini can only read the folders you choose. If a folder is moved or deleted, remove the website and add it again.
#endif
