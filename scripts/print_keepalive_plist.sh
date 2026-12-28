#!/bin/bash
# Prints a launchd job that would start Jarvis at login and again after a crash. It writes no file and loads nothing: whether to use it is
# up to you (docs/USING_JARVIS.md).
# Usage: scripts/print_keepalive_plist.sh [path/to/Jarvis.app]
set -euo pipefail
APP="${1:-$HOME/Applications/Jarvis.app}"
case "$APP" in /*) ;; *) echo "give the full path of the app" >&2; exit 2;; esac
case "$APP" in *[\<\>\&]*) echo "that path cannot be written into a plist" >&2; exit 2;; esac
cat <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>dev.local.jarvis-reminder.keepalive</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/Jarvis</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict>
</plist>
PLIST
