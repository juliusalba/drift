#!/bin/zsh
# Keep DriftBar running (issue #17).
#
#   ./launch-agent.sh install   start DriftBar at login and restart it if it crashes
#   ./launch-agent.sh remove    stop managing it (DriftBar keeps running until you quit it)
#   ./launch-agent.sh restart   restart the installed copy
#
# KeepAlive restarts DriftBar only when it exits abnormally (a crash or a kill). Quitting
# from the menu is a clean exit, so it stays closed until the next login. The agent
# replaces the old "DriftBar" login item, so there is one way it starts.
set -e
LABEL=com.drift.bar.agent
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP=/Applications/DriftBar.app
DOMAIN="gui/$(id -u)"

case ${1:-install} in
  install)
    [[ -x $APP/Contents/MacOS/DriftBar ]] || { echo "no $APP; build it with ./dev-relaunch.sh first"; exit 1; }
    mkdir -p "$HOME/Library/LaunchAgents"
    cat > "$PLIST" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/DriftBar</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ThrottleInterval</key><integer>10</integer>
  <key>ProcessType</key><string>Interactive</string>
  <key>LimitLoadToSessionType</key><string>Aqua</string>
</dict></plist>
PL
    # The old login item would start a second copy (the app's own check would close it).
    osascript -e 'tell application "System Events" to delete (every login item whose name is "DriftBar")' >/dev/null 2>&1 || true
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    pkill -f "$APP/Contents/MacOS/DriftBar" 2>/dev/null || true
    for i in {1..20}; do pgrep -f "$APP/Contents/MacOS/DriftBar" >/dev/null || break; sleep 0.25; done
    for i in 1 2 3 4 5; do launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null && break; sleep 1; done
    launchctl print "$DOMAIN/$LABEL" >/dev/null && echo "DriftBar is managed by launchd ($LABEL)" ;;
  remove)
    launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
    rm -f "$PLIST"; echo "removed $LABEL" ;;
  restart)
    launchctl kickstart -k "$DOMAIN/$LABEL" ;;
  *) sed -n '2,12p' "$0"; exit 1 ;;
esac
