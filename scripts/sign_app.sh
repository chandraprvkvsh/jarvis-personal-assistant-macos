#!/bin/bash
# Sign a built Jarvis.app: with your own certificate "Jarvis Local Signing" and the hardened runtime when the keychain has it, else ad hoc.
# You make the certificate (docs/SIGNING.md); this script only looks for its name and never changes a keychain.
# Under the hardened runtime Jarvis needs one entitlement, the microphone. Speech recognition, the local network and starting its Python voice
# helper need none (the helper is a program of its own, not code loaded into Jarvis).
# Usage: scripts/sign_app.sh APP
set -euo pipefail
APP="${1:?usage: sign_app.sh APP}"
HERE="$(cd "$(dirname "$0")" && pwd)"
ID="dev.local.jarvis-reminder"; NAME="Jarvis Local Signing"
# Without -v: a certificate of one's own is listed as not trusted, and signs all the same. Exact name, by fingerprint.
# A build with test doors never gets it: to macOS it would be your Jarvis, with your microphone and speech permissions.
CERT=""
[ -n "${JARVIS_TEST_DOORS:-}" ] || CERT="$(security find-identity -p codesigning 2>/dev/null | awk -v n="\"$NAME\"" 'index($0, n) && $2 ~ /^[0-9A-F]+$/ && length($2) == 40 { print $2 }' | sort -u)"
# Two of that name are two identities: signing with the other one would lose the permissions.
[ "$(printf '%s\n' "$CERT" | grep -c .)" -le 1 ] || { echo "error: more than one certificate is named \"$NAME\". Keep the one you signed with before (Keychain Access), then build again" >&2; exit 2; }
if [ -n "$CERT" ]; then
  codesign --force --sign "$CERT" --identifier "$ID" --options runtime --timestamp=none --entitlements "$HERE/Jarvis.entitlements" "$APP"
  echo "signed: $NAME, hardened runtime"
else
  # A stable identifier plus a fixed install path is all that macOS can remember here, and a new build is still a new program to it.
  codesign --force --sign - --identifier "$ID" "$APP"
  if [ -n "${JARVIS_TEST_DOORS:-}" ]; then echo "signed: ad hoc, a test build never gets the certificate"
  else echo "WARNING: no certificate named \"$NAME\", so this build is signed ad hoc, without the hardened runtime. macOS will ask for the permissions again after each install. See docs/SIGNING.md." >&2; fi
fi
codesign --verify --strict --verbose=1 "$APP" 2>&1 | tail -1
