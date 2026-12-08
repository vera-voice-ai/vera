#!/bin/zsh
# Vera's public site on the core's server (docs/public.md): the static pages plugin vera-public writes
# (~vera/vera-data/public/site), served on the loopback by the user service vera-site, and published through the
# core's own Cloudflare tunnel (vera-tunnel: one host more in its ingress, and its DNS record). Idempotent; run after
# scripts/server-deploy.sh has put the plugin there.
#   server-public.sh <host>      e.g. vera-ai.example.space — the site's address (the owner's domain, not in the repo)
# Restarting the tunnel drops the Mac's and the phone's link for a few seconds (they come back by themselves); the
# turns running in the gateway are not touched.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
HOST="${1:?адрес сайта, например vera-ai.example.space}"
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
[[ -n "$SERVER" ]] || { print -u2 "ошибка: нет core_server в $DATA/local.json"; exit 2; }
scp -q "$REPO/scripts/server/vera-public-setup.sh" "$SERVER:/tmp/vera-public-setup.sh"
ssh -o BatchMode=yes "$SERVER" "set -e; install -o vera -g vera -m 755 /tmp/vera-public-setup.sh /home/vera/vera/vera-public-setup.sh
  rm -f /tmp/vera-public-setup.sh
  su - vera -c '/home/vera/vera/vera-public-setup.sh $HOST 9130'
  su - vera -c 'export XDG_RUNTIME_DIR=/run/user/\$(id -u); systemctl --user restart vera-tunnel; sleep 4; systemctl --user is-active vera-tunnel'"
print "→ https://$HOST: $(curl -s -o /dev/null -w '%{http_code}' --max-time 20 "https://$HOST/" || true)"
