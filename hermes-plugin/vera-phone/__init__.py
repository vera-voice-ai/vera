"""vera-phone: the iPhone app of Vera on the core — its activity journal and state come here, Hermes' tools reach
its navigator and player.

The phone talks to the core itself (its WebSocket through Cloudflare Access, docs/core-on-server.md) and calls this
plugin's RPC: `journal` — new bytes of its activity journal (`<VERA_DATA>/sensors/<day>/<stream>.jsonl`, the same files
as on the phone, appended by byte offset so a resend never doubles a line), `state` — what its conversation and
navigator do now (`phone-state.json`, the navigator also in `phone-bridge/nav.json`). `board` is the summary the Mac's
board shows on the iPhone tile.

The tools only carry requests; the phone does the work (Apple's search finds the place, Google's Navigation SDK builds
the route and guides). A request is a file `<VERA_DATA>/phone-bridge/commands/<id>.json`; the phone takes it itself —
RPC `take`, a long poll on its own side connection to the core (one connection's calls run one by one, a waiting poll
would hold its conversation) — and answers with RPC `done`, written to `results/<id>.json`. Every `take` is also the
phone's heartbeat (`phone-alive`): without one for a while a tool answers at once that the phone is not on the line.
The navigator's state, sent by the phone on every change, is in `nav.json`. No network, no keys here.
"""
from __future__ import annotations

import json
import os
import re
import time
import uuid
from pathlib import Path
from typing import Any, Optional

WAIT_SECONDS = 30.0
POLL_SECONDS = 0.25
TAKE_WAIT_MAX = 20.0
# A waiting poll refreshes the heartbeat all the time and the phone polls again at once: silent for this long — the
# phone is not on the line (iOS suspended the app, no network). A poll the phone left keeps it fresh until its end.
PHONE_ALIVE_SECONDS = 10.0

ROUTE_SCHEMA = {
    "name": "phone_route",
    "description": (
        "Build a route in the navigator of the owner's iPhone (Vera's phone app, Google Maps navigation) to a place "
        "named in words — an address, a place name or a business, in Russian or English, e.g. \"Ленина 5, Новосибирск\" "
        "or \"ближайшая заправка\". The phone finds the place near its own location, builds the route and shows it on "
        "the «Карта» tab. With start=true it also starts turn-by-turn guidance at once (use when the owner says "
        "\"поехали\" / \"веди\"). Returns what the phone did: the place found, its address, travel time and distance — "
        "or why it could not."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "destination": {"type": "string", "description": "Where to go, as the owner said it (address or place)."},
            "start": {"type": "boolean", "description": "Start the guidance right away (default false: route only)."},
        },
        "required": ["destination"],
    },
}

STATUS_SCHEMA = {
    "name": "phone_route_status",
    "description": (
        "Where the trip on the owner's iPhone navigator stands: phase (idle, routing, ready, guiding, arrived, failed, "
        "unavailable), destination, remaining time and distance, arrival time, the next maneuver. Use for \"сколько "
        "ехать\", \"когда приедем\", \"где поворот\"."
    ),
    "parameters": {"type": "object", "properties": {}},
}

MUSIC_PLAY_SCHEMA = {
    "name": "phone_music_play",
    "description": (
        "Play music on the owner's iPhone (Vera's phone app, his own library: «Моё любимое», artists, albums). Say what "
        "to play as he said it — an artist (\"Miyagi\"), an album (\"NARRATIVE\"), a track (\"Таблетки\") — and the "
        "phone finds it in its library: an artist plays all of theirs, an album in order, a track with similar ones "
        "after it. Empty query — the whole «Моё любимое». Returns what started playing, or that it is not in the library. "
        "Volume cannot be changed from here (iOS allows only the phone's or the headset's buttons)."
    ),
    "parameters": {
        "type": "object",
        "properties": {"query": {"type": "string", "description": "Artist, album or track; empty for «Моё любимое»."}},
        "required": [],
    },
}

MUSIC_CONTROL_SCHEMA = {
    "name": "phone_music_control",
    "description": "Control the music on the owner's iPhone: pause, resume, next (next track), previous.",
    "parameters": {
        "type": "object",
        "properties": {"action": {"type": "string", "enum": ["pause", "resume", "next", "previous"]}},
        "required": ["action"],
    },
}

