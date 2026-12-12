---
title: "Add HTTPS (a secure padlock)"
symbol: lock
requires: SYSTEM_SERVICES
order: 3
---

HTTPS encrypts everything between visitors and your website. You need a certificate for it.

1. Go to **Certificates** and click **+**.
1. For a public website, choose **Get a Certificate from Let's Encrypt** (free). For testing on your own network, choose **Create a Self-Signed Certificate**.
1. Open the website in **Web › Settings › Sites**, go to its **HTTPS** pane, turn on **Use HTTPS** and choose the certificate.
1. Turn on **Send visitors from HTTP to HTTPS**, click **OK**, then **Save**.

## Tips

- Let's Encrypt needs your domain name to point at your internet connection, and your router to forward ports 80 and 443 to this Mac. See “Reach your server from the internet”.
- Self-signed certificates make browsers warn visitors. On your own Macs, select the certificate and click **Trust on This Mac**.
