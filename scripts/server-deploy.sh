#!/bin/zsh
# Vera's core on the owner's server (docs/core-on-server.md): Hermes on the lock's tag and Vera's plugins, under the
# server's user `vera` (its own ~/.hermes; nothing of other users is touched).
#   server-deploy.sh            plugins from this repository → the server's Hermes, linked and enabled; gateway restarted
#   server-deploy.sh --hermes   also switch the server's Hermes to the tag in hermes.lock.json (clone on first run)
#   server-deploy.sh --status   what runs there: Hermes version, plugins, the gateway service
#   server-deploy.sh --now      plugins, restarting the gateway at once (by default it waits, up to 30 min, until the
#                               core is idle — scripts/server/vera-core-idle.py: no call in flight, no one waiting, no cron due)
# The server is the owner's setting `core_server` (ssh target with root, e.g. root@host) in local.json of Vera's data.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
LOCK="$REPO/hermes.lock.json"
lock() { /usr/bin/python3 -c "import json; print(json.load(open('$LOCK'))['$1'])"; }
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
# The core's public address (the owner's tunnel behind Cloudflare Access), if set: the gateway's Webapp listener serves it.
GATEWAY=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_gateway',''))" "$DATA/local.json" 2>/dev/null || true)
[[ -n "$SERVER" ]] || { print -u2 "ошибка: нет core_server в $DATA/local.json"; exit 2; }
TAG=$(lock tag); SOURCE=$(lock source); COMMIT=$(lock commit)
PLUGINS=($(/usr/bin/python3 -c "import json; print(' '.join(json.load(open('$LOCK'))['plugins']))"))
MODE="${1:-plugins}"
WAIT=1800; [[ "$MODE" == "--now" ]] && { WAIT=0; MODE=plugins; }

# Everything on the server runs as vera, with Hermes' own home and the user's systemd.
as_vera() { ssh -o BatchMode=yes "$SERVER" "su - vera -c $(printf '%q' "export HERMES_HOME=\$HOME/.hermes HERMES_RUNTIME_DIR=\$HOME/.hermes/tools UV_NO_CONFIG=1 XDG_RUNTIME_DIR=/run/user/\$(id -u); HERMES=\$HOME/.hermes/hermes-agent/.hermes/bin/hermes; $1")"; }

if [[ "$MODE" == "--status" ]]; then
  as_vera '$HERMES --version | head -1; $HERMES plugins list 2>/dev/null | grep -E "vera-" || true; systemctl --user is-active hermes-gateway 2>/dev/null || true'
  exit 0
fi

if [[ "$MODE" == "--hermes" ]]; then
  print "→ Hermes $TAG на $SERVER"
  as_vera "set -e; C=\$HERMES_HOME/hermes-agent
    if [[ ! -d \$C/.git ]]; then git clone --quiet --filter=blob:none --branch $TAG $SOURCE \$C 2>/dev/null
    else [[ -z \"\$(git -C \$C status --porcelain)\" ]] || { echo 'ошибка: в checkout есть локальные правки — ядро Hermes не правим' >&2; exit 1; }
         git -C \$C fetch --quiet --tags origin; git -C \$C -c advice.detachedHead=false checkout --quiet $TAG; fi
    [[ \$(git -C \$C rev-parse HEAD) == $COMMIT ]] || { echo 'ошибка: коммит тега не совпал с замком' >&2; exit 1; }
    cd \$C && bash setup-hermes.sh --runtime-only > \$HOME/setup.log 2>&1 || { tail -20 \$HOME/setup.log; exit 1; }
    \$HERMES config set --force cli.expose_on_path false >/dev/null 2>&1 || true
    \$HERMES --version | head -1"
fi

print "→ плагины: ${PLUGINS[*]}"
ssh -o BatchMode=yes "$SERVER" "install -d -o vera -g vera /home/vera/vera"
rsync -a --delete --exclude '__pycache__' --exclude '*.pyc' --exclude '.pytest_cache' --exclude 'tests' \
  --chown=vera:vera "$REPO/hermes-plugin/" "$SERVER:/home/vera/vera/hermes-plugin/"
rsync -a --chown=vera:vera "$REPO/scripts/server/vera-core-idle.py" "$REPO/scripts/server/vera-otkliki.py" "$SERVER:/home/vera/vera/"
# Cron gates live where Hermes allows a cron's script: $HERMES_HOME/scripts.
rsync -a --chown=vera:vera --mkpath "$REPO/scripts/server/otkliki-gate.py" "$SERVER:/home/vera/.hermes/scripts/"
as_vera "set -e; mkdir -p \$HERMES_HOME/plugins
  # Ours that are gone or renamed (vera-browser → vera-mac): off and unlinked, or they would register the same tools twice.
  for l in \$HERMES_HOME/plugins/vera-*; do
    n=\$(basename \$l); [[ -L \$l ]] || continue
    case ' ${PLUGINS[*]} ' in *\" \$n \"*) ;; *) \$HERMES plugins disable \$n >/dev/null 2>&1 || true; rm -f \$l \$HERMES_HOME/.vera-plugin-\$n; echo \"убран плагин \$n\";; esac
  done
  for p in ${PLUGINS[*]}; do
    ln -sfn \$HOME/vera/hermes-plugin/\$p \$HERMES_HOME/plugins/\$p
    [[ -f \$HERMES_HOME/.vera-plugin-\$p ]] || { \$HERMES plugins enable \$p >/dev/null 2>&1 && touch \$HERMES_HOME/.vera-plugin-\$p; }
  done
  # The Mac and iPhone dial the gateway itself (its Webapp listener on 127.0.0.1:9120, behind the owner's tunnel and
  # Cloudflare Access; docs/core-on-server.md stage 5), signed in by Hermes' session-token provider. Not the separate hermes serve:
  # it holds none of the gateway's sessions. The browser is the Mac's: vera-mac relays 127.0.0.1:9333 over the Mac's own gateway connection.
  if [[ -n '$GATEWAY' && -s \$HERMES_HOME/dashboard-session.token ]]; then
    D=\$HOME/.config/systemd/user/hermes-gateway.service.d; mkdir -p \$D
    printf '[Service]\\nEnvironment=HERMES_DASHBOARD_SESSION_TOKEN=file:%%h/.hermes/dashboard-session.token\\n' > \$D/webapp.conf
    systemctl --user daemon-reload
    \$HERMES config set webapp.host 127.0.0.1 >/dev/null; \$HERMES config set webapp.port 9120 >/dev/null
    \$HERMES config set webapp.public_url https://$GATEWAY >/dev/null; \$HERMES config set webapp.enabled true >/dev/null
  fi
  \$HERMES config set browser.cdp_url http://127.0.0.1:9333 >/dev/null
  # Not in the middle of someone's work: a restart cuts the running turns, crons and the browser (2026-11-30 it did).
  if (( $WAIT > 0 )); then python3 \$HOME/vera/vera-core-idle.py --wait $WAIT || { echo 'шлюз не перезапущен: ядро занято (--now — сразу)'; exit 1; }; fi
  systemctl --user is-active --quiet hermes-gateway 2>/dev/null && systemctl --user restart hermes-gateway || true
  echo готово"
