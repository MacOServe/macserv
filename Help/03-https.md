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
- **One certificate for every name** (`*.example.com`), or a server port 80 doesn't reach: under **Check**, choose your DNS provider (Cloudflare, Route 53, DigitalOcean, Gandi, GoDaddy, Hetzner, Linode, Namecheap, OVHcloud, Porkbun, deSEC or DNSimple) and enter an API token from it. Let's Encrypt then checks through a temporary DNS record instead of visiting the website. The token is kept where only the account lego runs as can read it; when it changes, use **Change DNS Credentials…**.
- Self-signed certificates make browsers warn visitors. On your own Macs, select the certificate and click **Trust on This Mac**.