MUSIC_STATUS_SCHEMA = {
    "name": "phone_music_status",
    "description": "What plays on the owner's iPhone now (track, artist, quality, playing or paused) and how big the library is.",
    "parameters": {"type": "object", "properties": {}},
}

STOP_SCHEMA = {
    "name": "phone_route_stop",
    "description": "End the guidance on the owner's iPhone navigator and clear the route.",
    "parameters": {"type": "object", "properties": {}},
}


def _bridge() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) / "phone-bridge" if data else None


def available() -> bool:
    """The tools exist only in a gateway started by Vera (it sets VERA_DATA)."""
    return _bridge() is not None


def _out(payload: dict[str, Any]) -> str:
    return json.dumps(payload, ensure_ascii=False)


def request(action: str, destination: Optional[str] = None, start: bool = False,
            bridge: Optional[Path] = None, wait: float = WAIT_SECONDS, query: Optional[str] = None) -> dict[str, Any]:
    """Drop a request for the phone and wait for its answer; never raises."""
    bridge = bridge or _bridge()
    if bridge is None:
        return {"ok": False, "text": "Вера не передала путь к своим данным (VERA_DATA) — шлюз запущен не Верой"}
    if not phone_alive(bridge):
        return {"ok": False, "text": "телефона нет на связи с ядром — приложение Вера на iPhone закрыто или без сети"}
    rid = uuid.uuid4().hex
    commands, results = bridge / "commands", bridge / "results"
    try:
        commands.mkdir(parents=True, exist_ok=True)
        tmp = commands / f".{rid}.tmp"
        body = {"id": rid, "action": action, "destination": destination, "start": bool(start)}
        if query is not None:
            body["query"] = query
        tmp.write_text(json.dumps(body, ensure_ascii=False), encoding="utf-8")
        tmp.rename(commands / f"{rid}.json")
    except OSError as e:
        return {"ok": False, "text": f"не смог передать запрос Вере: {e}"}
    answer = results / f"{rid}.json"
    deadline = time.monotonic() + wait
    while time.monotonic() < deadline:
        if answer.exists():
            try:
                got = json.loads(answer.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                time.sleep(POLL_SECONDS)
                continue
            answer.unlink(missing_ok=True)
            return {"ok": bool(got.get("ok")), "text": str(got.get("text", ""))}
        time.sleep(POLL_SECONDS)
    (commands / f"{rid}.json").unlink(missing_ok=True)
    return {"ok": False, "text": "телефон не ответил за 30 с"}


def phone_alive(bridge: Path, now: Optional[float] = None) -> bool:
    try:
        at = (bridge / "phone-alive").stat().st_mtime
    except OSError:
        return False
    return (time.time() if now is None else now) - at < PHONE_ALIVE_SECONDS


def _touch_alive(bridge: Path) -> None:
    try:
        bridge.mkdir(parents=True, exist_ok=True)
        (bridge / "phone-alive").touch()
    except OSError:
        pass


def take(params: Any = None, bridge: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-phone.take` {wait} → {ok, commands: [...]}: the requests waiting for the phone, oldest first;
    with none, waits up to `wait` seconds (≤ 20) for one. Each command is handed out once."""
    p = params if isinstance(params, dict) else {}
    bridge = bridge or _bridge()
    if bridge is None:
        return {"ok": False, "commands": []}
    try:
        wait = min(max(float(p.get("wait", 0) or 0), 0.0), TAKE_WAIT_MAX)
    except (TypeError, ValueError):
        wait = 0.0
    commands = bridge / "commands"
    deadline = time.monotonic() + wait
    while True:
        _touch_alive(bridge)
        out = []
        files = sorted(commands.glob("*.json"), key=lambda f: f.stat().st_mtime) if commands.is_dir() else []
        for f in files:
            try:
                cmd = json.loads(f.read_text(encoding="utf-8"))
                f.unlink()
            except (OSError, ValueError):
                continue
            if isinstance(cmd, dict):
                out.append(cmd)
        if out or time.monotonic() >= deadline:
            return {"ok": True, "commands": out}
        time.sleep(POLL_SECONDS)


def done(params: Any = None, bridge: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-phone.done` {id, ok, text}: the phone's answer to a request."""
    p = params if isinstance(params, dict) else {}
    bridge = bridge or _bridge()
    rid = str(p.get("id", ""))
    if bridge is None or not re.fullmatch(r"[0-9a-f]{32}", rid):
        return {"ok": False}
    results = bridge / "results"
    try:
        results.mkdir(parents=True, exist_ok=True)
        tmp = results / f".{rid}.tmp"
        tmp.write_text(json.dumps({"id": rid, "ok": bool(p.get("ok")), "text": str(p.get("text", ""))[:2000]},
                                  ensure_ascii=False), encoding="utf-8")
        tmp.replace(results / f"{rid}.json")
        return {"ok": True}
    except OSError:
        return {"ok": False}


def status(bridge: Optional[Path] = None, now: Optional[float] = None) -> dict[str, Any]:
    """The phone's last navigator state, with its age."""
    bridge = bridge or _bridge()
    if bridge is None:
        return {"ok": False, "text": "нет VERA_DATA — шлюз запущен не Верой"}
    try:
        nav = json.loads((bridge / "nav.json").read_text(encoding="utf-8"))
    except FileNotFoundError:
        return {"ok": False, "text": "телефон ещё не присылал состояние навигатора"}
    except (OSError, ValueError) as e:
        return {"ok": False, "text": f"не прочитал состояние навигатора: {e}"}
    now = time.time() if now is None else now
    at = nav.get("at")
    out: dict[str, Any] = {"ok": True, **{k: v for k, v in nav.items() if v is not None and k != "at"}}
    if isinstance(at, (int, float)):
        out["updated_seconds_ago"] = max(0, round(now - at))
        secs = nav.get("remainingSeconds")
        if isinstance(secs, (int, float)) and nav.get("phase") in ("ready", "guiding"):
            out["arrival_local_time"] = time.strftime("%H:%M", time.localtime(at + secs))
    return out


def handle_route(args: dict, **_: Any) -> str:
    dest = str((args or {}).get("destination") or "").strip()
    if not dest:
        return _out({"ok": False, "text": "не сказано, куда ехать"})
    return _out(request("route", destination=dest, start=bool((args or {}).get("start"))))


def handle_status(args: dict, **_: Any) -> str:
    return _out(status())


def handle_stop(args: dict, **_: Any) -> str:
    return _out(request("stop"))


MUSIC_ACTIONS = ("pause", "resume", "next", "previous")


def handle_music_play(args: dict, **_: Any) -> str:
    return _out(request("music.play", query=str((args or {}).get("query") or "").strip()))


def handle_music_control(args: dict, **_: Any) -> str:
    action = str((args or {}).get("action") or "")
    if action not in MUSIC_ACTIONS:
        return _out({"ok": False, "text": f"действие одно из: {', '.join(MUSIC_ACTIONS)}"})
    return _out(request("music." + action))


def handle_music_status(args: dict, **_: Any) -> str:
    return _out(request("music.status"))


# ── the phone's journal and state (RPC; the phone calls them over its own link to the core) ────────────────────────

DAY_RE = re.compile(r"^\d{4}-\d{2}-\d{2}$")
STREAM_RE = re.compile(r"^[a-z_]{1,24}$")
MAX_CHUNK = 1024 * 1024
ONLINE_SECONDS = 150   # the phone reports at least every minute while it is on the line


def _data() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) if data else None


def journal(params: Any = None, root: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-phone.journal` {day, stream, from, text} → {ok, size}. `from` is the byte offset of `text` in
    the phone's file; what the core already has is skipped, a gap is refused with the size to resend from."""
    p = params if isinstance(params, dict) else {}
    day, stream, text = str(p.get("day", "")), str(p.get("stream", "")), p.get("text", "")
    start = p.get("from", 0)
    if isinstance(start, float) and start.is_integer():   # JSON numbers may come as 12.0
        start = int(start)
    if not DAY_RE.match(day) or not STREAM_RE.match(stream) or not isinstance(text, str) \
            or not isinstance(start, int) or isinstance(start, bool) or start < 0:
        return {"ok": False, "error": "day, stream, from, text"}
    data = text.encode("utf-8")
    if len(data) > MAX_CHUNK:
        return {"ok": False, "error": f"не больше {MAX_CHUNK} байт за раз"}
    root = root or _data()
    if root is None:
        return {"ok": False, "error": "у шлюза нет VERA_DATA"}
    path = root / "sensors" / day / f"{stream}.jsonl"
    try:
        path.parent.mkdir(parents=True, exist_ok=True)
        size = path.stat().st_size if path.exists() else 0
        if start > size:
            return {"ok": False, "size": size, "error": "пропуск — пришли с size"}
        tail = data[size - start:]
        if tail:
            with path.open("ab") as f:
                f.write(tail)
            size += len(tail)
        return {"ok": True, "size": size}
    except OSError as e:
        return {"ok": False, "error": str(e)}


def state(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-phone.state` {talk?: {stage, paused}, nav?: {...}, device?} → {ok}. Also the phone's heartbeat."""
    p = params if isinstance(params, dict) else {}
    root = root or _data()
    if root is None:
        return {"ok": False}
    now = time.time() if now is None else now
    path = root / "phone-state.json"
    try:
        old = json.loads(path.read_text(encoding="utf-8")) if path.exists() else {}
    except (OSError, ValueError):
        old = {}
    out = {**old, "at": now}
    if isinstance(p.get("talk"), dict):
        out["talk"] = {"stage": str(p["talk"].get("stage", ""))[:20], "paused": bool(p["talk"].get("paused"))}
    if isinstance(p.get("device"), str):
        out["device"] = p["device"][:60]
    nav = p.get("nav")
    try:
        root.mkdir(parents=True, exist_ok=True)
        if isinstance(nav, dict):
            out["nav"] = nav
            (root / "phone-bridge").mkdir(parents=True, exist_ok=True)
            tmp = root / "phone-bridge" / ".nav.tmp"
            tmp.write_text(json.dumps(nav, ensure_ascii=False), encoding="utf-8")
            tmp.replace(root / "phone-bridge" / "nav.json")
        tmp = root / ".phone-state.tmp"
        tmp.write_text(json.dumps(out, ensure_ascii=False), encoding="utf-8")
        tmp.replace(path)
        return {"ok": True}
    except OSError:
        return {"ok": False}


def _last(path: Path, ok=lambda o: True) -> Optional[dict]:
    try:
        lines = path.read_text(encoding="utf-8").splitlines()
    except OSError:
        return None
    for line in reversed(lines):
        try:
            o = json.loads(line)
        except ValueError:
            continue
        if isinstance(o, dict) and ok(o):
            return o
    return None


TRACK_POINTS = 160
WEEK_DAYS = 7
WEEK_POINTS = 80


def _lines(path: Path) -> list[dict]:
    out = []
    try:
        with path.open(encoding="utf-8") as fh:
            for line in fh:
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if isinstance(o, dict):
                    out.append(o)
    except OSError:
        pass
    return out


def _today(day: Path, tz: int) -> dict[str, Any]:
    """The day in numbers and shape: steps and metres (total and by local hour, from the pedometer's hourly lines),
    the path as at most TRACK_POINTS points [lat, lon] in time order, and the places visited."""
    hours = [0] * 24
    steps = 0
    metres = 0.0
    for o in _lines(day / "steps.jsonl"):
        n = o.get("steps")
        if isinstance(n, (int, float)):
            steps += int(n)
            t = o.get("from", o.get("t"))
            if isinstance(t, (int, float)):
                hours[int((t + tz) // 3600) % 24] += int(n)
        m = o.get("meters")
        if isinstance(m, (int, float)):
            metres += float(m)
    return {"steps": steps, "metres": round(metres), "hours": hours,
            "track": _path(day, TRACK_POINTS), "visits": _visits(day)}


def _path(day: Path, limit: int) -> list[list[float]]:
    """The day's GPS points [lat, lon] in time order, thinned evenly to at most `limit` (the last one always kept)."""
    pts = [(o["t"], o["lat"], o["lon"]) for o in _lines(day / "location.jsonl")
           if all(isinstance(o.get(k), (int, float)) for k in ("t", "lat", "lon"))]
    pts.sort()
    if len(pts) > limit:
        step = len(pts) / limit
        pts = [pts[int(i * step)] for i in range(limit - 1)] + [pts[-1]]
    return [[round(la, 5), round(lo, 5)] for _, la, lo in pts]


def _visits(day: Path) -> list[list[float]]:
    return [[o["lat"], o["lon"]] for o in _lines(day / "visits.jsonl")
            if isinstance(o.get("lat"), (int, float)) and isinstance(o.get("lon"), (int, float))]


def _week(sensors: Path, days: list[str]) -> dict[str, Any]:
    """The last WEEK_DAYS days of the journal: each day's path (WEEK_POINTS at most) and the places visited, a place
    once (~100 m)."""
    week, visits, seen = [], [], set()
    for name in days[-WEEK_DAYS:]:
        d = sensors / name
        week.append({"day": name, "track": _path(d, WEEK_POINTS)})
        for la, lo in _visits(d):
            key = (round(la, 3), round(lo, 3))
            if key not in seen:
                seen.add(key)
                visits.append([la, lo])
    return {"week": week, "week_visits": visits}


def board(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-phone.board` {tz_offset?} → the iPhone tile: on the line or not, its conversation and navigator,
    the journal (today's lines by stream, days, newest write, the latest activity, charge and network; steps and metres
    by local hour, the day's path and places — `_today`) and the phone's memory."""
    root = root or _data()
    now = time.time() if now is None else now
    p = params if isinstance(params, dict) else {}
    tz = p.get("tz_offset", 0)
    tz = int(tz) if isinstance(tz, (int, float)) and not isinstance(tz, bool) and abs(tz) <= 14 * 3600 else 0
    if root is None:
        return {"ok": False}
    try:
        st = json.loads((root / "phone-state.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        st = {}
    at = st.get("at") if isinstance(st.get("at"), (int, float)) else None
    out: dict[str, Any] = {"ok": True, "online": at is not None and now - at < ONLINE_SECONDS, "seen": at,
                           "device": st.get("device"), "talk": st.get("talk"), "nav": st.get("nav")}
    sensors = root / "sensors"
    days = sorted(d.name for d in sensors.iterdir() if d.is_dir() and DAY_RE.match(d.name)) if sensors.is_dir() else []
    diary: dict[str, Any] = {"days": len(days), "today": {}, "updated": None}
    if days:
        last = sensors / days[-1]
        for f in last.glob("*.jsonl"):
            try:
                with f.open("rb") as fh:
                    diary["today"][f.stem] = sum(1 for _ in fh)
                diary["updated"] = max(diary["updated"] or 0, f.stat().st_mtime)
            except OSError:
                pass
        a = _last(last / "activity.jsonl")
        b = _last(last / "device.jsonl", lambda o: o.get("battery") is not None)
        n = _last(last / "device.jsonl", lambda o: o.get("network") is not None)
        diary["activity"] = a.get("kind") if a else None
        diary["battery"] = b.get("battery") if b else None
        diary["power"] = b.get("power") if b else None
        diary["network"] = n.get("network") if n else None
        # The phone's quick commands «Вера, …» today (its ear journal): command → count, "" — not a command.
        quick: dict[str, int] = {}
        try:
            with (last / "ears.jsonl").open(encoding="utf-8") as fh:
                for line in fh:
                    if '"quick"' not in line:
                        continue
                    try:
                        o = json.loads(line)
                    except ValueError:
                        continue
                    if o.get("ev") == "quick":
                        key = str(o.get("command") or "")
                        quick[key] = quick.get(key, 0) + 1
        except OSError:
            pass
        diary["quick"] = quick
        diary.update(_today(last, tz))
        diary.update(_week(sensors, days))
    out["diary"] = diary
    for day in reversed(days[-3:]):
        s = _last(sensors / day / "device.jsonl", lambda o: isinstance(o.get("storage"), dict))
        if s:
            out["storage"] = {**s["storage"], "t": s.get("t")}
            break
    return out


def register(ctx: Any) -> None:
    for name, schema, handler, emoji in (
        ("phone_route", ROUTE_SCHEMA, handle_route, "🧭"),
        ("phone_route_status", STATUS_SCHEMA, handle_status, "🛣️"),
        ("phone_route_stop", STOP_SCHEMA, handle_stop, "🏁"),
        ("phone_music_play", MUSIC_PLAY_SCHEMA, handle_music_play, "🎵"),
        ("phone_music_control", MUSIC_CONTROL_SCHEMA, handle_music_control, "⏯️"),
        ("phone_music_status", MUSIC_STATUS_SCHEMA, handle_music_status, "🎧"),
    ):
        ctx.register_tool(name=name, toolset="vera_phone", schema=schema, handler=handler, check_fn=available, emoji=emoji)
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("take", take)
        register_rpc("done", done)
        register_rpc("journal", journal)
        register_rpc("state", state)
        register_rpc("board", board)
