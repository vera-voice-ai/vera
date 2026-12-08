#!/bin/zsh
# The music conveyor's Mac end (scripts/music-pull.sh) as a launchd agent of this user: every 10 minutes while the Mac
# is awake, and at once after it wakes (a missed interval runs on wake).
#   music-pull-schedule.sh install | remove | status
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="space.vera.v03.music-pull"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Application Support/Vera03/music-pull.log"
case "${1:-status}" in
  install)
    mkdir -p "$(dirname "$LOG")" "$(dirname "$PLIST")"
    /usr/bin/python3 - "$PLIST" "$LABEL" "$REPO/scripts/music-pull.sh" "$LOG" <<'PY'
import plistlib, sys
path, label, script, log = sys.argv[1:]
plistlib.dump({"Label": label, "ProgramArguments": ["/bin/zsh", script], "StartInterval": 600, "RunAtLoad": True,
               "StandardOutPath": log, "StandardErrorPath": log, "ProcessType": "Background"}, open(path, "wb"))
PY
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    print "музыка с сервера — каждые 10 минут (журнал: $LOG)";;
  remove)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true; rm -f "$PLIST"; print "снято";;
  status)
    launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null | grep -E 'state|last exit' || print "не установлен";;
esac
