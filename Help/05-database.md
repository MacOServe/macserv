---
title: "Create a database"
symbol: cylinder.split.1x2
requires: SYSTEM_SERVICES
order: 5
---

MariaDB (compatible with MySQL) stores data for websites and apps.

1. Open **MariaDB**, click **Install**, then **Start**.
1. In **Settings › Databases**, click **Add Database…**, enter a name, and keep **Also create a user** ticked.
1. Copy the details MacServ shows (database, user, password, host **localhost**) into your website's setup. The password is only shown once.

## Tips

- Databases are backed up every night. Change this in **Settings › Backups**, where you can also restore a database.
- For apps that need **PostgreSQL** or **Valkey** (Redis), turn them on in **MacServ › Settings › Components**. PostgreSQL's **Add Database…** makes a database with its own user and password; Valkey's password is in its Settings.
