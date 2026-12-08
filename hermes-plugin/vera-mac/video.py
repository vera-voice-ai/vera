"""vera-mac · video: the owner's recordings are cut into shorts on his Mac (VideoHands in Vera.app: the box's ears for
word times, its ffmpeg for cuts, the 9:16 frame and captions). Hermes decides — which phrases stay, the title, the
words; the Mac only does what it is told, inside one folder of the owner's (`~/Movies/Шортсы Веры`), by file names.

Requests and answers are files under `$VERA_DATA/mac-video/`, like the browser's: the tool writes a request, the Mac
asks for it every 2 s (`plugin.vera-mac.video_take`, its heartbeat for the video hands too), does it and answers
(`…video_done`); a finished short comes to the core in chunks (`…video_put`) into `$VERA_DATA/video-files/`, for
Hermes to send to the owner.
"""
from __future__ import annotations

import base64
import json
import os
import time
import uuid
from pathlib import Path
from typing import Any, Optional

ACTIONS = ("inbox", "transcribe", "render", "send")
# The studio (studio.py, tool mac_studio) rides the same queue: the same Mac, the same folder of the owner's.
STUDIO_ACTIONS = ("studio_heroes", "studio_hero", "studio_render", "studio_status", "studio_pictures", "studio_probes")
QUEUE_ACTIONS = ACTIONS + STUDIO_ACTIONS
MAC_ALIVE_SECONDS = 12
MAX_SEND_BYTES = 50 * 1024 * 1024          # what a Telegram bot can send
WAIT_SECONDS = {"inbox": 25, "transcribe": 900, "render": 900, "send": 300,
                "studio_heroes": 25, "studio_hero": 900, "studio_render": 60, "studio_status": 25,
                "studio_pictures": 60, "studio_probes": 60}
LATER_SECONDS = 36 * 3600      # a job left for the sleeping Mac waits a day and a half, then it is stale

SCHEMA = {
    "name": "mac_video",
    "description": (
        "The owner's videos, cut on his Mac (Vera's hands there: speech recognition with word times, ffmpeg). He drops "
        "recordings into ~/Movies/Шортсы Веры on the Mac; you work by file names, never paths. "
        "inbox: what recordings and finished shorts are there; "
        "transcribe (name): the recording's phrases with times, one line each «id start–end text» — read them and "
        "decide which stay (drop false starts, «э-э», repeats; keep the thought whole, a short ≤ 60 s); "
        "render (name, keep: phrase ids like «0-4,6,9-12» or «all», frame: auto|crop|fit, captions: true|false): "
        "the vertical 1080×1920 short with word captions into «готовые/<name>-short.mp4» on the Mac; "
        "send (name: the finished file's name, ≤ 50 MB): copies it to your disk and answers with the path — attach it "
        "with MEDIA:<path> to show him. The Mac must be awake; transcribe and render take up to a few minutes."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "action": {"type": "string", "enum": list(ACTIONS)},
            "name": {"type": "string", "description": "the recording's (or, for send, the finished short's) file name"},
            "keep": {"type": "string", "description": "render: phrase ids to keep, e.g. «0-4,6,9-12», or «all»"},
            "frame": {"type": "string", "enum": ["auto", "crop", "fit"]},
            "captions": {"type": "boolean"},
        },
        "required": ["action"],
    },
}


def _dir() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) / "mac-video" if data else None


def _files() -> Path:
    return Path(os.environ.get("VERA_DATA", "")) / "video-files"


def _safe(name: Any) -> str:
    base = os.path.basename(str(name or "").replace("\\", "/")).strip()
    return "" if not base or base.startswith(".") else base[:200]


def _rid(value: Any) -> str:
    return "".join(c for c in str(value or "") if c.isalnum())[:32]


def mac_alive(d: Optional[Path] = None, now: Optional[float] = None) -> bool:
    d = d or _dir()
    try:
        return d is not None and (now or time.time()) - (d / "mac-alive").stat().st_mtime < MAC_ALIVE_SECONDS
    except OSError:
        return False


