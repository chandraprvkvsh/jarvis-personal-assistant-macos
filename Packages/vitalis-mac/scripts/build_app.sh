#!/bin/bash
# Build the menu bar app as an ad-hoc signed .app bundle (Command Line Tools only, no Xcode).
# Usage: scripts/build_app.sh [--install]   (--install copies it to ~/Applications so permission grants stay attached to one path)
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="0.1.0"
swift build -c release --product VitalisApp
BIN="$(swift build -c release --show-bin-path)/VitalisApp"
APP="build/Vitalis.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Vitalis"
sed "s/__VERSION__/$VERSION/g" scripts/Info.plist.template > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# Safety rule files travel with the program (SwiftPM puts them in a resource bundle next to the binary).
for b in "$(swift build -c release --show-bin-path)"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# Ad hoc signature with a fixed identifier: the other app checks this identifier on the socket.
codesign --force --sign - --identifier dev.local.vitalis-mac "$APP"
codesign --verify --verbose=1 "$APP" 2>&1 | tail -1
if [ "${1:-}" = "--install" ]; then
  mkdir -p "$HOME/Applications"
  rm -rf "$HOME/Applications/Vitalis.app"
  cp -R "$APP" "$HOME/Applications/Vitalis.app"
  echo "installed: ~/Applications/Vitalis.app"
fi
echo "built: $APP"
