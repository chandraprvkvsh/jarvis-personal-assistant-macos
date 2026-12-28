#!/bin/bash
# Put a backup made by backup_data.sh back in place. Nothing is ever deleted: the current folder is moved aside first.
# Usage: scripts/restore_data.sh BACKUP_DIR [--only jarvis|vitalis] [--jarvis-dir DIR] [--vitalis-dir DIR] [--no-manifest]
#   --no-manifest  accept an older backup that has no manifest.sha256 (a manifest that does not match is always refused)
# Refuses while Jarvis, Vitalis, jarvisd or jarvisctl uses the data. Apps are not touched: to roll an app back, copy its bundle from the backup.
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/data_lib.sh"
[ $# -ge 1 ] || die "usage: restore_data.sh BACKUP_DIR [--only jarvis|vitalis]"
BACKUP="$1"; shift
JARVIS="$JARVIS_LIVE"; VITALIS="$VITALIS_LIVE"; ONLY=""; NEED_MANIFEST=1
while [ $# -gt 0 ]; do
  if [ "$1" = "--no-manifest" ]; then NEED_MANIFEST=0; shift; continue; fi
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --only) ONLY="$2" ;; --jarvis-dir) JARVIS="$2" ;; --vitalis-dir) VITALIS="$2" ;;
    *) die "unknown option $1" ;;
  esac
  shift 2
done
case "$ONLY" in ""|jarvis|vitalis) ;; *) die "--only takes jarvis or vitalis" ;; esac
[ -d "$BACKUP" ] || die "no such backup folder"
BACKUP="$(cd "$BACKUP" && pwd)"

if [ -f "$BACKUP/manifest.sha256" ]; then
  (cd "$BACKUP" && shasum -a 256 --quiet -c manifest.sha256 >/dev/null 2>&1) || die "the backup does not match its manifest; nothing was changed"
elif [ "$NEED_MANIFEST" = 1 ]; then
  die "this backup has no manifest; pass --no-manifest to accept it"
fi

STAMP="$(date -u +%Y%m%dT%H%M%SZ)"
STAGED=(); TARGETS=(); MADE=()
# Removes only the staging copies this run made (they are gone from there once moved into place), never anyone's data.
SWAP_TO=""; SWAP_ASIDE=""           # set while a folder is between the two moves
cleanup() {
  local p
  if [ -n "$SWAP_TO" ] && [ ! -e "$SWAP_TO" ] && [ -e "$SWAP_ASIDE" ]; then mv "$SWAP_ASIDE" "$SWAP_TO" || echo "your data is in $SWAP_ASIDE" >&2; fi
  for p in ${MADE[@]+"${MADE[@]}"}; do rm -rf "$p"; done
}
trap cleanup EXIT
stage() { # folder name in the backup, target, live folder, process names
  local name="$1" to="$2" live="$3" f base part; shift 3
  [ -d "$BACKUP/$name" ] || die "the backup has no $name folder"
  to="${to%/}"
  [ ! -L "$to" ] || die "the $name data folder is a link; not touching it"
  if in_use "$to" "$live" "$@"; then die "$name is in use: quit the app (and any jarvisctl or jarvisd) first; nothing was changed"; fi
  part="$to.restoring-$STAMP"
  mkdir -p "$(dirname "$to")"; mkdir "$part"; MADE+=("$part")
  for f in "$BACKUP/$name"/*; do
    [ -e "$f" ] && [ ! -L "$f" ] || continue
    base="$(basename "$f")"
    case "$base" in *-shm|*.lock|web-token) continue ;; esac
    cp -Rp "$f" "$part/"
  done
  chmod -R go-rwx "$part"
  for f in "$part"/*; do
    if is_db "$f"; then integrity_ok "$f" || die "$name/$(basename "$f") fails the integrity check; the current data was not touched"; fi
  done
  while IFS= read -r -d '' f; do
    integrity_ok "$part/$f" || die "$name/${f#./} fails the integrity check; the current data was not touched"
  done < <(nested_dbs "$part")
  STAGED+=("$part"); TARGETS+=("$to")
}
count_or_dash() { if [ -f "$1" ]; then row_counts "$1" | awk -F'\t' -v t="$2" '$1==t{print $2;f=1} END{if(!f)print "-"}' || true; else echo "-"; fi; }

[ "$ONLY" = vitalis ] || stage JarvisReminder "$JARVIS" "$JARVIS_LIVE" Jarvis JarvisReminder jarvisd jarvisctl
if [ "$ONLY" = vitalis ] || { [ -z "$ONLY" ] && [ -d "$BACKUP/VitalisMac" ]; }; then stage VitalisMac "$VITALIS" "$VITALIS_LIVE" Vitalis vitalisctl; fi

# Copying and checking take a while: an app opened meanwhile would keep writing into the folder that is moved aside.
if [ "$ONLY" != vitalis ] && in_use "$JARVIS" "$JARVIS_LIVE" Jarvis JarvisReminder jarvisd jarvisctl; then die "Jarvis was started during the restore: quit it and run this again; nothing was changed"; fi
if [ "$ONLY" != jarvis ] && { [ "$ONLY" = vitalis ] || [ -d "$BACKUP/VitalisMac" ]; } && in_use "$VITALIS" "$VITALIS_LIVE" Vitalis vitalisctl; then die "Vitalis was started during the restore: quit it and run this again; nothing was changed"; fi

status=0
for i in "${!STAGED[@]}"; do
  part="${STAGED[$i]}"; to="${TARGETS[$i]}"; aside="$to.before-restore-$STAMP"
  [ ! -e "$aside" ] || die "$aside already exists"
  SWAP_TO="$to"; SWAP_ASIDE="$aside"
  if [ -e "$to" ]; then mv "$to" "$aside"; fi
  # Opened between the check above and the move: what has the old folder open follows it, and what came later has begun a new one.
  if [ -e "$aside" ] && in_use "$aside" ""; then
    [ ! -e "$to" ] || die "an app was started during the restore; your data is in $aside"
    mv "$aside" "$to"; die "an app was started during the restore: quit it and run this again; the old folder is back"
  fi
  [ ! -e "$to" ] || die "an app was started during the restore and began an empty folder; your data is in $aside"
  if ! mv "$part" "$to"; then [ ! -e "$aside" ] || mv "$aside" "$to"; die "could not put the backup in place; the old folder is back"; fi
  [ ! -e "$aside" ] || echo "previous data kept in: $aside"
  printf 'database\ttable\treplaced\trestored\n'
  while IFS= read -r -d '' f; do
    base="${f#./}"; f="$to/$base"
    integrity_ok "$f" || { echo "error: $base fails the integrity check after the restore" >&2; status=1; }
    while IFS=$'\t' read -r table n; do printf '%s\t%s\t%s\t%s\n' "$base" "$table" "$(count_or_dash "$aside/$base" "$table")" "$n"; done < <(row_counts "$f")
  done < <(for f in "$to"/*; do if is_db "$f"; then printf './%s\0' "$(basename "$f")"; fi; done; nested_dbs "$to")
done
[ "$status" = 0 ] && echo "restore done; integrity check ok"
exit "$status"