def request(action: str, extra: dict, d: Optional[Path] = None, wait: Optional[float] = None,
            rid: Optional[str] = None) -> dict[str, Any]:
    """The action, done on the Mac. Never raises."""
    d = d or _dir()
    if d is None:
        return {"ok": False, "text": "у шлюза нет VERA_DATA — некуда класть просьбу для Мака"}
    if not mac_alive(d):
        return {"ok": False, "text": "Мака нет на связи (спит или вне сети) — монтаж сейчас недоступен"}
    rid = rid or uuid.uuid4().hex[:12]
    req, res = d / "requests", d / "results"
    try:
        req.mkdir(parents=True, exist_ok=True); res.mkdir(parents=True, exist_ok=True)
        tmp = req / f".{rid}.tmp"
        tmp.write_text(json.dumps({"id": rid, "action": action, "at": time.time(), **extra}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(req / f"{rid}.json")
    except OSError as e:
        return {"ok": False, "text": f"просьба для Мака не записалась: {e}"}
    wait = WAIT_SECONDS.get(action, 60) if wait is None else wait
    deadline, answer = time.time() + wait, res / f"{rid}.json"
    while time.time() < deadline:
        if answer.exists():
            try:
                out = json.loads(answer.read_text(encoding="utf-8"))
                answer.unlink(missing_ok=True)
                return {"ok": bool(out.get("ok")), "text": str(out.get("text") or "")}
            except (OSError, ValueError):
                pass
        if not mac_alive(d):
            (req / f"{rid}.json").unlink(missing_ok=True)
            return {"ok": False, "text": "Мак пропал посреди работы (уснул или вышел из сети)"}
        time.sleep(0.5)
    (req / f"{rid}.json").unlink(missing_ok=True)
    return {"ok": False, "text": f"Мак не ответил за {int(wait)} с"}


def later(action: str, extra: dict, d: Optional[Path] = None) -> dict[str, Any]:
    """A request for when the Mac is back (it sleeps at night): kept in `later/`, handed to it by its first take.
    Nobody waits for the answer — the work reports itself (the feed's probes arrive one by one)."""
    d = d or _dir()
    if d is None:
        return {"ok": False, "text": "у шлюза нет VERA_DATA — некуда класть просьбу для Мака"}
    rid = uuid.uuid4().hex[:12]
    try:
        (d / "later").mkdir(parents=True, exist_ok=True)
        tmp = d / "later" / f".{rid}.tmp"
        tmp.write_text(json.dumps({"id": rid, "action": action, "at": time.time(), **extra}, ensure_ascii=False),
                       encoding="utf-8")
        tmp.replace(d / "later" / f"{rid}.json")
    except OSError as e:
        return {"ok": False, "text": f"просьба для Мака не записалась: {e}"}
    return {"ok": True, "text": "Мак сейчас не на связи (спит) — работа ждёт его и начнётся, как только он проснётся"}


def take(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.video_take` for the Mac: its heartbeat, and the requests waiting (taken — they are its now).
    `busy: true` — only the heartbeat: the Mac is at work on a request (a transcription takes minutes) and alive."""
    d = _dir()
    if d is None:
        return {"requests": []}
    out = []
    try:
        d.mkdir(parents=True, exist_ok=True)
        (d / "mac-alive").touch()
        if isinstance(params, dict) and params.get("busy"):
            return {"requests": []}
        for f in sorted((d / "requests").glob("*.json")):
            try:
                r = json.loads(f.read_text(encoding="utf-8"))
                f.unlink()
                if r.get("action") in QUEUE_ACTIONS and time.time() - float(r.get("at", 0)) < WAIT_SECONDS[r["action"]]:
                    out.append({k: r[k] for k in ("id", "action", "name", "keep", "frame", "captions", "payload") if k in r})
            except (OSError, ValueError):
                continue
        for f in sorted((d / "later").glob("*.json")) if (d / "later").is_dir() else []:
            try:
                r = json.loads(f.read_text(encoding="utf-8"))
                f.unlink()
                if r.get("action") in QUEUE_ACTIONS and time.time() - float(r.get("at", 0)) < LATER_SECONDS:
                    out.append({k: r[k] for k in ("id", "action", "name", "payload") if k in r})
            except (OSError, ValueError):
                continue
    except OSError:
        pass
    return {"requests": out}


def done(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.video_done` for the Mac: what came of a request."""
    p = params if isinstance(params, dict) else {}
    rid, d = _rid(p.get("id")), _dir()
    if not rid or d is None:
        return {"ok": False}
    try:
        (d / "results").mkdir(parents=True, exist_ok=True)
        tmp = d / "results" / f".{rid}.tmp"
        tmp.write_text(json.dumps({"ok": bool(p.get("ok")), "text": str(p.get("text", ""))[:20000]}, ensure_ascii=False), encoding="utf-8")
        tmp.replace(d / "results" / f"{rid}.json")
    except OSError:
        return {"ok": False}
    return {"ok": True}


def _open(rid: str, name: str) -> None:
    d = _dir()
    if d:
        (d / "transfers").mkdir(parents=True, exist_ok=True)
        (d / "transfers" / f"{rid}.json").write_text(json.dumps({"name": name, "at": time.time()}), encoding="utf-8")


def _transfer(rid: str) -> Optional[dict]:
    d = _dir()
    try:
        info = json.loads((d / "transfers" / f"{rid}.json").read_text(encoding="utf-8")) if rid and d else None
    except (OSError, ValueError):
        return None
    return info if info and time.time() - float(info.get("at", 0)) < WAIT_SECONDS["send"] + 30 else None


def put(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.video_put` for the Mac: a chunk of the finished short the tool asked for (send)."""
    p = params if isinstance(params, dict) else {}
    rid = _rid(p.get("id"))
    info = _transfer(rid)
    if not info:
        return {"ok": False, "error": "нет такой передачи"}
    try:
        data = base64.b64decode(str(p.get("data") or ""), validate=True)
    except ValueError:
        return {"ok": False, "error": "не base64"}
    part = _files() / f".{rid}.part"
    try:
        part.parent.mkdir(parents=True, exist_ok=True)
        size = part.stat().st_size if part.exists() else 0
        if int(p.get("offset") or 0) != size or size + len(data) > MAX_SEND_BYTES:
            return {"ok": False, "error": "кусок не по порядку или файл больше 50 МБ"}
        with open(part, "ab") as f:
            f.write(data)
        if p.get("last"):
            part.replace(_files() / info["name"])
    except OSError as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True}


def handle(args: dict, **_: Any) -> str:
    a = args if isinstance(args, dict) else {}
    action = a.get("action")
    if action not in ACTIONS:
        return json.dumps({"ok": False, "text": f"action — одно из {', '.join(ACTIONS)}"}, ensure_ascii=False)
    name = _safe(a.get("name"))
    if action != "inbox" and not name:
        return json.dumps({"ok": False, "text": f"{action}: нужен name — имя файла из inbox, без пути"}, ensure_ascii=False)
    extra: dict[str, Any] = {"name": name} if name else {}
    if action == "render":
        extra.update(keep=str(a.get("keep") or "all"), frame=str(a.get("frame") or "auto"),
                     captions=a.get("captions") is not False)
    if action != "send":
        return json.dumps(request(action, extra), ensure_ascii=False)
    rid = uuid.uuid4().hex[:12]
    if not mac_alive():
        return json.dumps(request(action, extra), ensure_ascii=False)
    _open(rid, name)
    try:
        r = request(action, extra, rid=rid)
    finally:
        d = _dir()
        if d:
            (d / "transfers" / f"{rid}.json").unlink(missing_ok=True)
        (_files() / f".{rid}.part").unlink(missing_ok=True)
    target = _files() / name
    if r["ok"] and target.is_file():
        r = {"ok": True, "text": f"{target} · {target.stat().st_size / 1048576:.1f} МБ — приложи как MEDIA:{target}"}
    elif r["ok"]:
        r = {"ok": False, "text": "Мак ответил, а файл не дошёл"}
    return json.dumps(r, ensure_ascii=False)
