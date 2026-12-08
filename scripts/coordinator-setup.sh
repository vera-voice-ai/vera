#!/bin/zsh
# Координатор Веры — бот Telegram на Маке, за которым Claude Code (docs/coordinator.md).
#   coordinator-setup.sh            всё по порядку: токен (если нет) → Hermes Веры → группа → служба
#   coordinator-setup.sh token      токен бота координатора — вводит владелец (скрытый ввод), в config.json 0600
#   coordinator-setup.sh core       Hermes Веры на сервере: принимать сообщения ботов с @упоминанием (telegram.allow_bots)
#   coordinator-setup.sh bind       запомнить группу и владельца по первому сообщению с @ботом
#   coordinator-setup.sh install | remove | status    служба launchd space.vera.v03.coordinator
set -euo pipefail
REPO=${0:A:h:h}
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
DIR="$DATA/coordinator"
CFG="$DIR/config.json"
LABEL="space.vera.v03.coordinator"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BOT="$REPO/scripts/coordinator/bot.py"
mkdir -p "$DIR"; chmod 700 "$DIR"

token() {
  print "Токен бота координатора из @BotFather (ввод не виден):"
  read -rs TOKEN; print
  [[ "$TOKEN" == <->:* ]] || { print -u2 "это не похоже на токен бота"; exit 1; }
  # Claude Code владельца — путь запоминается здесь, при настройке (служба launchd PATH не наследует).
  CLAUDE=$(command -v claude || true)
  [[ -x "$CLAUDE" ]] || { print -u2 "не найден claude (Claude Code) — поставь его и повтори"; exit 1; }
  TOKEN="$TOKEN" /usr/bin/python3 -I - "$CFG" "$CLAUDE" <<'PY'
import json, os, sys, urllib.request
path, claude = sys.argv[1:]
cfg = json.load(open(path)) if os.path.exists(path) else {}
cfg.update(token=os.environ["TOKEN"], claude=claude)
me = json.load(urllib.request.urlopen(f"https://api.telegram.org/bot{cfg['token']}/getMe", timeout=20))["result"]
cfg["bot"] = me["username"]
fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f: json.dump(cfg, f, ensure_ascii=False, indent=1)
print(f"бот @{me['username']} принят")
PY
}

core() {
  SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json")
  [[ -n "$SERVER" ]] || { print -u2 "нет core_server в local.json"; exit 2; }
  # Сообщения других ботов — только с @упоминанием бота Веры; от петли — свой предохранитель Hermes (bot_loop_guard).
  ssh -o BatchMode=yes "$SERVER" "su - vera -c $(printf '%q' 'export HERMES_HOME=$HOME/.hermes; H=$HOME/.hermes/hermes-agent/.hermes/bin/hermes
    $H config set telegram.allow_bots mentions >/dev/null && $H config set telegram.bots_require_mention true >/dev/null &&
    $H config set telegram.exclusive_bot_mentions true >/dev/null && echo "Hermes Веры: боты — по @упоминанию"')"
  print "→ перезапуск шлюза ядра, когда оно свободно"
  "$REPO/scripts/server-deploy.sh"
}

agent() {
  case "$1" in
    install)
      [[ -f "$CFG" ]] && /usr/bin/python3 -c "import json,sys; c=json.load(open(sys.argv[1])); sys.exit(0 if c.get('chat_id') else 1)" "$CFG" \
        || { print -u2 "сначала token и bind"; exit 1; }
      /usr/bin/python3 - "$PLIST" "$LABEL" "$BOT" "$DIR/bot.log" <<'PY'
import plistlib, sys
path, label, bot, log = sys.argv[1:]
plistlib.dump({"Label": label, "ProgramArguments": ["/usr/bin/python3", "-I", bot, "run"], "RunAtLoad": True,
               "KeepAlive": True, "ThrottleInterval": 30, "StandardOutPath": log, "StandardErrorPath": log,
               "ProcessType": "Interactive"}, open(path, "wb"))
PY
      launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
      launchctl bootstrap "gui/$(id -u)" "$PLIST"
      print "координатор запущен (журнал: $DIR/bot.log)";;
    remove) launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true; rm -f "$PLIST"; print "снят";;
    status) launchctl print "gui/$(id -u)/$LABEL" 2>/dev/null | grep -E '^\s+(state|pid|last exit)' || print "не установлен";;
  esac
}

case "${1:-all}" in
  token) token ;;
  core) core ;;
  bind) /usr/bin/python3 -I "$BOT" bind ;;
  install|remove|status) agent "$1" ;;
  all)
    [[ -f "$CFG" ]] && grep -q '"token"' "$CFG" || token
    core
    /usr/bin/python3 -I "$BOT" bind
    agent install ;;
  *) sed -n '2,8p' "$0"; exit 2 ;;
esac
