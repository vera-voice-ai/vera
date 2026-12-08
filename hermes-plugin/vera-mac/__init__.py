"""vera-mac: the owner's Mac as Hermes' hands. First the browser — Hermes opens, hides and closes Vera's browser window
on the Mac and works in it; then video — the owner's recordings cut into shorts there (video.py, tool mac_video).

The browser itself is Vera's (Vera03.app launches Hermes' own Chromium with a lasting profile and Vera's colours, the
DevTools port on loopback only); Hermes' browser_exec works in it through `browser.cdp_url`. This tool moves the
window (Vera's executable, `VERA_EARS_BIN`, as `Vera --browser <action>`, or the Mac through the bridge below) and
carries files between the core and the browser's Mac (a form's file, a download). No pages or form data pass here.

Hermes' browser tools reach the browser only through its DevTools port. When the window is closed they fail with
«launch Chrome with --remote-debugging-port…», and the model then starts some other browser (the Mac's own Chrome with
a throwaway profile, Safari). So before a browser tool runs (`pre_tool_call`) the window is opened if its port is
silent — mechanics, not a decision: the tools have exactly one browser to work in.
"""
from __future__ import annotations

import json
import os
import socket
import subprocess
import time
import uuid
from pathlib import Path
from typing import Any, Optional

WINDOW_ACTIONS = ("open", "show", "hide", "close", "status", "layer")
# Files between the core and the browser's Mac: a form takes a file only from the browser's own disk (upload_file sets a
# path there), and what the browser downloads lands on the Mac.
FILE_ACTIONS = ("to_mac", "downloads", "from_mac")
ACTIONS = WINDOW_ACTIONS + FILE_ACTIONS
MAX_FILE_BYTES = 25 * 1024 * 1024
CHUNK_BYTES = 256 * 1024
FILE_WAIT_SECONDS = 90
TIMEOUT_SECONDS = 30
PORT = 9333                       # MacBrowser.port; Hermes' browser.cdp_url points here
# Hermes' tools that drive the page through the DevTools port (browser_vault is the password store — not these).
PAGE_TOOLS = frozenset({"browser_exec", "browser_cdp", "browser_dialog"})
OPEN_TIMEOUT_SECONDS = 20         # under Hermes' pre_tool_call budget (30 s), which blocks the tool when exceeded

SCHEMA = {
    "name": "mac_browser",
    "description": (
        "Vera's browser on the owner's Mac — the one your browser tools (browser_exec) work in. "
        "It is your only browser: never open Safari or the Mac's Google Chrome, never start another Chromium. "
        "It runs hidden: you work in it, the owner does not see its window; he sees the pages only in a projection "
        "inside Vera's window on the Mac, which he opens himself (or you, with layer, when he asks to see it). "
        "open / show: start it if needed (hidden; the browser tools also start it themselves); "
        "layer: show him the projection over Vera's board — when he asks to see the page or has to do his part there "
        "(he can click and type in it); hide: hide its window if he brought it up, tabs stay; close: quit it (logins stay in its profile); "
        "status: running or not and which tabs. Use layer when you prepared something for him to finish (a CAPTCHA, "
        "the final submit button) and he is at the Mac — tell him first; close only when he asks to quit it. "
        "Logins are his: the browser keeps them in its profile; when a site asks to sign in, show him the projection "
        "(layer) and ask him to sign in there himself — never type passwords or codes. "
        "Files: the browser runs on the Mac, so a form can take only a file that is on the Mac. "
        "to_mac (path: a file on your disk, up to 25 MB) copies it there and answers with the Mac path — pass that path "
        "to upload_file in browser_exec; downloads: what the browser downloaded (its own folder on the Mac); "
        "from_mac (name: one of those files) copies it to your disk and answers with the path."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "action": {"type": "string", "enum": list(ACTIONS)},
            "path": {"type": "string", "description": "to_mac: absolute path of the file on your disk"},
            "name": {"type": "string", "description": "from_mac: the downloaded file's name, as downloads lists it"},
        },
        "required": ["action"],
    },
}


def _out(ok: bool, text: str) -> str:
    return json.dumps({"ok": ok, "text": text}, ensure_ascii=False)


def available() -> bool:
    return bool(os.environ.get("VERA_EARS_BIN") or os.environ.get("VERA_DATA"))


