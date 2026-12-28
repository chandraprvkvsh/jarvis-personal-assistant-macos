#!/bin/bash
# Make AppIcon.icns. Uses your own picture if there is one (JARVIS_ICON, or ~/.config/jarvis/icon.png; kept outside the repository),
# otherwise the app's own mark from make_icon.swift.
# Usage: scripts/make_icns.sh OUT.icns
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$1"
WORK="$(mktemp -d /tmp/jarvis-icon-XXXXXX)"; trap 'rm -rf "$WORK"' EXIT
SRC="${JARVIS_ICON:-$HOME/.config/jarvis/icon.png}"
if [ -f "$SRC" ] && [ "$(file -b --mime-type "$SRC")" = "image/png" ]; then
  echo "icon: your picture $SRC"
else
  [ ! -e "$SRC" ] || echo "warning: $SRC is not a PNG file; using the built-in icon" >&2
  SRC="$WORK/mark.png"; swift "$HERE/make_icon.swift" "$SRC"
fi
SET="$WORK/AppIcon.iconset"; mkdir "$SET"
for s in 16 32 128 256 512; do
  sips -s format png -z $s $s "$SRC" --out "$SET/icon_${s}x${s}.png" >/dev/null
  sips -s format png -z $((s*2)) $((s*2)) "$SRC" --out "$SET/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o "$OUT"
