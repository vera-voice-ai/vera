#!/bin/bash
# Run on the core's server as user vera by scripts/server-public.sh: the site's folders and config, the first pages,
# the user service vera-site (static files on the loopback), the host in the vera-core tunnel's ingress and its DNS.
#   vera-public-setup.sh <host> <port>
set -euo pipefail
HOST="$1"; PORT="$2"
export XDG_RUNTIME_DIR="/run/user/$(id -u)"
P="$HOME/vera-data/public"
mkdir -p "$P/site" "$P/posts" "$HOME/vera-data/cases/public"
python3 - "$P/config.json" "https://$HOST" <<'PY'
import json, sys
f, url = sys.argv[1], sys.argv[2]
try:
    c = json.load(open(f))
except (OSError, ValueError):
    c = {}
c["site_url"] = url
json.dump(c, open(f, "w"), ensure_ascii=False, indent=1)
PY
[[ -f "$P/never.txt" ]] || printf '# Слова, которых не должно быть в постах Веры: по одному в строке (имена, места, проекты).\n' > "$P/never.txt"
# The first pages (and the case on the board) from the plugin itself.
VERA_DATA="$HOME/vera-data" python3 - "$HOME/vera/hermes-plugin/vera-public/__init__.py" <<'PY'
import importlib.util, os, pathlib, sys
s = importlib.util.spec_from_file_location("vera_public", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
root = pathlib.Path(os.environ["VERA_DATA"])
m.build_site(root)
if not (root / "cases" / "public" / "state.json").exists():
    m.write_state(root)
PY
mkdir -p "$HOME/.config/systemd/user"
cat > "$HOME/.config/systemd/user/vera-site.service" <<UNIT
[Unit]
Description=Vera's public site (static, loopback; published by the vera-core tunnel)
[Service]
ExecStart=/usr/bin/python3 -m http.server $PORT --bind 127.0.0.1 --directory $P/site
Restart=always
[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
systemctl --user enable vera-site >/dev/null 2>&1
systemctl --user restart vera-site
C="$HOME/.cloudflared/config.yml"
if ! grep -q "hostname: $HOST\$" "$C"; then
  python3 - "$C" "$HOST" "$PORT" <<'PY'
import sys
f, host, port = sys.argv[1:4]
s = open(f).read()
s = s.replace("  - service: http_status:404", f"  - hostname: {host}\n    service: http://127.0.0.1:{port}\n  - service: http_status:404")
open(f, "w").write(s)
PY
  echo "туннель: добавлен $HOST"
fi
cloudflared tunnel route dns "$(awk '/^tunnel:/{print $2}' "$C")" "$HOST" 2>&1 | tail -1
