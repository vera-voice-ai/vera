#!/bin/zsh
# The nightly backup of Vera's core (scripts/core-backup.sh) as a launchd agent of this user: every day at 04:10, or
# as soon as the Mac wakes if it slept through it (launchd runs a missed calendar job on wake).
#   core-backup-schedule.sh install | remove | status
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
LABEL="space.vera.v03.core-backup"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Application Support/Vera03/backups/core-backup.log"
case "${1:-status}" in
  install)
    mkdir -p "$(dirname "$LOG")" "$(dirname "$PLIST")"
    /usr/bin/python3 - "$PLIST" "$LABEL" "$REPO/scripts/core-backup.sh" "$LOG" <<'PY'
import plistlib, sys
path, label, script, log = sys.argv[1:]
plistlib.dump({"Label": label, "ProgramArguments": ["/bin/zsh", script],
               "StartCalendarInterval": {"Hour": 4, "Minute": 10},
               "StandardOutPath": log, "StandardErrorPath": log, "ProcessType": "Background"}, open(path, "wb"))
PY
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
    launchctl bootstrap "gui/$(id -u)" "$PLIST"
    print "бэкап ядра — каждую ночь в 04:10 (журнал: $LOG)";;
  remove)
    launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true; rm -f "$PLIST"; print "снято";;
  status)
    launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null | grep -E 'state|last exit' || print "не установлен";;
esac
