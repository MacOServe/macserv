---
title: "Host a website"
symbol: globe
order: 2
image: web.png
---

Web serves websites from folders on this Mac.

1. Open **Web** and click **Install**, then **Start**.
1. Put your site's files (starting with **index.html**) in the web folder shown in **Settings › Sites › Default**, or choose another folder there.
1. To host more sites, click **+** in **Settings › Sites** and give each one its own domain name and folder.
1. Click **Save**. Open the site with **Open in Browser** on Web's Overview.

## Tips

- Other computers reach the site at this Mac's address (shown at the top of Overview).
- To test a domain name before it's on the internet, add it to /etc/hosts on the computer you're testing from.
- Leave a website's address empty so it answers on every address. Apache then runs as the `_www` account, not as root. Choosing one address on port 80 or 443 makes it run as root, because macOS only lets root do that.
