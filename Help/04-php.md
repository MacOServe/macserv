---
title: "Run PHP"
symbol: chevron.left.forwardslash.chevron.right
order: 4
---

#if SYSTEM_SERVICES
PHP runs dynamic websites and apps such as WordPress.

1. Open **Web › PHP**, click **Install**, then **Start**.
1. In **Web › Settings › Sites**, edit the website and choose a **PHP** version in its General pane. Click **OK**, then **Save**.
1. Change upload sizes, memory and time limits in **Web › PHP › Settings**.

## Tips

- Different websites can use different PHP versions.
#else
PHP runs dynamic websites. MacServe Mini has PHP built into its web server.

1. In **Web › Settings**, find the website and turn on **Run PHP**.
1. Put your **index.php** (or any .php files) in the website's folder, and open the site.
1. PHP can read and change files in the folders you've added, and nowhere else on this Mac.

## Tips

- There is one PHP version, the one that comes with MacServe Mini. It includes the common extensions, such as SQLite, curl and mbstring.
- Sessions, uploads and temporary files are kept in MacServe Mini's own folder, so they don't clutter yours.
- A website that doesn't run PHP is served as plain files, which is faster.
#endif
