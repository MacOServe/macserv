---
title: "Reach your server from the internet"
symbol: network
order: 16
---

#if SYSTEM_SERVICES
To make a website public, the internet has to be able to find your Mac.

1. Give this Mac a fixed address on your network (in your router's settings, often called a DHCP reservation).
1. In your router, forward ports **80** and **443** to that address.
1. Point your domain name at your internet connection's public address (with your domain provider, or a dynamic DNS service if the address changes).
1. Get a **Let's Encrypt** certificate in **Certificates**, and turn on HTTPS for the website.

## Tips

- Some internet providers block port 80 or don't give you a public address. Their support pages say so.
- Only open the ports you need. File Sharing, MariaDB and Remote Login shouldn't be reachable from the internet.
#else
To make a website public, the internet has to be able to find your Mac.

1. Give this Mac a fixed address on your network (in your router's settings, often called a DHCP reservation).
1. In your router, forward an outside port (such as **80**) to that address and the website's port (such as **8080**).
1. Point your domain name at your internet connection's public address (with your domain provider, or a dynamic DNS service if the address changes).

## Tips

- MacServe Mini serves plain HTTP only, so don't put anything private on a website that's open to the internet.
- Some internet providers block port 80 or don't give you a public address. Their support pages say so.
- Only open the ports you need.
#endif
