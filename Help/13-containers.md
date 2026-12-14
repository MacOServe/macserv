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

## The docker command

To use `docker` and `docker compose` here, or tools made for Docker, turn on **Containers › Settings (gear) › Docker-compatible API**. MacServ installs [socktainer](https://socktainer.github.io), which offers Docker's API on top of Apple's containers. If the docker command isn't installed, click **Install docker and docker compose**, then in Terminal run `docker context use socktainer` once.

- It runs as you while you're logged in. Anything that can use it can do what you can with containers, including reading your files through them, so only give it to tools you trust.
- socktainer doesn't cover all of Docker's API yet, so some tools may not work with it.
- When it starts, it removes container networks that no container uses.

## Tips

- Containers only run while someone is logged in to this Mac. For a server, turn on automatic login.
- Keep an app's data in its volumes or folders: the container itself is replaced when you change its settings.
