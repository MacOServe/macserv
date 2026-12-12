---
title: "When something goes wrong"
symbol: stethoscope
order: 18
---

#if SYSTEM_SERVICES
Start with the alerts on Overview: they say what's wrong and often how to fix it.

1. Look at the service's **Logs** tab. The last lines usually explain an error.
1. **Maintenance › Activity** lists everything MacServ has done, including failures.
1. If a service says a port is in use, another program (or another copy of the same server) is already using it. Stop that program, or change the port.
1. If the container services won't start, click **Restart Services** in Containers. After a power cut they can be stuck on a network whose saved settings were only half written: MacServ sets that network aside and starts them again, and Activity says which network it was. A network other than **default** then needs making again in **Networks** before the containers that use it will start.
1. If MacServ says the helper isn't responding, click **Open Login Items…** and turn MacServ off and on again under **Allow in the Background**.
1. If the helper stays off after you update MacServ (it seems to switch on, then says it isn't responding), macOS may be holding an approval from the older version. Open **Helper** in the sidebar and click **Unregister**, quit MacServ, and open it again from Applications. When macOS asks, allow MacServ under **Allow in the Background** in **System Settings › General › Login Items & Extensions**. Moving from one of the first betas, which weren't signed, to a signed version is the likeliest time. If it still won't start, in Terminal run `sudo sfltool resetbtm` and restart the Mac: that makes every app ask for its background permission again.

## Tips

- **This Mac › Built-in Services** has shortcuts to Console and Activity Monitor for a closer look.
#else
Start with the alerts on Overview: they say what's wrong and often how to fix it.

1. Look at Web's **Logs** tab. The last lines usually explain an error.
1. **Activity** lists everything MacServe Mini has done, including failures.
1. If a website says its port is in use, another program is already using it. Stop that program, or choose another port for the website.
1. If a website says MacServe Mini can't open its folder, remove the website and add the folder again.
1. If other devices can't reach a website, check that the website is on and that the Mac's firewall (in **System Settings › Network**) allows MacServe Mini to accept connections.
#endif
