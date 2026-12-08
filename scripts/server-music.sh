#!/bin/zsh
# The music conveyor on the core's server (docs/core-on-server.md, «Музыка — конвейер»): the folders under user vera
# (~/vera-data/music: каталог.json, buffer/, buffer/.incoming/), and this Mac's own key that can only READ them —
# core-ssh/music_ed25519 (made here if missing), its forced command scripts/server/vera-music-rsync (root-owned on the
# server). Idempotent. The Mac's end is scripts/music-pull.sh (launchd: scripts/music-pull-schedule.sh).
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
[[ -n "$SERVER" ]] || { print -u2 "ошибка: нет core_server в $DATA/local.json"; exit 2; }
KEY="$DATA/core-ssh/music_ed25519"
mkdir -p "$DATA/core-ssh"
[[ -f "$KEY" ]] || ssh-keygen -q -t ed25519 -N "" -C "vera-mac-music" -f "$KEY"
chmod 600 "$KEY"
scp -q "$REPO/scripts/server/vera-music-rsync" "$SERVER:/usr/local/bin/vera-music-rsync"
ssh -o BatchMode=yes "$SERVER" "set -e; chown root:root /usr/local/bin/vera-music-rsync; chmod 755 /usr/local/bin/vera-music-rsync
  install -d -o vera -g vera -m 700 /home/vera/vera-data/music /home/vera/vera-data/music/buffer /home/vera/vera-data/music/buffer/.incoming
  A=/home/vera/.ssh/authorized_keys; sed -i '/vera-mac-music\$/d' \$A
  echo 'restrict,command=\"/usr/local/bin/vera-music-rsync\" $(cat "$KEY.pub")' >> \$A
  echo готово"
