#!/bin/zsh
# Nightly backup of Vera's core (docs/core-on-server.md) to this Mac: everything Hermes keeps on the server under the
# user `vera` — memory, sessions, skills, cron, keys — plus Vera's data for the plugins and the tunnel's credentials.
# Not the programs (Hermes' code, its Python and tools), caches, installs or logs: those come back from the lock.
#   core-backup.sh            take today's snapshot (SQLite databases copied consistently on the server first)
#   core-backup.sh --status   the snapshots and their sizes
# Snapshots: <Vera data>/backups/core/<YYYY-MM-DD>/ (hard links to the previous one for unchanged files), the last 14
# kept; `latest` points at the newest; `last.json` — when and how it went (the board shows it). Folder 0700: keys inside.
# The server: `core_server` in local.json (root over ssh, the owner's key) — only this script uses it, never Vera.
set -euo pipefail
setopt null_glob
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
DEST="$DATA/backups/core"
KEEP=14
# A transfer cut by sleep or a dropped network must fail, not hang till morning: keep-alives and an I/O timeout.
SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=20 -o ServerAliveInterval=30 -o ServerAliveCountMax=4)
RSYNC_OPTS=(--timeout=300 -e "ssh ${SSH_OPTS[*]}")
[[ -n "$SERVER" ]] || { print -u2 "ошибка: нет core_server в $DATA/local.json"; exit 2; }
mkdir -p "$DEST"; chmod 700 "$DATA/backups" "$DEST" 2>/dev/null || true

if [[ "${1:-}" == "--status" ]]; then
  for d in "$DEST"/20??-??-??(/N); do print -r -- "${d:t}  $(du -sh "$d" | cut -f1)"; done
  [[ -f "$DEST/last.json" ]] && cat "$DEST/last.json"
  exit 0
fi

status() { /usr/bin/python3 - "$DEST/last.json" "$1" "$2" "${3:-0}" <<'PY'
import json, sys, time
path, ok, note, size = sys.argv[1], sys.argv[2] == "ok", sys.argv[3], int(sys.argv[4])
json.dump({"ok": ok, "at": time.time(), "note": note, "bytes": size}, open(path, "w"), ensure_ascii=False)
PY
}
trap 'status fail "бэкап прервался"' ERR

# 1. On the server: consistent copies of the SQLite databases (the gateway keeps writing them).
ssh "${SSH_OPTS[@]}" "$SERVER" 'su - vera -c "set -e; S=\$HOME/.backup-staging; rm -rf \$S; mkdir -p \$S; chmod 700 \$S
  PY=\$(ls -d \$HOME/.hermes/tools/python-*/bin/python3 | head -1)
  for db in \$HOME/.hermes/*.db; do \$PY -I -c \"import sqlite3,sys; s=sqlite3.connect(sys.argv[1]); d=sqlite3.connect(sys.argv[2]); s.backup(d); d.close(); s.close()\" \$db \$S/\$(basename \$db); done"'

# 2. Pull, today's folder hard-linked to the previous snapshot.
TODAY=$(date +%F)
snaps=("$DEST"/20??-??-??(/N))
PREV=""; for d in $snaps; do [[ "${d:t}" != "$TODAY" ]] && PREV="$d"; done
mkdir -p "$DEST/$TODAY"
LINK=(); [[ -n "$PREV" ]] && LINK=(--link-dest="$PREV/hermes")
rsync -a --delete "${RSYNC_OPTS[@]}" "${LINK[@]}" \
  --exclude '/hermes-agent/' --exclude '/tools/' --exclude '/installs/' --exclude '/cache/' --exclude '/lsp/' \
  --exclude '/logs/' --exclude '/audio_cache/' --exclude '/image_cache/' --exclude '/plugins/' \
  --exclude 'models_dev_cache*' --exclude 'provider_models_cache*' --exclude '*.lock' --exclude '*.sock' \
  --exclude '/gateway.pid' --exclude '*.db' --exclude '*.db-wal' --exclude '*.db-shm' --exclude '__pycache__/' \
  "$SERVER:/home/vera/.hermes/" "$DEST/$TODAY/hermes/"
rsync -a "${RSYNC_OPTS[@]}" "$SERVER:/home/vera/.backup-staging/" "$DEST/$TODAY/hermes/"
# The music buffer is music on its way to this Mac (scripts/music-pull.sh), not the core's state: not backed up.
for part in vera-data .cloudflared .config; do
  rsync -a --delete "${RSYNC_OPTS[@]}" --exclude '/music/buffer/' "$SERVER:/home/vera/$part/" "$DEST/$TODAY/${part#.}/"
done
ssh "${SSH_OPTS[@]}" "$SERVER" 'rm -rf /home/vera/.backup-staging'
ln -sfn "$TODAY" "$DEST/latest"

# 3. Keep the last $KEEP snapshots.
snaps=("$DEST"/20??-??-??(/N))
(( ${#snaps} > KEEP )) && for old in ${snaps[1,$(( ${#snaps} - KEEP ))]}; do rm -rf -- "${old:?}"; done
SIZE=$(du -sk "$DEST/$TODAY" | cut -f1)
status ok "снимок $TODAY" $((SIZE * 1024))
print "бэкап ядра: $DEST/$TODAY ($(du -sh "$DEST/$TODAY" | cut -f1))"
