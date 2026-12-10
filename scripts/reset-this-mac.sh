#!/bin/sh
# Resets a development Mac to before MacServ, for testing from a clean start: MacServ's launchd
# jobs and helper, its folders (including MariaDB's and PostgreSQL's databases), hidden accounts,
# test addresses, the containers and volumes it made, apps' login items, your MacServ settings,
# and Xcode's build folders for it.
#
# For people developing MacServ. To remove MacServ from a Mac you use, use
# Settings › Helper › Remove MacServ from This Mac in the app instead.
#
# Kept: Homebrew and its packages, website folders and folders you chose for apps, file shares,
# sharing-only accounts and groups, and certificates MacServ didn't make.
#
#   sudo sh scripts/reset-this-mac.sh
set -u
[ "$(id -u)" = 0 ] || { echo "Run it with sudo: sudo sh $0"; exit 1; }
ME=${SUDO_USER:-}
[ -n "$ME" ] && [ "$ME" != root ] || { echo "Run it with sudo from your own account, not as root."; exit 1; }
ME_ID=$(id -u "$ME")
HOME_DIR=$(dscl . -read "/Users/$ME" NFSHomeDirectory | awk '{print $2}')
REPO=$(cd "$(dirname "$0")/.." && pwd)
SETTINGS="$HOME_DIR/Library/Application Support/MacServ"
as_me() { /usr/bin/sudo -u "$ME" -H "$@"; }
say() { printf '%s\n' "$*"; }

if pgrep -x MacServ >/dev/null; then say "Quit MacServ first (MacServ › Quit MacServ), then run this again."; exit 1; fi

APP=""
if as_me /bin/sh -c 'command -v brew >/dev/null && brew list --cask macserv >/dev/null 2>&1'; then APP=cask
elif [ -d /Applications/MacServ.app ]; then APP=folder; fi

say "This deletes, on this Mac:"
say "  - every com.macserv launchd job, and MacServ's helper"
say "  - /Library/Application Support/MacServ, /Library/MacServ (databases included) and /Library/Logs/MacServ"
say "  - Homebrew's var/macserv folder"
say "  - MacServ's hidden _ms… accounts, and its block in /etc/hosts"
say "  - the containers listed in MacServ's settings, with their volumes, and apps' login items"
say "  - your MacServ settings, caches and preferences, and Xcode's build folders for MacServ"
case $APP in
  cask) printf "Also uninstall MacServ.app (brew uninstall --cask macserv)? [y/N] "; read -r REMOVE_APP ;;
  folder) printf "Also delete /Applications/MacServ.app? [y/N] "; read -r REMOVE_APP ;;
  *) REMOVE_APP=n ;;
esac
printf "Go ahead? [y/N] "; read -r GO
[ "$GO" = y ] || { say "Nothing changed."; exit 0; }

say "== Containers"
# Read before the settings are deleted. Only containers MacServ recorded, and only the volumes
# they used.
CONTAINERS="$SETTINGS/containers.json"
if [ -f "$CONTAINERS" ] && as_me /bin/sh -c 'command -v container >/dev/null'; then
  i=0
  while name=$(plutil -extract "$i.name" raw -o - "$CONTAINERS" 2>/dev/null); do
    as_me container stop "$name" >/dev/null 2>&1
    as_me container delete --force "$name" >/dev/null 2>&1 && say "  deleted container $name"
    j=0
    while kind=$(plutil -extract "$i.mounts.$j.kind" raw -o - "$CONTAINERS" 2>/dev/null); do
      if [ "$kind" = volume ]; then
        volume=$(plutil -extract "$i.mounts.$j.volumeName" raw -o - "$CONTAINERS" 2>/dev/null)
        [ -n "$volume" ] && as_me container volume delete "$volume" >/dev/null 2>&1 && say "  deleted volume $volume"
      fi
      j=$((j + 1))
    done
    i=$((i + 1))
  done
fi

say "== Apps' login items"
for plist in "$HOME_DIR"/Library/LaunchAgents/com.macserv.*.plist; do
  [ -e "$plist" ] || continue
  label=$(basename "$plist" .plist)
  launchctl bootout "gui/$ME_ID/$label" 2>/dev/null
  rm -f "$plist" && say "  removed $label"
done

say "== Jobs"
for plist in /Library/LaunchDaemons/com.macserv.*.plist; do
  [ -e "$plist" ] || continue
  label=$(basename "$plist" .plist)
  launchctl bootout "system/$label" 2>/dev/null
  rm -f "$plist" && say "  removed $label"
done
# Anything still loaded without a plist here (the helper's plist is inside the app).
for label in $(launchctl print system | grep -o 'com\.macserv\.[A-Za-z0-9.-]*' | sort -u); do
  launchctl bootout "system/$label" 2>/dev/null && say "  stopped $label"
done
# launchd remembers each label's enabled or disabled state; forget MacServ's.
for label in $(launchctl print-disabled system | grep -o '"com\.macserv\.[^"]*"' | tr -d '"'); do
  launchctl enable "system/$label"
done

say "== Folders"
for d in "/Library/Application Support/MacServ" /Library/MacServ /Library/Logs/MacServ \
         /opt/homebrew/var/macserv /usr/local/var/macserv; do
  [ -e "$d" ] && rm -rf "$d" && say "  deleted $d"
done

say "== Hidden accounts"
for name in $(dscl . -list /Users | grep -E '^_ms[0-9a-f]{8}$'); do
  dscl . -delete "/Users/$name" && say "  deleted account $name"
done
for name in $(dscl . -list /Groups | grep -E '^_ms[0-9a-f]{8}$'); do
  dscl . -delete "/Groups/$name" && say "  deleted group $name"
done
if dscl . -read /Groups/com.macserv.siteaccounts >/dev/null 2>&1; then
  dscl . -delete /Groups/com.macserv.siteaccounts && say "  deleted group com.macserv.siteaccounts"
fi

say "== Test addresses"
if grep -q '^# BEGIN MacServ' /etc/hosts; then
  cp /etc/hosts /etc/hosts.before-macserv-reset
  sed -i '' '/^# BEGIN MacServ/,/^# END MacServ/d' /etc/hosts
  dscacheutil -flushcache; killall -HUP mDNSResponder 2>/dev/null
  say "  removed MacServ's block (the old file is /etc/hosts.before-macserv-reset)"
fi

say "== Your settings and builds"
as_me defaults delete com.macserv.MacServ 2>/dev/null
for d in "$SETTINGS" "$HOME_DIR/Library/Caches/com.macserv.MacServ" \
         "$HOME_DIR/Library/HTTPStorages/com.macserv.MacServ" "$HOME_DIR/Library/Preferences/com.macserv.MacServ.plist" \
         "$REPO/build" "$HOME_DIR"/Library/Developer/Xcode/DerivedData/MacServ-*; do
  [ -e "$d" ] && rm -rf "$d" && say "  deleted $d"
done

if [ "$REMOVE_APP" = y ]; then
  say "== MacServ.app"
  if [ "$APP" = cask ]; then as_me brew uninstall --cask macserv
  else rm -rf /Applications/MacServ.app && say "  deleted /Applications/MacServ.app"; fi
fi

say ""
say "Done. If Xcode has the project open, use File › Packages › Resolve Package Versions before building."
say "System Settings › General › Login Items & Extensions may list MacServ until macOS notices it's gone."
if dscl . -list /Users | grep -qE '^_ms[0-9a-f]{8}$'; then
  say "Some hidden accounts are still there: macOS may only let Terminal delete accounts with Full Disk Access"
  say "(System Settings › Privacy & Security › Full Disk Access). Then run this again."
fi
exit 0
