#!/bin/zsh
# Студия Мака (mac_studio): два окружения питона и три модели в <данные Веры>/studio, версии — studio.lock.json.
# Исключение из коробки по слову владельца (2026-12-03): ~14 ГБ моделей и ~2 ГБ пакетов — вне .app, ставятся один раз
# из сети. Питон — из коробки Hermes; ничего с машины не берётся. Повторный запуск доставляет недостающее.
#   scripts/studio-setup.sh [путь к Vera03.app]
#   scripts/studio-setup.sh --music    только музыка для анимаций (mac_studio anim)
set -euo pipefail
ROOT=${0:A:h:h}
# Музыка — по замку: файл с другой суммой не принимается. list.json читает движок (anim.py).
music() {
  mkdir -p "$1"
  /usr/bin/python3 -I - "$ROOT/studio.lock.json" "$1" <<'PY'
import hashlib, json, subprocess, sys
from pathlib import Path
lock, d = json.load(open(sys.argv[1])), Path(sys.argv[2]); out = {}
for m in lock["music"]:
    f = d / f"{m['id']}.mp3"; ok = lambda: f.exists() and hashlib.sha256(f.read_bytes()).hexdigest() == m["sha256"]
    if not ok():
        print(f"  {m['name']} ← {m['url']}", file=sys.stderr)
        subprocess.run(["/usr/bin/curl", "-sfL", "-m", "120", "-o", str(f), m["url"]], check=True)
        if not ok():
            sys.exit(f"сумма не сошлась: {m['url']}")
    out[m["id"]] = {"file": f.name, **{k: m[k] for k in ("name", "author", "start", "bpm")}, "credit": m.get("credit", "")}
(d / "list.json").write_text(json.dumps(out, ensure_ascii=False, indent=1), encoding="utf-8")
PY
}
if [[ "${1:-}" == "--music" ]]; then
  music "${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}/studio/music"; exit 0
fi
APP=${1:-$ROOT/app/.build/Vera03.app}
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
ST="$DATA/studio"
PY=( "$APP"/Contents/Resources/hermes/tools/python-3.14.*/bin/python3.14(N) )
[[ ${#PY} -ge 1 && -x "$PY[-1]" ]] || { echo "нет питона в $APP — сначала scripts/bundle.sh" >&2; exit 1; }
PY=$PY[-1]
mkdir -p "$ST/models" "$ST/hf"
clean=(env -i HOME="$HOME" PATH=/usr/bin:/bin HF_HOME="$ST/hf" HF_HUB_DISABLE_TELEMETRY=1 PIP_DISABLE_PIP_VERSION_CHECK=1)
for venv req in venv requirements-images.txt tts-venv requirements-voice.txt; do
  if [[ ! -x "$ST/$venv/bin/python" ]]; then
    echo "→ окружение $venv" >&2
    $clean "$PY" -m venv "$ST/$venv"
  fi
  echo "→ пакеты $venv ($req)" >&2
  $clean "$ST/$venv/bin/python" -m pip install -q -r "$ROOT/scripts/studio/$req"
done
echo "→ модели" >&2
$clean "$ST/tts-venv/bin/python" -I - "$ROOT/studio.lock.json" "$ST/models" <<'PY'
import json, sys
from huggingface_hub import snapshot_download
lock, models = sys.argv[1], sys.argv[2]
for m in json.load(open(lock))["models"]:
    print(f"  {m['dir']} ← {m['repo']}@{m['revision'][:8]}", file=sys.stderr)
    snapshot_download(m["repo"], revision=m["revision"], local_dir=f"{models}/{m['dir']}")
PY
echo "→ музыка" >&2; music "$ST/music"
mkdir -p "$HOME/Movies/Шортсы Веры/студия/герои"
echo "студия готова: $ST" >&2
