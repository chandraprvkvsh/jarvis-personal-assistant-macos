# Sourced by every e2e script, before anything is started: a test must never reach the user's data, the installed apps or the live Vitalis.
# isolate DIR            own suite folder (sockets, switches, snapshots) under the script's temp folder
# check_isolated PID     a started process has no file or socket of the real suite open; ends the script otherwise
isolate() {
  case "$1" in /tmp/?*) ;; *) echo "refusing to run: $1 is not a temp folder"; exit 2;; esac
  export JARVIS_SUITE_HOME="$1/sup" JARVIS_NO_LAUNCH=1
  mkdir -p "$JARVIS_SUITE_HOME"
}
check_isolated() {
  [ -n "$1" ] || { echo "ISOLATION: no process to check"; exit 2; }
  if lsof -nP -p "$1" 2>/dev/null | grep -E "Library/Application Support/(JarvisReminder|VitalisMac|Vitalis)"; then
    echo "ISOLATION FAILED: process $1 has real data open; stopping it"; kill "$1"; exit 2
  fi
}