# MARK: Hermes on the server — the browser is on the Mac
#
# The window lives on the owner's Mac; this Hermes may be on his server. Then the Mac (Vera) is the browser's hands:
# it keeps a reverse SSH port so `browser.cdp_url` (127.0.0.1:9333 here) leads to its browser, and it asks this plugin
# every couple of seconds for what to do (`plugin.vera-mac.take`), answering with `plugin.vera-mac.done`.
# Requests and answers are files under `$VERA_DATA/browser-bridge/`, so a tool called from any Hermes process (the
# Telegram/cron gateway or the one the Mac is connected to) reaches the Mac. The Mac's asking is also its heartbeat:
# no word from it for a while — it is asleep or away, and the tool says so at once instead of waiting.

MAC_ALIVE_SECONDS = 12      # the Mac asks every ~2 s; silent longer — not there
BRIDGE_WAIT_SECONDS = 25


def _bridge() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) / "browser-bridge" if data else None


def _safe_name(name: str) -> str:
    """A plain file name (no folders, no hidden files) — what travels between the core and the Mac."""
    base = os.path.basename(str(name or "").replace("\\", "/")).strip()
    return "" if not base or base.startswith(".") else base[:200]


def _human(size: int) -> str:
    return f"{size / 1024 / 1024:.1f} МБ" if size >= 1024 * 1024 else f"{max(1, size // 1024)} КБ"


def mac_alive(bridge: Optional[Path] = None, now: Optional[float] = None) -> bool:
    bridge = bridge or _bridge()
    try:
        return bridge is not None and (now or time.time()) - (bridge / "mac-alive").stat().st_mtime < MAC_ALIVE_SECONDS
    except OSError:
        return False


def bridge_request(action: str, bridge: Optional[Path] = None, wait: float = BRIDGE_WAIT_SECONDS,
                   extra: Optional[dict] = None, rid: Optional[str] = None) -> dict[str, Any]:
    """The action, done by Vera on the Mac. Never raises."""
    bridge = bridge or _bridge()
    if bridge is None:
        return {"ok": False, "text": "у шлюза нет VERA_DATA — некуда класть просьбу для Мака"}
    if not mac_alive(bridge):
        return {"ok": False, "text": "Мака нет на связи (спит или вне сети) — браузер Веры сейчас недоступен"}
    rid = rid or uuid.uuid4().hex[:12]
    req, res = bridge / "requests", bridge / "results"
    try:
        req.mkdir(parents=True, exist_ok=True); res.mkdir(parents=True, exist_ok=True)
        tmp = req / f".{rid}.tmp"
        tmp.write_text(json.dumps({"id": rid, "action": action, "at": time.time(), **(extra or {})}), encoding="utf-8")
        tmp.replace(req / f"{rid}.json")
    except OSError as e:
        return {"ok": False, "text": f"просьба для Мака не записалась: {e}"}
    deadline = time.time() + wait
    answer = res / f"{rid}.json"
    while time.time() < deadline:
        if answer.exists():
            try:
                out = json.loads(answer.read_text(encoding="utf-8"))
                answer.unlink(missing_ok=True)
                return {"ok": bool(out.get("ok")), "text": str(out.get("text") or "")}
            except (OSError, ValueError):
                pass
        time.sleep(0.3)
    (req / f"{rid}.json").unlink(missing_ok=True)
    return {"ok": False, "text": f"Мак не ответил за {int(wait)} с"}


