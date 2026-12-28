# Shared by backup_data.sh, restore_data.sh and install_app.sh. Sourced, not run.
JARVIS_LIVE="$HOME/Library/Application Support/JarvisReminder"
VITALIS_LIVE="$HOME/Library/Application Support/VitalisMac"

# Keep an app as a zip, never as a second .app that Spotlight would find. Checked by unpacking it again.
zip_app() { # app, zip
  local check
  ditto -c -k --sequesterRsrc --keepParent "$1" "$2" || return 1
  check="$(mktemp -d /tmp/jarvis-zip-XXXXXX)"
  if ditto -x -k "$2" "$check" && diff -rq "$1" "$check/$(basename "$1")" >/dev/null; then rm -rf "$check"; else rm -rf "$check"; return 1; fi
}

# True for a program built with the control socket and the test mode (Sources/JarvisApp/AppController.swift).
has_test_doors() { LC_ALL=C grep -qa JARVIS_TEST_DOORS_COMPILED_IN "$1"; }

die() { echo "error: $*" >&2; exit 2; }

# A path as an SQLite file: URI that never changes the file. Without a write-ahead log nobody has it open, and "immutable" avoids creating side files.
db_uri() {
  local p="$1" mode="mode=ro"
  p="${p//%/%25}"; p="${p//\?/%3f}"; p="${p//#/%23}"
  [ -e "$1-wal" ] || mode="immutable=1"
  echo "file:$p?$mode"
}

integrity_ok() { [ "$(sqlite3 "$(db_uri "$1")" 'PRAGMA integrity_check' 2>/dev/null)" = "ok" ]; }

# "table<TAB>rows" for every table of one database. Counts only. Fails if the file cannot be read.
row_counts() {
  local uri tables t n
  uri="$(db_uri "$1")"
  tables="$(sqlite3 "$uri" "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name" 2>/dev/null)" || return 1
  while IFS= read -r t; do
    [ -n "$t" ] || continue
    n="$(sqlite3 "$uri" "SELECT count(*) FROM \"${t//\"/\"\"}\"" 2>/dev/null)" || return 1
    printf '%s\t%s\n' "$t" "$n"
  done <<< "$tables"
}

# The databases in the modules' own folders (lifelog/lifelog.db), as paths below the data folder, each ended by a NUL. The old daily copies
# in backups/ are not among them: they are files like any other, and a damaged one must not stop a backup or a restore.
nested_dbs() { (cd "$1" && find . -type f -path './*/*' ! -path './backups/*' \( -name '*.db' -o -name '*.sqlite' \) -print0); }

# Copy one database that may be in use, and check the copy. Without a write-ahead log it is read as a file that never changes (db_uri); if a
# program did write to it meanwhile, the copy is made again.
copy_db() { # database, target folder, name
  local try before uri
  for try in 1 2 3 4 5; do
    before="$(stat -f '%Fm %z' "$1")" || return 1
    uri="$(db_uri "$1")"
    rm -f "$2/$3"              # only an earlier try of this loop
    (cd "$2" && sqlite3 -cmd '.timeout 10000' "$uri" ".backup main $3") || return 1
    if [ "${uri%mode=ro}" != "$uri" ] || { [ ! -e "$1-wal" ] && [ "$(stat -f '%Fm %z' "$1")" = "$before" ]; }; then integrity_ok "$2/$3"; return; fi
  done
  return 1
}

is_db() { case "$1" in *.db|*.sqlite) return 0 ;; *) return 1 ;; esac; }

# True while a program has the data folder open.
in_use() { # data folder, live folder, process names
  local dir="$1" live="$2" f p; shift 2
  [ -d "$dir" ] || return 1
  if [ "$(cd "$dir" && pwd -P)" = "$(cd "$live" 2>/dev/null && pwd -P)" ]; then
    for p in "$@"; do if pgrep -x "$p" >/dev/null; then return 0; fi; done
  fi
  for f in "$dir"/*.lock; do
    if [ -f "$f" ] && ! lockf -k -n -s -t 0 "$f" true 2>/dev/null; then return 0; fi
  done
  for f in "$dir"/*.db "$dir"/*.sqlite "$dir"/*-wal; do
    if [ -f "$f" ] && [ -n "$(lsof -t -- "$f" 2>/dev/null)" ]; then return 0; fi
  done
  while IFS= read -r -d '' f; do
    if [ -n "$(lsof -t -- "$dir/$f" 2>/dev/null)" ]; then return 0; fi
  done < <(nested_dbs "$dir")
  return 1
}
