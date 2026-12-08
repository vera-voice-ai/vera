#!/bin/zsh
# The music conveyor's Mac end (docs/core-on-server.md, «Музыка — конвейер»): Hermes downloads on the server into a
# small buffer, this Mac takes what is finished and the server forgets it. The Mac is the library; the server only a
# waystation (its disk is small: the buffer stays under 3 GB — the downloader's rule, the skill soulseek-music).
#
# On the server, user vera: ~/vera-data/music/
#   каталог.json      the catalog (what is wanted, what came, `local` — the file's path in the library: музыка/<name>)
#   buffer/<name>     finished files, named as they will lie in the library
#   buffer/.incoming/ what is still downloading (never taken)
# Here: <Vera data>/hermes/workspace/soulseek/музыка/<name> and the catalog next to it (the phone's sync reads both).
#
# Transport: rsync over SSH with this Mac's own key core-ssh/music_ed25519, which on the server can do nothing but rsync
# inside ~/vera-data/music (rrsync). `--remove-source-files`: the server deletes a file only after it arrived whole.
#   music-pull.sh            take what is ready (run by the launchd agent, scripts/music-pull-schedule.sh)
#   music-pull.sh --status   what the last run did
set -uo pipefail
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
LIB="$DATA/hermes/workspace/soulseek"
STATUS="$DATA/music-pull.json"
KEYDIR="$DATA/core-ssh"
[[ "${1:-}" == "--status" ]] && { cat "$STATUS" 2>/dev/null || print "ещё не запускался"; exit 0; }
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
[[ -n "$SERVER" && -f "$KEYDIR/music_ed25519" ]] || exit 0
HOST="vera@${SERVER##*@}"
SSH="ssh -i '$KEYDIR/music_ed25519' -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=4 -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile='$KEYDIR/known_hosts'"
RSYNC=(/usr/bin/rsync --timeout=300 -e "$SSH")
mkdir -p "$LIB/музыка"

status() { /usr/bin/python3 - "$STATUS" "$@" <<'PY'
import json, sys, time
path, ok, files, size, left_files, left_size, note = sys.argv[1:]
json.dump({"ok": ok == "ok", "at": time.time(), "files": int(files), "bytes": int(size),
           "buffer_files": int(left_files), "buffer_bytes": int(left_size), "note": note}, open(path, "w"), ensure_ascii=False)
PY
}
# What waits in the buffer: files (not the hidden .incoming) and their bytes.
buffer() {
  "${RSYNC[@]}" --list-only -r --exclude '.*' "$HOST:buffer/" 2>/dev/null \
    | awk '$1 !~ /^d/ { gsub(/,/, "", $2); n++; s += $2 } END { printf "%d %d\n", n, s }'
}

before=$(buffer) || { status fail 0 0 0 0 "сервер не ответил"; exit 0; }
[[ -n "$before" ]] || { status fail 0 0 0 0 "сервер не ответил"; exit 0; }
log=$(mktemp)
"${RSYNC[@]}" -rt --partial-dir=.rsync-partial --remove-source-files --exclude '.*' --out-format='%l %n' \
  "$HOST:buffer/" "$LIB/музыка/" >"$log" 2>&1
rc=$?
# Only files count (a line per item: «<bytes> <name>»; directories end with /).
files=$(awk '$1 ~ /^[0-9]+$/ && $NF !~ /\/$/ { n++ } END { print n+0 }' "$log")
size=$(awk '$1 ~ /^[0-9]+$/ && $NF !~ /\/$/ { s += $1 } END { printf "%d", s }' "$log")
# The catalog follows the files (the phone's sync and the board read it here); only when the server has one.
"${RSYNC[@]}" -t "$HOST:каталог.json" "$LIB/каталог.json" >/dev/null 2>&1 || true
after=$(buffer); after=${after:-"0 0"}
if (( rc == 0 )); then
  status ok "$files" "$size" ${=after} "забрано $files"
  (( files > 0 )) && print -r -- "$(date '+%F %T') музыка: забрано $files ($(( size / 1048576 )) МБ), в буфере осталось ${after%% *}"
else
  status fail "$files" "$size" ${=after} "rsync: код $rc — $(tail -1 "$log" | cut -c1-120)"
  print -r -- "$(date '+%F %T') музыка: не забрал (код $rc): $(tail -1 "$log")"
fi
rm -f "$log"
