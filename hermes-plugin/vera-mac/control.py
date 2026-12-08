"""vera-mac · control: the Mac's own settings for the core — its sound, screen, lock, sleep, media keys, brightness,
keyboard backlight, theme, «не беспокоить», opening an app, and the time / date / battery. The same actions the owner
says to the Mac by voice («Вера, звук тише»: `MacAction` in Vera, no Hermes); here Hermes reaches them from free speech
(«сделай потише, я на созвоне»).

Requests and answers are files under `$VERA_DATA/mac-control/`, as for the video: the tool writes a request, the Mac
asks for it every 2 s (`plugin.vera-mac.control_take`, its heartbeat for these hands), does it and answers
(`…control_done`).
"""
from __future__ import annotations

import json
import os
import time
import uuid
from pathlib import Path
from typing import Any, Optional

# The Mac's table (app/Sources/HermesBridge/MacCommands.swift, `MacAction`); the tests keep them the same.
ACTIONS = ("volume_up", "volume_down", "mute", "unmute", "screen_off", "lock", "sleep", "time", "date", "battery",
           "play_pause", "next", "previous", "brightness_up", "brightness_down", "keyboard_up", "keyboard_down",
           "dark", "light", "focus_on", "focus_off", "open")
MAC_ALIVE_SECONDS = 12
WAIT_SECONDS = 20

SCHEMA = {
    "name": "mac_control",
    "description": (
        "The owner's Mac itself: volume_up / volume_down (value: percent, default 10), mute / unmute, brightness_up / "
        "brightness_down (value: percent), keyboard_up / keyboard_down (keyboard backlight), screen_off, lock, sleep "
        "(only when he asked for it in so many words — it stops everything on the Mac), play_pause / next / previous "
        "(media keys: whatever plays on the Mac — YouTube, Spotify), dark / light (the theme), focus_on / focus_off "
        "(«не беспокоить», through his shortcuts), open (app: the app's name as he says it, e.g. «телеграм»), and "
        "time / date / battery (answered as text). Vera's own music player has its own tool on the phone; on the Mac "
        "these keys reach every app. The Mac must be awake."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "action": {"type": "string", "enum": list(ACTIONS)},
            "value": {"type": "number", "description": "volume / brightness / backlight step in percent"},
            "app": {"type": "string", "description": "open: the app's name"},
        },
        "required": ["action"],
    },
}


def _dir() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) / "mac-control" if data else None


def _rid(value: Any) -> str:
    return "".join(c for c in str(value or "") if c.isalnum())[:32]


def mac_alive(d: Optional[Path] = None, now: Optional[float] = None) -> bool:
    d = d or _dir()
    try:
        return d is not None and (now or time.time()) - (d / "mac-alive").stat().st_mtime < MAC_ALIVE_SECONDS
    except OSError:
        return False


def request(action: str, extra: dict, d: Optional[Path] = None, wait: float = WAIT_SECONDS) -> dict[str, Any]:
    """The action, done on the Mac. Never raises."""
    d = d or _dir()
    if d is None:
        return {"ok": False, "text": "у шлюза нет VERA_DATA — некуда класть просьбу для Мака"}
    if not mac_alive(d):
        return {"ok": False, "text": "Мака нет на связи (спит или вне сети)"}
    rid = uuid.uuid4().hex[:12]
    req, res = d / "requests", d / "results"
    try:
        req.mkdir(parents=True, exist_ok=True); res.mkdir(parents=True, exist_ok=True)
        tmp = req / f".{rid}.tmp"
        tmp.write_text(json.dumps({"id": rid, "action": action, "at": time.time(), **extra}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(req / f"{rid}.json")
    except OSError as e:
        return {"ok": False, "text": f"просьба для Мака не записалась: {e}"}
    deadline, answer = time.time() + wait, res / f"{rid}.json"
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
    """RPC `plugin.vera-mac.control_take` for the Mac: its heartbeat, and the requests waiting (taken — they are its now)."""
    d = _dir()
    if d is None:
        return {"requests": []}
    out = []
    try:
        d.mkdir(parents=True, exist_ok=True)
        (d / "mac-alive").touch()
        for f in sorted((d / "requests").glob("*.json")):
            try:
                r = json.loads(f.read_text(encoding="utf-8"))
                f.unlink()
                if r.get("action") in ACTIONS and time.time() - float(r.get("at", 0)) < WAIT_SECONDS:
                    out.append({k: r[k] for k in ("id", "action", "value", "app") if k in r})
            except (OSError, ValueError):
                continue
    except OSError:
        pass
    return {"requests": out}


def done(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.control_done` for the Mac: what came of a request."""
    p = params if isinstance(params, dict) else {}
    rid, d = _rid(p.get("id")), _dir()
    if not rid or d is None:
        return {"ok": False}
    try:
        (d / "results").mkdir(parents=True, exist_ok=True)
        tmp = d / "results" / f".{rid}.tmp"
        tmp.write_text(json.dumps({"ok": bool(p.get("ok")), "text": str(p.get("text", ""))[:2000]}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(d / "results" / f"{rid}.json")
    except OSError:
        return {"ok": False}
    return {"ok": True}


def handle(args: dict, **_: Any) -> str:
    a = args if isinstance(args, dict) else {}
    action = a.get("action")
    if action not in ACTIONS:
        return json.dumps({"ok": False, "text": f"action — одно из {', '.join(ACTIONS)}"}, ensure_ascii=False)
    extra: dict[str, Any] = {}
    if isinstance(a.get("value"), (int, float)):
        extra["value"] = max(1.0, min(100.0, float(a["value"])))
    if action == "open":
        app = str(a.get("app") or "").strip()[:80]
        if not app:
            return json.dumps({"ok": False, "text": "open: нужно app — название приложения"}, ensure_ascii=False)
        extra["app"] = app
    return json.dumps(request(action, extra), ensure_ascii=False)
