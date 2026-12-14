---
title: "See everything at a glance in a browser"
symbol: square.grid.2x2
order: 19
requires: DASHBOARD
---

#if SYSTEM_SERVICES
The web dashboard is a page of tiles for your apps and websites, with the server's status. Open it from any device on your network, such as a phone or another Mac.

1. Install **Web** if it isn't already.
1. Open **MacServ › Settings › Dashboard**. Leave the address as it's suggested (your Mac's Bonjour name followed by **.local**), or enter another, and click **Turn On**.
1. Click **Open**, or visit the address from another device on the same network, and bookmark it.

## Tips

- Each app and website has a tile; click one to open it. The dot on a tile shows whether it answers: an app is asked directly, and a website is asked as a visitor would reach it (over HTTPS if it has it). Below the tiles are uptime, load, memory, disk space, each service, and any alerts.
- Only this Mac and devices on your local network can open the dashboard, even if your router passes internet visitors on to this Mac. It only shows things: nothing on it can change the server.
- The status is checked every minute, even when MacServ is closed. The tiles, alerts and updates are refreshed while MacServ is open, and the page says when they were last refreshed.
- The **.local** address has to be your Mac's own Bonjour name, which is shown under **System Settings › General › Sharing › Local hostname**. It can differ from the computer's name: if another device on the network already has your Mac's name, macOS adds **-2** to this one. MacServ suggests the right name and warns if a **.local** address doesn't match, because nothing answers for it and the browser just waits.
- The **.local** address works on Macs, iPhones, iPads and most other devices without any DNS setup. If one can't find it, use an address from your own DNS instead.
- Any website can be limited to the local network in the same way: open it in **Web › Sites**, then **Options**, and turn on **Only this Mac and the local network**.
#else
The web dashboard is a page of tiles for your websites, with this Mac's status. Open it from any device on your network, such as a phone or another Mac.

1. Open **MacServ Mini › Settings › Dashboard**, choose a port, and click **Turn On**.
1. Click the address, or visit it from another device on the same network, and bookmark it.

## Tips

- Each website that is shared on the local network has a tile; click one to open it. The dot on a tile shows whether it answers. Below the tiles are uptime, load, memory, disk space, the Web service and any alerts.
- The page is kept up to date while MacServ Mini is open, and says when it was last refreshed. If MacServ Mini is closed the page shows what it last saw.
- The address uses this Mac's Bonjour name (**System Settings › General › Sharing › Local hostname**), which Macs, iPhones and iPads find without any DNS setup.
- Anyone on your local network can open the dashboard. It only shows things: nothing on it can change the server.
#endif
