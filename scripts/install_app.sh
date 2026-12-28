#!/bin/bash
# Install a built Jarvis.app. Order: refuse while Jarvis runs, back up data and apps, copy the new app next to the old one, keep the old one
# (also under its former name, JarvisReminder.app) as a zip in the backup folder, put the new one in place. Any failure leaves the old app where it was.
# Usage: scripts/install_app.sh NEW_APP [--apps-dir DIR] [--out DIR] [--jarvis-dir DIR] [--vitalis-dir DIR] [--new-identity]
# --new-identity: install a build that is not signed by the certificate of the installed app; macOS then asks for all permissions again.
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/data_lib.sh"
[ $# -ge 1 ] || die "usage: install_app.sh NEW_APP"
NEW="${1%/}"; shift
OUT="$HERE/../../backups.noindex"; JARVIS="$JARVIS_LIVE"; VITALIS="$VITALIS_LIVE"; APPS="$HOME/Applications"; NEWID=""
while [ $# -gt 0 ]; do
  if [ "$1" = --new-identity ]; then NEWID=1; shift; continue; fi
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --apps-dir) APPS="$2" ;; --out) OUT="$2" ;; --jarvis-dir) JARVIS="$2" ;; --vitalis-dir) VITALIS="$2" ;;
    *) die "unknown option $1" ;;
  esac
  shift 2
done
[ -f "$NEW/Contents/Info.plist" ] || die "$NEW is not an app"
ID="dev.local.jarvis-reminder"
[ "$(plutil -extract CFBundleIdentifier raw -o - "$NEW/Contents/Info.plist" 2>/dev/null)" = "$ID" ] || die "$NEW is not Jarvis. Nothing was installed"
if EXE="$(plutil -extract CFBundleExecutable raw -o - "$NEW/Contents/Info.plist" 2>/dev/null)"; then
  [ -x "$NEW/Contents/MacOS/$EXE" ] || die "$NEW has no program in it (a half-made build?). Nothing was installed"
fi
for f in "$NEW"/Contents/MacOS/*; do
  if [ -f "$f" ] && has_test_doors "$f"; then die "this build has the control socket and the test mode; build it with scripts/build_app.sh. Nothing was installed"; fi
done
mkdir -p "$APPS" "$OUT"; APPS="$(cd "$APPS" && pwd -P)"; OUT="$(cd "$OUT" && pwd -P)"
OLD="$APPS/Jarvis.app"
LEGACY="$APPS/JarvisReminder.app"
for a in "$OLD" "$LEGACY"; do [ ! -L "$a" ] || die "$a is a link; not touching it"; done
if [ -e "$OLD" ] && [ "$(plutil -extract CFBundleIdentifier raw -o - "$OLD/Contents/Info.plist" 2>/dev/null)" != "$ID" ]; then
  die "$OLD is a different app; not touching it"
fi
# macOS keeps the permissions for whatever meets the installed app's signing requirement. A build that does not meet it loses them all.
REQ="$(codesign -d -r- "$OLD" 2>/dev/null | sed -n 's/^#* *designated => //p')" || REQ=""
case "$REQ" in
  ""|cdhash*) ;;      # not installed, or ad hoc: every build is a new program anyway
  *) [ -n "$NEWID" ] || codesign --verify -R="$REQ" "$NEW" 2>/dev/null \
       || die "this build is not signed by the certificate of the installed Jarvis, so macOS would ask for all permissions again. Nothing was installed. See docs/SIGNING.md (to do it anyway: scripts/install_app.sh $NEW --new-identity)" ;;
esac

running() { # by file, not by name: the installed program itself, however it was started, or anything that uses the data
  local f
  for f in "$OLD"/Contents/MacOS/* "$LEGACY"/Contents/MacOS/*; do if [ -f "$f" ] && [ -n "$(lsof -t -- "$f" 2>/dev/null)" ]; then return 0; fi; done
  in_use "$JARVIS" "$JARVIS_LIVE" Jarvis JarvisReminder jarvisd jarvisctl
}
stop_if_running() { if running; then die "Jarvis is running: quit it from its menu bar item (and any jarvisd or jarvisctl), then run this again; nothing was changed"; fi; }
stop_if_running

if [ -f "$JARVIS/jarvis.db" ]; then
  "$HERE/backup_data.sh" --out "$OUT" --jarvis-dir "$JARVIS" --vitalis-dir "$VITALIS" --apps-dir "$APPS" >/dev/null || die "the backup failed; nothing was installed"
elif [ -e "$JARVIS" ] && [ -n "$(ls -A "$JARVIS" 2>/dev/null)" ]; then
  die "the Jarvis data folder has no jarvis.db, so it cannot be backed up; nothing was installed"
else echo "note: no Jarvis data yet, nothing to back up"; fi

STAGE="$(mktemp -d "$APPS/.jarvis-install-XXXXXX")"
# Stopped half way: the old app goes back before the staging folder is removed.
cleanup() {
  if [ -e "$STAGE/old.app" ] && [ ! -e "$OLD" ]; then mv "$STAGE/old.app" "$OLD" || { echo "the old app is in $STAGE/old.app" >&2; return; }; fi
  rm -rf "$STAGE"
}
trap cleanup EXIT
cp -Rp "$NEW" "$STAGE/Jarvis.app"
diff -rq "$NEW" "$STAGE/Jarvis.app" >/dev/null || die "the new app could not be copied; nothing was installed"
stop_if_running                      # it may have been started during the backup
# Zipped and compared before anything leaves its place.
for a in "$OLD" "$LEGACY"; do
  [ -e "$a" ] || continue
  mkdir -p "$OUT/replaced-apps"
  KEPT="$OUT/replaced-apps/$(basename "$a" .app)-$(date -u +%Y%m%dT%H%M%SZ)-$$.zip"
  zip_app "$a" "$KEPT" || die "the old app could not be copied; nothing was installed"
  echo "old app kept in: $KEPT"
done
stop_if_running                      # or during the zipping
[ ! -e "$OLD" ] || mv "$OLD" "$STAGE/old.app"
if ! mv "$STAGE/Jarvis.app" "$OLD"; then
  [ ! -e "$STAGE/old.app" ] || mv "$STAGE/old.app" "$OLD"
  die "the new app could not be put in place; the old one is back"
fi
[ ! -e "$LEGACY" ] || mv "$LEGACY" "$STAGE/legacy.app"     # its zip was checked above
echo "installed: $OLD"
echo "next: open \"$OLD\", then choose Set up permissions from the J in the menu bar"
