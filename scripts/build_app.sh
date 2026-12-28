#!/bin/bash
# Build the menu bar app as a signed .app bundle (Command Line Tools only, no Xcode).
# Usage: scripts/build_app.sh [--install]   (--install also runs scripts/install_app.sh: backup first, then ~/Applications,
# so macOS permission grants stay attached to one path)
#        scripts/build_app.sh --with-test-doors     the bundle of the e2e scripts, with control socket and test mode, in
# build.noindex/with-test-doors/. It cannot be installed: install_app.sh refuses it.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION="0.2.0"
. scripts/data_lib.sh
# A *.noindex folder keeps the build output out of Spotlight: only the installed Jarvis should be found.
APP="build.noindex/Jarvis.app"
unset JARVIS_TEST_DOORS              # one that was left in the shell must not open them
case "${1:-}" in
  --with-test-doors) export JARVIS_TEST_DOORS=1; APP="build.noindex/with-test-doors/Jarvis.app" ;;
  ""|--install) ;;
  *) die "unknown option $1" ;;
esac
swift build -c release --product JarvisApp
BIN="$(swift build -c release --show-bin-path)/JarvisApp"
if [ -z "${JARVIS_TEST_DOORS:-}" ] && has_test_doors "$BIN"; then die "the control socket is in this build; nothing was made"; fi
if [ -n "${JARVIS_TEST_DOORS:-}" ] && ! has_test_doors "$BIN"; then die "the control socket is missing in this build; nothing was made"; fi
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Jarvis"
strip -S "$APP/Contents/MacOS/Jarvis" 2>/dev/null     # no debug entries: they hold the paths of the folder it was built in
sed "s/__VERSION__/$VERSION/g" scripts/Info.plist.template > "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
scripts/make_icns.sh "$APP/Contents/Resources/AppIcon.icns"
# Rule files of the packages travel with the program (SwiftPM puts them in resource bundles next to the binary).
for b in "$(swift build -c release --show-bin-path)"/*.bundle; do [ -e "$b" ] && cp -R "$b" "$APP/Contents/Resources/"; done
# "Back up my data" runs the project's own backup script.
cp scripts/backup_data.sh scripts/data_lib.sh "$APP/Contents/Resources/"
# The neural voice: only our own script. Its Python environment and the model stay outside (Tools/kokoro_voice/README.md).
cp Tools/kokoro_voice/kokoro_helper.py "$APP/Contents/Resources/"
scripts/sign_app.sh "$APP"
if [ "${1:-}" = "--install" ]; then
  scripts/install_app.sh "$APP"
fi
echo "built: $APP"
