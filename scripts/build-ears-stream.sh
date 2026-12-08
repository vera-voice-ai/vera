#!/bin/zsh
# GigaAM v4 streaming for Vera's ears (ears.lock.json → stream): the official export of the model's streaming graphs
# to ONNX, a mel graph of its own feature extractor, the token pieces and a golden run of the official ONNX streamer
# on the model's sample, so Vera's Swift streamer can be checked against it (Vera --stream-check).
#   build-ears-stream.sh   → ~/.vera03/build/ears-stream/out (scripts/bundle.sh copies it into the app's ears)
# The export runs in its own venv of the mouth's Python (its own torch: torchaudio stops at 2.11; ears.lock.json →
# stream → pip), the
# GigaAM code at the pinned commit; its weights come from Sber's CDN into ~/.vera03/downloads/gigaam. Nothing from
# the machine. Needs once and when the model or the export changes.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
B="${VERA_BUILD_ROOT:-$HOME/.vera03}/build"
DL="${VERA_BUILD_ROOT:-$HOME/.vera03}/downloads"
MOUTH="$B/mouth"; WORK="$B/ears-stream"; OUT="$WORK/out"; TMP="$WORK/out.tmp"
[[ -x "$MOUTH/python/bin/python3" ]] || { echo "ошибка: нет питона рта в $MOUTH — сначала scripts/build-mouth.sh" >&2; exit 1; }
SAMPLE="$B/ears/models/gigaam/test_wavs/example.wav"
[[ -f "$SAMPLE" ]] || { echo "ошибка: нет ушей в $B/ears — сначала scripts/build-ears.sh" >&2; exit 1; }
read_lock() { /usr/bin/python3 -c "import json,sys; s=json.load(open('$ROOT/ears.lock.json'))['stream']; print(eval(sys.argv[1]))" "$1"; }
PKGS=($(read_lock "' '.join(s['pip'])"))
REPO=$(read_lock "s['gigaam']['repo']"); COMMIT=$(read_lock "s['gigaam']['commit']")
mkdir -p "$WORK" "$DL/gigaam"
SRC="$WORK/gigaam-src"
if [[ "$(git -C "$SRC" rev-parse HEAD 2>/dev/null)" != "$COMMIT" ]]; then
  rm -rf "$SRC"
  git clone --quiet --filter=blob:none "$REPO" "$SRC"
  git -C "$SRC" -c advice.detachedHead=false checkout --quiet "$COMMIT"
fi
VENV="$WORK/venv"
[[ -x "$VENV/bin/python" ]] || "$MOUTH/python/bin/python3" -m venv "$VENV"   # own torch: torchaudio stops at 2.11
echo "→ pip: ${PKGS[*]}"
env -i HOME="$WORK" PATH=/usr/bin:/bin PIP_CACHE_DIR="$DL/pip" PYTHONNOUSERSITE=1 \
  "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check "${PKGS[@]}"
env -i HOME="$WORK" PATH=/usr/bin:/bin PIP_CACHE_DIR="$DL/pip" PYTHONNOUSERSITE=1 \
  "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check --no-deps "$SRC"
rm -rf "$TMP"; mkdir -p "$TMP"
echo "→ экспорт $(read_lock "s['model']") · поток $(read_lock "s['future_context_ms']") мс"
(cd "$WORK" && env -i HOME="$WORK" PATH=/usr/bin:/bin PYTHONNOUSERSITE=1 PYTHONDONTWRITEBYTECODE=1 OMP_NUM_THREADS=4 \
  "$VENV/bin/python" -I "$ROOT/scripts/ears-stream/export.py" "$ROOT/ears.lock.json" "$DL/gigaam" "$SAMPLE" "$TMP")
env -i HOME="$WORK" PATH=/usr/bin:/bin "$VENV/bin/python" -m pip freeze --disable-pip-version-check > "$TMP/requirements.lock"
rm -rf "$OUT"; mv "$TMP" "$OUT"
du -sh "$OUT"
echo "$OUT"
