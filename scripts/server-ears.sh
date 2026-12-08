#!/bin/zsh
# Vera's ears on the core's server (docs/core-on-server.md): what Hermes' `vera-ears` plugin needs to turn Telegram voice
# messages into text there — sherpa-onnx (its own Python, `~vera/vera/ears`) and the GigaAM v4 and Silero VAD models of
# ears.lock.json (checked by sha256), plus the gateway's environment (VERA_EARS_PY, VERA_EARS_MODELS, VERA_FFMPEG).
# Idempotent; restarts the gateway only when its environment changes. The server is `core_server` in local.json (as scripts/server-deploy.sh).
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
SERVER=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1])).get('core_server',''))" "$DATA/local.json" 2>/dev/null || true)
[[ -n "$SERVER" ]] || { print -u2 "ошибка: нет core_server в $DATA/local.json"; exit 2; }
# version, then "name url sha256" for the models the server needs
read -r SHERPA GIGA_URL GIGA_SHA VAD_URL VAD_SHA < <(/usr/bin/python3 - "$REPO/ears.lock.json" <<'PY'
import json, sys
lock = json.load(open(sys.argv[1]))
items = {i["name"]: i for i in lock["items"]}
print(lock["sherpa_onnx"].lstrip("v"), items["gigaam-v4"]["url"], items["gigaam-v4"]["sha256"],
      items["silero-vad"]["url"], items["silero-vad"]["sha256"])
PY
)
print "→ уши на $SERVER: sherpa-onnx $SHERPA, GigaAM v4, Silero VAD"
ssh -o BatchMode=yes "$SERVER" "su - vera -c $(printf '%q' "set -euo pipefail
  export XDG_RUNTIME_DIR=/run/user/\$(id -u)
  UV=\$(ls -d \$HOME/.hermes/tools/uv-*/uv | head -1); FF=\$(ls -d \$HOME/.hermes/tools/ffmpeg-*/ffmpeg \$HOME/.hermes/tools/ffmpeg-*/bin/ffmpeg 2>/dev/null | head -1 || true)
  E=\$HOME/vera/ears; M=\$E/models; mkdir -p \$HOME/vera \$M/gigaam \$M/vad
  [[ -x \$E/bin/python ]] || \$UV venv --quiet --python 3.12 \$E
  VIRTUAL_ENV=\$E \$UV pip install --quiet sherpa-onnx==$SHERPA numpy
  fetch() { local url=\$1 sha=\$2 out=\$3; [[ -f \$out ]] && echo \"\$sha  \$out\" | sha256sum -c --quiet 2>/dev/null && return 0
            curl -fsSL -o \$out.part \"\$url\" && echo \"\$sha  \$out.part\" | sha256sum -c --quiet && mv \$out.part \$out; }
  fetch '$GIGA_URL' $GIGA_SHA \$E/gigaam.tar.bz2
  [[ -f \$M/gigaam/encoder.int8.onnx ]] || { rm -rf \$M/gigaam; mkdir -p \$M/gigaam; tar -xjf \$E/gigaam.tar.bz2 -C \$M/gigaam --strip-components=1; }
  fetch '$VAD_URL' $VAD_SHA \$M/vad/silero_vad.onnx
  D=\$HOME/.config/systemd/user/hermes-gateway.service.d; mkdir -p \$D
  CONF=\$(printf '[Service]\nEnvironment=VERA_EARS_PY=%s\nEnvironment=VERA_EARS_MODELS=%s\nEnvironment=VERA_FFMPEG=%s\n' \$E/bin/python \$M \$FF)
  # transcribe.py runs anew for every voice note: new models need no restart, only a changed environment does
  if [[ \"\$(cat \$D/ears.conf 2>/dev/null)\" != \"\$CONF\" ]]; then
    printf '%s\n' \"\$CONF\" > \$D/ears.conf; systemctl --user daemon-reload; systemctl --user restart hermes-gateway; echo 'шлюз перезапущен'
  fi
  ls \$M/gigaam; echo готово")"
