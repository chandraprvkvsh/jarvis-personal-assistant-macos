#!/bin/bash
# Back up the Jarvis and Vitalis data and the installed apps. Safe while the apps run; the sources are only read.
# Usage: scripts/backup_data.sh [--out DIR] [--jarvis-dir DIR] [--vitalis-dir DIR] [--apps-dir DIR]
# Writes <out>/<UTC time>/ (default out: the backups folder next to this repo) with
#   JarvisReminder/  VitalisMac/  the apps as .zip  counts.tsv (row counts only)  manifest.sha256
# Lock files, sockets and the web token are left out.
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "$0")" && pwd)"
. "$HERE/data_lib.sh"
OUT="$HERE/../../backups.noindex"; JARVIS="$JARVIS_LIVE"; VITALIS="$VITALIS_LIVE"; APPS="$HOME/Applications"
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] || die "$1 needs a value"
  case "$1" in
    --out) OUT="$2" ;; --jarvis-dir) JARVIS="$2" ;; --vitalis-dir) VITALIS="$2" ;; --apps-dir) APPS="$2" ;;
    *) die "unknown option $1" ;;
  esac
  shift 2
done
[ -f "$JARVIS/jarvis.db" ] || die "no jarvis.db in the Jarvis data folder"
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
STAMP="$(date -u +%Y%m%dT%H%M%SZ)"; DEST="$OUT/$STAMP"; WORK="$DEST.partial"
[ ! -e "$DEST" ] || die "backup $STAMP already exists"
mkdir "$WORK" || die "another backup is running, or an unfinished one is in the way"

backup_db() { # database, target folder, name of the database in the backup
  local base; base="$(basename "$1")"
  [[ "$3" =~ ^[A-Za-z0-9._/-]+$ ]] || die "unexpected database name in ${3%%/*}"
  copy_db "$1" "$2" "$base" || die "$3 could not be copied, or the copy fails the integrity check"
  row_counts "$2/$base" > "$WORK/.counts" || die "$3: the copy cannot be read"
  sed "s|^|$3	|" "$WORK/.counts" >> "$WORK/counts.tsv"
  rm -f "$WORK/.counts"
}
sides=('*.db' '*.sqlite'); for x in wal shm journal; do sides+=("*.db-$x" "*.sqlite-$x"); done
backup_folder() { # source, name in the backup
  local src="$1" name="$2" to="$WORK/$2" f base
  mkdir "$to"
  for f in "$src"/*; do
    base="$(basename "$f")"
    [ -e "$f" ] && [ ! -L "$f" ] || continue
    if [ -d "$f" ]; then
      # A module's database may be written to at this moment: it is left out here and copied below like the others.
      if [ "$base" = backups ]; then tar -C "$src" --exclude '*.partial' -cf - "$base" | tar -C "$to" -xpf -
      else tar -C "$src" "${sides[@]/#/--exclude=}" -cf - "./$base" | tar -C "$to" -xpf -; fi
      continue
    fi
    [ -f "$f" ] || continue
    case "$base" in *-wal|*-shm|*-journal|*.lock|web-token) continue ;; esac
    if is_db "$base"; then backup_db "$f" "$to" "$name/$base"; else cp -p "$f" "$to/"; fi
  done
  while IFS= read -r -d '' f; do
    f="${f#./}"; mkdir -p "$to/$(dirname "$f")"
    backup_db "$src/$f" "$to/$(dirname "$f")" "$name/$f"
  done < <(nested_dbs "$src")
}
: > "$WORK/counts.tsv"
backup_folder "$JARVIS" JarvisReminder
if [ -d "$VITALIS" ]; then backup_folder "$VITALIS" VitalisMac; else echo "note: no Vitalis data folder"; fi
for app in Jarvis.app JarvisReminder.app Vitalis.app; do
  if [ -d "$APPS/$app" ]; then zip_app "$APPS/$app" "$WORK/$app.zip" || die "$app could not be copied"
  elif [ "$app" != JarvisReminder.app ]; then echo "note: $app is not installed"; fi
done
chmod -R go-rwx "$WORK"        # cp keeps the mode of the original
# The manifest is written outside the tree first so it does not list itself.
(cd "$WORK" && find . -type f -print0 | LC_ALL=C sort -z | xargs -0 shasum -a 256) > "$OUT/.$STAMP.manifest"
mv "$OUT/.$STAMP.manifest" "$WORK/manifest.sha256"
mv "$WORK" "$DEST"
cat "$DEST/counts.tsv"
echo "backup: $DEST"
