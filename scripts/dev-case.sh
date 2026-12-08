#!/bin/zsh
# The case whose executor is Claude (docs/cases.md): «Развитие Веры» (vera-dev) — a case can be named for another of
# Claude's cases. Its state is kept on this Mac in Vera's data (dev-case.json, <case>-case.json — what is proposed, in
# work, waits for an answer) and published to the core, where the board's «Дела» reads it (plugin vera-cases); the
# owner's answers come back from the core's answers.jsonl. A <case>-projects.md beside it goes along as projects.md.
#   dev-case.sh [vera-dev|video] push      the case's json → the core's cases/<id>/state.json («updated» set to now)
#   dev-case.sh [vera-dev|video] answers   the owner's answers so far (one JSON line each: t, ask, choice)
set -euo pipefail
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
CASE=vera-dev
[[ "${1:-}" == (vera-dev|video) ]] && { CASE=$1; shift; }
SRC="$DATA/$([[ $CASE == vera-dev ]] && print dev-case.json || print $CASE-case.json)"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json")
[[ -n "$SERVER" ]] || { print "нет core_server в local.json"; exit 1; }
DIR="/home/vera/vera-data/cases/$CASE"
case "${1:-}" in
  push)
    tmp=$(mktemp)
    /usr/bin/python3 - "$SRC" "$tmp" <<'PY'
import json, sys, time
st = json.load(open(sys.argv[1]))
st["updated"] = time.time()
json.dump(st, open(sys.argv[2], "w"), ensure_ascii=False, indent=1)
PY
    ssh -o BatchMode=yes "$SERVER" "install -d -o vera -g vera -m 700 $DIR"
    scp -q "$tmp" "$SERVER:$DIR/state.json.tmp"
    ssh -o BatchMode=yes "$SERVER" "chown vera:vera $DIR/state.json.tmp && mv $DIR/state.json.tmp $DIR/state.json"
    # The case's own notes beside it (the video projects' опоры), if there are any on this Mac.
    NOTES="$DATA/$CASE-projects.md"
    if [[ -f "$NOTES" ]]; then
      scp -q "$NOTES" "$SERVER:$DIR/projects.md.tmp"
      ssh -o BatchMode=yes "$SERVER" "chown vera:vera $DIR/projects.md.tmp && mv $DIR/projects.md.tmp $DIR/projects.md"
    fi
    rm -f "$tmp"; print "выложено: $(/usr/bin/python3 -c "import json,sys; print(len(json.load(open(sys.argv[1])).get('asks',[])))" "$SRC") вопросов" ;;
  answers)
    ssh -o BatchMode=yes "$SERVER" "cat $DIR/answers.jsonl 2>/dev/null || true" ;;
  *) print "dev-case.sh [vera-dev|video] push | answers"; exit 1 ;;
esac