def take(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: its heartbeat, and the requests waiting for it (taken — they are its now)."""
    bridge = _bridge()
    if bridge is None:
        return {"requests": []}
    out = []
    try:
        bridge.mkdir(parents=True, exist_ok=True)
        (bridge / "mac-alive").touch()
        for f in sorted((bridge / "requests").glob("*.json")):
            try:
                r = json.loads(f.read_text(encoding="utf-8"))
                f.unlink()
                if time.time() - float(r.get("at", 0)) < FILE_WAIT_SECONDS and r.get("action") in ACTIONS:
                    out.append({k: r[k] for k in ("id", "action", "name", "size") if k in r})
            except (OSError, ValueError):
                continue
    except OSError:
        pass
    return {"requests": out}


def done(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: what came of a request."""
    p = params if isinstance(params, dict) else {}
    rid = "".join(c for c in str(p.get("id", "")) if c.isalnum())[:32]
    bridge = _bridge()
    if not rid or bridge is None:
        return {"ok": False}
    try:
        (bridge / "results").mkdir(parents=True, exist_ok=True)
        tmp = bridge / "results" / f".{rid}.tmp"
        tmp.write_text(json.dumps({"ok": bool(p.get("ok")), "text": str(p.get("text", ""))[:500]}), encoding="utf-8")
        tmp.replace(bridge / "results" / f"{rid}.json")
    except OSError:
        return {"ok": False}
    return {"ok": True}


# A transfer is opened by the tool (here, on the core) and named by its request id; the Mac may read or write only
# within an open transfer: `fetch` gives chunks of the file the tool chose, `put` writes chunks into the core's
# `browser-files/` under the name the tool asked for.

def _transfers() -> Optional[Path]:
    b = _bridge()
    return b / "transfers" if b else None


def _open_transfer(rid: str, info: dict) -> bool:
    t = _transfers()
    try:
        t.mkdir(parents=True, exist_ok=True)
        (t / f"{rid}.json").write_text(json.dumps({**info, "at": time.time()}), encoding="utf-8")
        return True
    except (OSError, AttributeError):
        return False


def _transfer(rid: Any, kind: str) -> Optional[dict]:
    rid = "".join(c for c in str(rid or "") if c.isalnum())[:32]
    t = _transfers()
    try:
        info = json.loads((t / f"{rid}.json").read_text(encoding="utf-8")) if rid and t else None
    except (OSError, ValueError):
        return None
    if not info or info.get("kind") != kind or time.time() - float(info.get("at", 0)) > FILE_WAIT_SECONDS + 30:
        return None
    return {**info, "id": rid}


def _close_transfer(rid: str) -> None:
    t = _transfers()
    if t:
        (t / f"{rid}.json").unlink(missing_ok=True)


def _received_dir() -> Path:
    return Path(os.environ.get("VERA_DATA", "")) / "browser-files"


def fetch(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: a chunk of the file going to it (to_mac)."""
    import base64
    p = params if isinstance(params, dict) else {}
    info = _transfer(p.get("id"), "to_mac")
    if not info:
        return {"ok": False, "error": "нет такой передачи"}
    offset = max(0, int(p.get("offset") or 0))
    try:
        with open(info["path"], "rb") as f:
            f.seek(offset)
            chunk = f.read(CHUNK_BYTES)
    except OSError as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True, "data": base64.b64encode(chunk).decode(), "last": offset + len(chunk) >= int(info["size"])}


def put(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: a chunk of the downloaded file coming to the core (from_mac)."""
    import base64
    p = params if isinstance(params, dict) else {}
    info = _transfer(p.get("id"), "from_mac")
    if not info:
        return {"ok": False, "error": "нет такой передачи"}
    try:
        data = base64.b64decode(str(p.get("data") or ""), validate=True)
    except ValueError:
        return {"ok": False, "error": "не base64"}
    part = _received_dir() / f".{info['id']}.part"
    offset = int(p.get("offset") or 0)
    try:
        part.parent.mkdir(parents=True, exist_ok=True)
        size = part.stat().st_size if part.exists() else 0
        if offset != size or size + len(data) > MAX_FILE_BYTES:
            return {"ok": False, "error": "кусок не по порядку или файл больше 25 МБ"}
        with open(part, "ab") as f:
            f.write(data)
        if p.get("last"):
            part.replace(_received_dir() / info["name"])
    except OSError as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True}


def files_through_mac(action: str, args: dict) -> dict[str, Any]:
    """to_mac / downloads / from_mac with Hermes on the server."""
    if action == "downloads":
        return bridge_request("downloads")
    rid = uuid.uuid4().hex[:12]
    if action == "to_mac":
        path = str(args.get("path") or "")
        name = _safe_name(path)
        if not path or not os.path.isabs(path) or not os.path.isfile(path) or not name:
            return {"ok": False, "text": "to_mac: нужен path — абсолютный путь к файлу на этом диске"}
        size = os.path.getsize(path)
        if size > MAX_FILE_BYTES:
            return {"ok": False, "text": f"файл {_human(size)} — больше 25 МБ, через браузер такой не передаю"}
        if not mac_alive():
            return bridge_request(action)       # says the Mac is away
        _open_transfer(rid, {"kind": "to_mac", "path": path, "size": size, "name": name})
        try:
            return bridge_request(action, wait=FILE_WAIT_SECONDS, extra={"name": name, "size": size}, rid=rid)
        finally:
            _close_transfer(rid)
    name = _safe_name(str(args.get("name") or ""))
    if not name:
        return {"ok": False, "text": "from_mac: нужен name — имя файла из downloads"}
    if not mac_alive():
        return bridge_request(action)
    _open_transfer(rid, {"kind": "from_mac", "name": name})
    try:
        r = bridge_request(action, wait=FILE_WAIT_SECONDS, extra={"name": name}, rid=rid)
    finally:
        _close_transfer(rid)
        (_received_dir() / f".{rid}.part").unlink(missing_ok=True)
    target = _received_dir() / name
    if r["ok"] and target.is_file():
        return {"ok": True, "text": f"{target} · {_human(target.stat().st_size)}"}
    return r if not r["ok"] else {"ok": False, "text": "Мак ответил, а файл не дошёл"}


def files_here(action: str, args: dict) -> dict[str, Any]:
    """to_mac / downloads / from_mac with Hermes on the Mac: the browser's disk is this disk."""
    downloads = Path(os.environ.get("VERA_DATA", "")) / "browser" / "downloads"
    if action == "to_mac":
        path = str(args.get("path") or "")
        if not path or not os.path.isabs(path) or not os.path.isfile(path):
            return {"ok": False, "text": "to_mac: нужен path — абсолютный путь к файлу на этом диске"}
        return {"ok": True, "text": f"{path} — браузер на этом же Маке, передавать не нужно"}
    if action == "downloads":
        return {"ok": True, "text": list_downloads(downloads)}
    name = _safe_name(str(args.get("name") or ""))
    target = downloads / name
    if not name or not target.is_file():
        return {"ok": False, "text": f"в загрузках браузера нет «{name}»"}
    return {"ok": True, "text": f"{target} · {_human(target.stat().st_size)}"}


def list_downloads(folder: Path) -> str:
    try:
        files = sorted((f for f in folder.iterdir() if f.is_file() and not f.name.startswith(".")
                        and not f.name.endswith(".crdownload")), key=lambda f: f.stat().st_mtime, reverse=True)
    except OSError:
        files = []
    if not files:
        return "браузер Веры ещё ничего не скачал"
    return "скачано браузером Веры: " + "; ".join(
        f"{f.name} ({_human(f.stat().st_size)}, {time.strftime('%d.%m %H:%M', time.localtime(f.stat().st_mtime))})"
        for f in files[:20])


# MARK: The DevTools port itself (relay.py): Hermes' browser tools on the core reach the Mac's browser through the
# Mac's gateway connection — `pull` (long poll) and `push`.

def _relay_module():
    import importlib.util
    import sys
    name = "vera_mac_relay"               # one relay per process, whatever loads this plugin
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("relay.py"))
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def _sibling(file: str):
    """A module of this plugin by its path, like relay.py: Hermes may load this plugin as a plain file, not a package."""
    import importlib.util
    import sys
    name = "vera_mac_" + file.removesuffix(".py")
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(file))
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def _video_module():
    return _sibling("video.py")


