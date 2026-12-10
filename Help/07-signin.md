---
title: "Require sign-in for an app"
symbol: person.badge.key
order: 7
requires: SIGN_IN
---

Sign-in puts one login in front of your apps' websites, with an optional one-time code or passkey.

1. Turn on **Sign-in** in **MacServ › Settings › Components**, open it and click **Install**.
1. In **Settings › General**, enter the sign-in page's address, such as **auth.example.com** (get a certificate for it first), and click **Set Up Sign-in Page**.
#if TEST_ADDRESSES
1. Without a domain of your own, tick **Just on this Mac** instead: the page is **auth.home.localhost**, and apps installed “just on this Mac” go under home.localhost, such as **nextcloud.home.localhost**. These only work in browsers on this Mac.
#endif
1. In **People**, add everyone who should sign in, with groups such as **staff** or **family**.
1. Click **Start**.
1. In **Websites**, click **Require Sign-in…** next to an app and choose who may use it.

## Tips

- Protected websites must be in the sign-in page's domain: with auth.example.com, apps at photos.example.com or example.com.
- The first time someone sets up a one-time code or passkey, Authelia sends them a code to prove it's them. To have it emailed, set up the mail server in **Settings › Email** (with **Send Test Email** to check it), turn on Sign-in's **Email**, and enter each person's address in **People**. Without email, find the code in **Codes** and read it to them.
- Sign-in starts even when the mail server can't be reached; only the messages wait.
- If Sign-in is stopped, protected websites can't be reached at all; they never open up.
