#!/bin/zsh
# Художник `google` студии Мака: Antigravity CLI (`agy`) в <данные Веры>/antigravity/bin — не в ~/.local/bin и без
# правки профиля оболочки (официальный install.sh делает и то и другое). Тот же источник, что у него: манифест Google
# и сумма SHA-512. Исключение из коробки по слову владельца (2026-12-06), studio.lock.json → antigravity.
# Вход — Google владельца, общий с приложением Antigravity (связка ключей); его делает владелец, не скрипт.
# CLI обновляет себя сам при запусках — версия в замке та, что ставилась.
#   scripts/antigravity-setup.sh            поставить, если нет
#   scripts/antigravity-setup.sh --force    поставить заново (последнюю версию)
set -euo pipefail
DATA="${VERA_DATA_ROOT:-$HOME/Library/Application Support/Vera03}"
BIN="$DATA/antigravity/bin/agy"
BASE=https://antigravity-cli-auto-updater-974169037036.us-central1.run.app
if [[ -x "$BIN" && "${1:-}" != "--force" ]]; then
  echo "уже стоит: $("$BIN" --version)"; exit 0
fi
case "$(uname -m)" in arm64) plat=darwin_arm64 ;; x86_64) plat=darwin_amd64 ;; *) echo "неизвестный процессор" >&2; exit 1 ;; esac
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
/usr/bin/curl -fsSL -m 60 "$BASE/manifests/$plat.json" -o "$tmp/m.json"
read -r url sha ver < <(/usr/bin/plutil -extract url raw -o - "$tmp/m.json" | tr '\n' ' '; \
  /usr/bin/plutil -extract sha512 raw -o - "$tmp/m.json" | tr '\n' ' '; /usr/bin/plutil -extract version raw -o - "$tmp/m.json")
[[ "$url" == https://storage.googleapis.com/antigravity-public/* ]] || { echo "чужой адрес в манифесте: $url" >&2; exit 1; }
echo "→ agy $ver" >&2
/usr/bin/curl -fsSL -m 600 "$url" -o "$tmp/pkg"
[[ "$(/usr/bin/shasum -a 512 "$tmp/pkg" | cut -d' ' -f1)" == "$sha" ]] || { echo "сумма не сошлась" >&2; exit 1; }
/usr/bin/tar -xzf "$tmp/pkg" -C "$tmp" antigravity
/usr/bin/codesign --verify --strict "$tmp/antigravity"
/usr/bin/codesign -dv "$tmp/antigravity" 2>&1 | grep -q "TeamIdentifier=EQHXZ8M8AV" || { echo "подпись не Google" >&2; exit 1; }
mkdir -p "${BIN:h}"; mv "$tmp/antigravity" "$BIN"; chmod +x "$BIN"
echo "готово: $("$BIN" --version). Вход — в приложении Antigravity (или: \"$BIN\" и войти Google)."
