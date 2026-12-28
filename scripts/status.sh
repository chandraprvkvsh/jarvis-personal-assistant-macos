#!/bin/bash
# What is installed, running and configured. Never prints the key and never sends it; contacts only this machine or the private network,
# by the same rule as the app (Sources/JarvisLLM/LLMConfig.swift isLocal), so a public endpoint is named refused and not touched.
# Usage: scripts/status.sh
set +x
set -uo pipefail
APP="$HOME/Applications/Jarvis.app"
ENVF="${JARVIS_ENV_FILE:-$HOME/.config/local-llm/local-llm.env}"
DATA="$HOME/Library/Application Support/JarvisReminder"
if [ -d "$APP" ]; then echo "app: $APP"; codesign -dvv "$APP" 2>&1 | grep -E '^(Authority|Signature)=' || true
  if codesign -d -r- "$APP" 2>&1 | grep -q 'designated => cdhash'; then echo "signing: ad hoc, so the next build loses the macOS permissions (docs/SIGNING.md)"; fi
  echo "certificates named Jarvis Local Signing: $(security find-identity -p codesigning 2>/dev/null | grep '"Jarvis Local Signing"' | awk '{print $2}' | sort -u | grep -c .)"
else echo "app: not installed (scripts/build_app.sh --install)"; fi
if pgrep -x Jarvis >/dev/null; then echo "running: yes"; else echo "running: no"; fi
if [ -f "$DATA/jarvis.db" ]; then echo "data: $DATA"; else echo "data: none yet"; fi
[ -f "$ENVF" ] || { echo "model: no settings file at $ENVF (rules only)"; exit 0; }
val() { sed -nE "s/^[[:space:]]*(export )?$1[[:space:]]*=[[:space:]]*//p" "$ENVF" | tail -1 | tr -d "\"'\r" | sed 's/[[:space:]]*$//'; }
for k in LOCAL_LLM_BASE_URL LOCAL_LLM_API_KEY LOCAL_LLM_MODEL; do
  [ -n "$(val $k)" ] || { echo "model: $k is missing in $ENVF (rules only)"; exit 0; }
done
url="$(val LOCAL_LLM_BASE_URL)"
# No leading zeros: curl reads 010.0.0.1 as octal, which is a public address.
o='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
host="localhost|127\.$o\.$o\.$o|10\.$o\.$o\.$o|192\.168\.$o\.$o|172\.(1[6-9]|2[0-9]|3[01])\.$o\.$o|\[::1\]|\[f[cd][0-9a-f]{2}:[0-9a-f:]*\]|([a-z0-9-]+\.)+local"
re="^https?://($host)(:[0-9]+)?(/[^@]*)?$"
shopt -s nocasematch
[[ "$url" =~ $re ]] || { echo "model: the endpoint is not on this machine or the private network; Jarvis refuses it (rules only)"; exit 0; }
# No key, no redirects, no proxy, no curlrc, no URL patterns.
code="$(curl -q -g -s -o /dev/null -w '%{http_code}' --noproxy '*' --max-time 3 "${url%/}/models")"
if [ "$code" = 000 ]; then echo "model: configured, server NOT reachable"; else echo "model: configured, server answers (HTTP $code; key not checked)"; fi