def pull(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: what Hermes' browser tools sent to the browser (waits up to `wait` s for something)."""
    p = params if isinstance(params, dict) else {}
    bridge = _bridge()
    if bridge is not None:
        try:
            bridge.mkdir(parents=True, exist_ok=True)
            (bridge / "mac-alive").touch()
        except OSError:
            pass
    relay = _relay_module().RELAY
    relay.alive = mac_alive
    return relay.pull(float(p.get("wait") or 15))


def push(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC for the Mac: what the browser answered."""
    p = params if isinstance(params, dict) else {}
    return _relay_module().RELAY.push(p.get("items"))


def act(action: str) -> dict[str, Any]:
    """Here (Hermes on the Mac: Vera's own binary) or through the Mac (Hermes on the server)."""
    if os.environ.get("VERA_EARS_BIN"):
        return run(action)
    return bridge_request(action)


def run(action: str, binary: str | None = None, data: str | None = None, timeout: float = TIMEOUT_SECONDS) -> dict[str, Any]:
    """Never raises."""
    if action not in WINDOW_ACTIONS:
        return {"ok": False, "text": f"действие одно из: {', '.join(WINDOW_ACTIONS)}"}
    binary = binary or os.environ.get("VERA_EARS_BIN", "")
    if not binary or not os.access(binary, os.X_OK):
        return {"ok": False, "text": "Вера не передала путь к себе (VERA_EARS_BIN) — шлюз запущен не Верой"}
    env = dict(os.environ)
    data = data or os.environ.get("VERA_DATA", "")
    if data:
        env["VERA_DATA_ROOT"] = data
    try:
        done = subprocess.run([binary, "--browser", action], capture_output=True, text=True, timeout=timeout, env=env)
    except subprocess.TimeoutExpired:
        return {"ok": False, "text": f"браузер не ответил за {int(timeout)} с"}
    except OSError as e:
        return {"ok": False, "text": f"не запустилась Вера: {e}"}
    text = (done.stdout or done.stderr or "").strip().splitlines()
    return {"ok": done.returncode == 0, "text": text[-1] if text else ("готово" if done.returncode == 0 else "ошибка")}


def handle(args: dict, **_: Any) -> str:
    args = args or {}
    action = str(args.get("action") or "")
    if action not in ACTIONS:
        return _out(False, f"действие одно из: {', '.join(ACTIONS)}")
    if action in FILE_ACTIONS:
        r = files_here(action, args) if os.environ.get("VERA_EARS_BIN") else files_through_mac(action, args)
    else:
        r = act(action)
    return _out(r["ok"], r["text"])


def port_open(port: int = PORT, timeout: float = 0.5) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=timeout):
            return True
    except OSError:
        return False


def browser_answers(port: int = PORT, timeout: float = 1.5) -> bool:
    """The browser itself answers on its DevTools port (on the server the port is the Mac's reverse forward: sshd
    listens there even while the window is closed — only the browser's own answer counts)."""
    import urllib.request
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/json/version", timeout=timeout) as r:
            return r.status == 200
    except Exception:
        return False


BLOCK_NO_MAC = ("Браузер Веры живёт на Маке владельца, а Мака сейчас нет на связи (спит или вне сети). "
                "Другие браузеры не запускай; скажи владельцу, что браузерная часть подождёт Мака.")


def pre_tool_call(tool_name: str = "", **_: Any) -> Optional[dict]:
    """A page tool is about to run and Vera's browser is closed: open it first (here, or through the Mac). With the
    Mac away there is no browser to work in — the tool is stopped with the reason, so no other browser gets started."""
    try:
        if tool_name not in PAGE_TOOLS or not available():
            return None
        if os.environ.get("VERA_EARS_BIN"):
            if not port_open():
                run("open", timeout=OPEN_TIMEOUT_SECONDS)
            return None
        if browser_answers():
            return None
        if not mac_alive():
            return {"action": "block", "message": BLOCK_NO_MAC}
        bridge_request("open", wait=OPEN_TIMEOUT_SECONDS)
        if browser_answers(timeout=3):
            return None
        return {"action": "block", "message": "Браузер Веры на Маке не открылся (порт браузера не отвечает) — скажи владельцу."}
    except Exception:  # never break a tool call over the window
        return None


def register(ctx: Any) -> None:
    ctx.register_hook("pre_tool_call", pre_tool_call)
    # The Mac's side of the bridge (Hermes on the server): its heartbeat with the waiting requests, and the answers.
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("take", take)
        register_rpc("done", done)
        register_rpc("fetch", fetch)
        register_rpc("put", put)
        register_rpc("pull", pull)
        register_rpc("push", push)
    ctx.register_tool(name="mac_browser", toolset="vera_mac", schema=SCHEMA, handler=handle, check_fn=available, emoji="🌐")
    # Video: the owner's shorts, cut on the Mac.
    video = _video_module()
    if callable(register_rpc):
        register_rpc("video_take", video.take)
        register_rpc("video_done", video.done)
        register_rpc("video_put", video.put)
    ctx.register_tool(name="mac_video", toolset="vera_mac", schema=video.SCHEMA, handler=video.handle,
                      check_fn=available, emoji="🎬")
    # The studio: shorts drawn and voiced on the Mac from Hermes' project (the same queue as video), and how to write one.
    studio = _sibling("studio.py")
    if callable(register_rpc):
        register_rpc("studio_pic", studio.pic)
        register_rpc("studio_note", studio.note)
        feed = _sibling("feed.py")
        register_rpc("feed_put", feed.put)
        register_rpc("feed_list", feed.list_)
        register_rpc("feed_get", feed.get)
        register_rpc("feed_answer", feed.answer)
        register_rpc("feed_make", feed.make)
    ctx.register_tool(name="mac_studio", toolset="vera_mac", schema=studio.SCHEMA, handler=studio.handle,
                      check_fn=available, emoji="🎨")
    register_skill = getattr(ctx, "register_skill", None)
    if callable(register_skill):
        register_skill("studio", Path(__file__).with_name("skills") / "studio" / "SKILL.md",
                       description="Как делать шортсы в студии Мака (mac_studio): герои, проект, планы, правки.")
        register_skill("anim", Path(__file__).with_name("skills") / "anim" / "SKILL.md",
                       description="Анимационные ролики Веры «Линия» (mac_studio anim): сцены, фразы, музыка.")
    # The Mac's own settings: sound, screen, lock, media keys, theme, apps (the same as the owner's voice commands).
    control = _sibling("control.py")
    if callable(register_rpc):
        register_rpc("control_take", control.take)
        register_rpc("control_done", control.done)
    ctx.register_tool(name="mac_control", toolset="vera_mac", schema=control.SCHEMA, handler=control.handle,
                      check_fn=available, emoji="🖥")
