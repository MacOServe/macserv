---
title: "Run an app in a container"
symbol: shippingbox
requires: SYSTEM_SERVICES
order: 13
image: containers.png
---

Containers run Linux apps (such as password managers or ad blockers) on this Mac.

1. Open **Containers** and click **+**.
1. Enter a name and the app's image (from its documentation), then click **Check Image**. MacServ adds storage and ports for you.
1. Click **Save and Start**.
1. To put it on the web with HTTPS, add a website in **Web › Settings › Sites**, choose **Serves: An app**, and pick the container in the **Container** menu.

## Tips

- Containers only run while someone is logged in to this Mac. For a server, turn on automatic login.
- Keep an app's data in its volumes or folders: the container itself is replaced when you change its settings.
