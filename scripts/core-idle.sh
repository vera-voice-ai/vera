#!/bin/zsh
# Is Vera's core busy (scripts/server/vera-core-idle.py on the server)? Before restarting Vera on this Mac — its window
# carries the browser Hermes may be working in — or the core's gateway.
#   core-idle.sh            what keeps it busy; exit 0 — idle, 1 — busy
#   core-idle.sh --wait N   wait up to N seconds for idle
set -uo pipefail
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json")
[[ -n "$SERVER" ]] || { print "нет core_server в local.json"; exit 1; }
ssh -o BatchMode=yes "$SERVER" "su - vera -c 'HERMES_HOME=\$HOME/.hermes python3 \$HOME/vera/vera-core-idle.py $*'"
