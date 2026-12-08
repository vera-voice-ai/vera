"""vera-pulse: Hermes lifecycle hooks → sanitized JSON Lines for the Vera 0.3 board.

Observer only: every callback returns None and swallows its own errors, so the agent never notices it.
Privacy rule: no message text, tool arguments, tool results, prompts or model output leave Hermes through
this plugin — only names, opaque ids, durations, statuses and token counts (see AGENTS.md of Vera 0.3).

Live path: each line is also broadcast as `plugin.vera-pulse.event` (`hermes_cli.plugin_events`), so Vera gets
it through the gateway; the journal file stays the history and the fallback.

Schema v1, one object per line (keys absent when unknown):
    v, ts (unix seconds), kind, session, turn, call_id, name, model, provider, platform,
    status, duration_ms, tokens_in, tokens_out, detail
"""
from __future__ import annotations

import collections
import functools
import datetime as _dt
import json
import os
import sys
import threading
import time
from pathlib import Path
from typing import Any

SCHEMA = 1
_RECENT: collections.deque[dict[str, Any]] = collections.deque(maxlen=500)
_LOCK = threading.Lock()
# Starts of in-flight calls, to measure what a hook does not time itself.
_STARTED: dict[str, float] = {}


def pulse_dir() -> Path:
    """``VERA_PULSE_DIR``, else ``$HERMES_HOME/vera-pulse`` (Vera runs Hermes with its own home), else the
    profile's home as Hermes resolves it."""
    override = os.environ.get("VERA_PULSE_DIR")
    if override:
        return Path(override).expanduser()
    home = os.environ.get("HERMES_HOME")
    if not home:
        try:
            from hermes_constants import get_hermes_home
            home = str(get_hermes_home())
        except Exception:  # noqa: BLE001
            home = str(Path.home() / ".hermes")
    return Path(home).expanduser() / "vera-pulse"


def _short(value: Any, limit: int = 80) -> str | None:
    if value is None:
        return None
    text = str(value).replace("\n", " ").strip()
    return text[:limit] or None


def _broadcast(event: dict[str, Any]) -> None:
    """Push the same sanitized event to Vera live, over the gateway (`plugin.vera-pulse.event`).

    The journal stays the history and the fallback; this is the live path. Outside Hermes (tests, CLI tooling)
    there is no `hermes_cli`, and then nothing is sent.
    """
    try:
        from hermes_cli.plugin_events import broadcast_plugin_event
    except Exception:  # noqa: BLE001 — no Hermes in this process
        return
    try:
        broadcast_plugin_event("vera-pulse", "event", event)
    except Exception:  # noqa: BLE001 — an observer never breaks the agent
        pass


def _write(kind: str, **fields: Any) -> None:
    # The process too: a turn cut by a gateway restart never gets its `session.end`; `process.start` of the next
    # gateway tells the board that whatever the old process left open is over.
    event: dict[str, Any] = {"v": SCHEMA, "ts": round(time.time(), 3), "kind": kind, "pid": os.getpid()}
    for key, value in fields.items():
        if value is None or value == "":
            continue
        event[key] = value
    line = json.dumps(event, ensure_ascii=False, separators=(",", ":")) + "\n"
    with _LOCK:
        _RECENT.append(event)
        try:
            directory = pulse_dir()
            directory.mkdir(parents=True, exist_ok=True)
            with open(directory / f"{_dt.date.today():%Y-%m-%d}.jsonl", "a", encoding="utf-8") as fh:
                fh.write(line)
        except OSError:
            pass  # the board is optional; Hermes must not care
    _broadcast(event)


def _guard(fn):
    @functools.wraps(fn)
    def wrapper(*args: Any, **kwargs: Any) -> None:
        try:
            fn(*args, **kwargs)
        except Exception:  # noqa: BLE001 — an observer never breaks the agent
            pass
        return None
    return wrapper


def _usage_tokens(usage: Any) -> tuple[int | None, int | None]:
    if usage is None:
        return None, None

    def get(*names: str) -> int | None:
        for name in names:
            value = usage.get(name) if isinstance(usage, dict) else getattr(usage, name, None)
            if isinstance(value, (int, float)):
                return int(value)
        return None

    return (get("input_tokens", "prompt_tokens"), get("output_tokens", "completion_tokens"))


# --- sessions -------------------------------------------------------------------------------

@_guard
def on_session_open(session_id: str = "", platform: str = "", reason: str = "", **_: Any) -> None:
    _write("session.open", session=session_id, platform=platform, detail=_short(reason))


@_guard
def on_session_start(session_id: str = "", model: str = "", platform: str = "", **_: Any) -> None:
    _write("session.start", session=session_id, model=model, platform=platform)


@_guard
def on_session_end(session_id: str = "", turn_id: str = "", completed: Any = None, failed: Any = None,
                   interrupted: Any = None, turn_exit_reason: str = "", model: str = "", platform: str = "",
                   **_: Any) -> None:
    status = "failed" if failed else "interrupted" if interrupted else "ok" if completed else None
    _write("session.end", session=session_id, turn=turn_id, model=model, platform=platform, status=status,
           detail=_short(turn_exit_reason))


# --- model ----------------------------------------------------------------------------------

@_guard
def pre_api_request(session_id: str = "", turn_id: str = "", api_request_id: str = "", model: str = "",
                    provider: str = "", platform: str = "", approx_input_tokens: Any = None, **_: Any) -> None:
    _write("llm.start", session=session_id, turn=turn_id, call_id=api_request_id, model=model,
           provider=provider, platform=platform,
           tokens_in=int(approx_input_tokens) if isinstance(approx_input_tokens, (int, float)) else None)


@_guard
def post_api_request(session_id: str = "", turn_id: str = "", api_request_id: str = "", model: str = "",
                     provider: str = "", platform: str = "", api_duration: Any = None, finish_reason: str = "",
                     usage: Any = None, assistant_tool_call_count: Any = None, **_: Any) -> None:
    tokens_in, tokens_out = _usage_tokens(usage)
    detail = _short(finish_reason)
    if isinstance(assistant_tool_call_count, int) and assistant_tool_call_count:
        detail = f"{detail or ''} · инстр. {assistant_tool_call_count}".strip(" ·")
    _write("llm.end", session=session_id, turn=turn_id, call_id=api_request_id, model=model, provider=provider,
           platform=platform, status="ok",
           duration_ms=round(api_duration * 1000, 1) if isinstance(api_duration, (int, float)) else None,
           tokens_in=tokens_in, tokens_out=tokens_out, detail=detail)


@_guard
def api_request_error(session_id: str = "", turn_id: str = "", api_request_id: str = "", model: str = "",
                      provider: str = "", platform: str = "", api_duration: Any = None, status_code: Any = None,
                      reason: Any = None, retryable: Any = None, **_: Any) -> None:
    _write("llm.error", session=session_id, turn=turn_id, call_id=api_request_id, model=model, provider=provider,
           platform=platform, status=f"http {status_code}" if status_code else "error",
           duration_ms=round(api_duration * 1000, 1) if isinstance(api_duration, (int, float)) else None,
           detail=_short(f"{reason or ''}{' · retry' if retryable else ''}", 60))


# --- tools ----------------------------------------------------------------------------------

@_guard
def pre_tool_call(tool_name: str = "", session_id: str = "", turn_id: str = "", tool_call_id: str = "",
                  **_: Any) -> None:
    if tool_call_id:
        _STARTED[tool_call_id] = time.time()
    _write("tool.start", session=session_id, turn=turn_id, call_id=tool_call_id, name=tool_name)


@_guard
def post_tool_call(tool_name: str = "", session_id: str = "", turn_id: str = "", tool_call_id: str = "",
                   duration_ms: Any = None, status: str = "", error_type: str = "", **_: Any) -> None:
    started = _STARTED.pop(tool_call_id, None) if tool_call_id else None
    if not isinstance(duration_ms, (int, float)) and started:
        duration_ms = (time.time() - started) * 1000
    _write("tool.end", session=session_id, turn=turn_id, call_id=tool_call_id, name=tool_name,
           status=_short(status) or "ok",
           duration_ms=round(duration_ms, 1) if isinstance(duration_ms, (int, float)) else None,
           detail=_short(error_type))


# --- subagents, people, compaction ----------------------------------------------------------

@_guard
def subagent_start(parent_session_id: str = "", child_session_id: str = "", child_role: str = "", **_: Any) -> None:
    _write("subagent.start", session=parent_session_id, call_id=child_session_id, name=_short(child_role) or "сабагент")


@_guard
def subagent_stop(parent_session_id: str = "", child_session_id: str = "", child_role: str = "",
                  child_status: str = "", duration_ms: Any = None, **_: Any) -> None:
    _write("subagent.stop", session=parent_session_id, call_id=child_session_id, name=_short(child_role) or "сабагент",
           status=_short(child_status),
           duration_ms=round(duration_ms, 1) if isinstance(duration_ms, (int, float)) else None)


@_guard
def on_human_input_request(kind: str = "", request_id: str = "", session_id: str = "", platform: str = "",
                           **_: Any) -> None:
    _write("human.wait", session=session_id, call_id=request_id, name=kind or "вопрос", platform=platform)


@_guard
def on_human_input_resolved(kind: str = "", request_id: str = "", session_id: str = "", platform: str = "",
                            outcome: str = "", **_: Any) -> None:
    _write("human.done", session=session_id, call_id=request_id, name=kind or "вопрос", platform=platform,
           status=_short(outcome))


@_guard
def post_compaction(session_id: str = "", kind: str = "", reason: str = "", before_tokens: Any = None,
                    after_tokens: Any = None, **_: Any) -> None:
    _write("compaction", session=session_id, name=_short(kind), detail=_short(reason),
           tokens_in=before_tokens if isinstance(before_tokens, int) else None,
           tokens_out=after_tokens if isinstance(after_tokens, int) else None)


HOOKS = {fn.__name__: fn for fn in (
    on_session_open, on_session_start, on_session_end,
    pre_api_request, post_api_request, api_request_error,
    pre_tool_call, post_tool_call,
    subagent_start, subagent_stop,
    on_human_input_request, on_human_input_resolved,
    post_compaction,
)}


def recent(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-pulse.recent`: the last events (`limit`, default 100)."""
    limit = 100
    if isinstance(params, dict) and isinstance(params.get("limit"), int):
        limit = max(1, min(500, params["limit"]))
    with _LOCK:
        events = list(_RECENT)[-limit:]
    return {"schema": SCHEMA, "events": events}


# --- for the board: what it used to read from Hermes' folder itself -----------------------------
# The board may run on another machine than Hermes (docs/core-on-server.md): everything it shows from Hermes' data
# comes through these methods, read here where the data lies. Same privacy rule: sizes, counts, names, statuses —
# never message text.

def _hermes_home() -> Path:
    home = os.environ.get("HERMES_HOME")
    if not home:
        try:
            from hermes_constants import get_hermes_home
            home = str(get_hermes_home())
        except Exception:  # noqa: BLE001
            home = str(Path.home() / ".hermes")
    return Path(home).expanduser()


def _journal_files(newest_first: bool = True) -> list[Path]:
    try:
        files = sorted(pulse_dir().glob("????-??-??.jsonl"))
    except OSError:
        return []
    return files[::-1] if newest_first else files


def _read_lines(path: Path) -> list[dict[str, Any]]:
    out = []
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                try:
                    event = json.loads(line)
                except ValueError:
                    continue
                if isinstance(event, dict) and isinstance(event.get("ts"), (int, float)):
                    out.append(event)
    except OSError:
        pass
    return out


def backlog(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-pulse.backlog` → {schema, events}: the journal's last lines (`limit`, default 1500, at most
    5000), oldest first — what the board shows on connect before the live lines (`plugin.vera-pulse.event`) come."""
    limit = 1500
    if isinstance(params, dict) and isinstance(params.get("limit"), int):
        limit = max(1, min(5000, params["limit"]))
    events: list[dict[str, Any]] = []
    for path in _journal_files():
        events = _read_lines(path) + events
        if len(events) >= limit:
            break
    return {"schema": SCHEMA, "events": events[-limit:]}


def _size(path: Path) -> int:
    try:
        if path.is_file():
            return path.stat().st_size
        total = 0
        for root, _dirs, files in os.walk(path):
            for name in files:
                try:
                    total += os.lstat(os.path.join(root, name)).st_size
                except OSError:
                    pass
        return total
    except OSError:
        return 0


def _visible(path: Path) -> list[str]:
    try:
        return [n for n in os.listdir(path) if not n.startswith(".")]
    except OSError:
        return []


# Hermes' own programs inside its home when it was installed there (a server): code, its Python and tools, caches.
# Not data: they come back from the lock — the memory card counts them apart.
PROGRAMS = ("hermes-agent", "tools", "installs", "cache", "lsp")


def _memory_md(home: Path) -> list[str]:
    """Hermes' memory files (`MEMORY.md`, `USER.md`): its `.lock` companions are not memory."""
    return sorted(n for n in _visible(home / "memories") if n.endswith(".md"))


def _entries(f: Path) -> int:
    """Entries in a memory file (Hermes separates them by «§») — a count, never the text."""
    try:
        return len([e for e in f.read_text(encoding="utf-8").split("§") if e.strip()])
    except OSError:
        return 0


def data_usage(home: Path) -> dict[str, Any]:
    """What Hermes keeps on disk: its data (the home without its programs), the conversation store, memory, skills,
    logs, the pulse journal; `programs` — the code, Python and caches beside it."""
    programs = sum(_size(home / p) for p in PROGRAMS)
    return {"total": max(0, _size(home) - programs), "programs": programs,
            "conversations": _size(home / "state.db") + _size(home / "state.db-wal"),
            "memory_files": len(_memory_md(home)), "memory_bytes": _size(home / "memories"),
            "memory_entries": {n: _entries(home / "memories" / n) for n in _memory_md(home)},
            "skill_dirs": len(_visible(home / "skills")), "logs": _size(home / "logs"), "pulse": _size(pulse_dir())}


def _json_file(path: Path) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def activity(tz_offset: int, days: int = 7, now: float | None = None) -> dict[str, Any]:
    """Model calls, tool calls and turns per day × hour for the last `days` days (oldest first) and today's model
    calls, in the board's time zone (`tz_offset` seconds east of UTC; the journal files are named by this machine's
    date, so the days are counted from the lines' own times)."""
    now = time.time() if now is None else now
    local_now = now + tz_offset
    today = int(local_now // 86400) * 86400 - tz_offset          # this local day's start, as unix time
    first = today - (days - 1) * 86400
    counts = [[0] * 24 for _ in range(days)]
    calls = []
    for path in _journal_files(newest_first=False):
        try:
            file_day = _dt.datetime.strptime(path.stem, "%Y-%m-%d").replace(tzinfo=_dt.timezone.utc).timestamp()
        except ValueError:
            continue
        if file_day + 2 * 86400 < first:                         # far older than the window: skip unread
            continue
        for e in _read_lines(path):
            ts = float(e["ts"])
            if ts < first:
                continue
            day = int((ts - first) // 86400)
            if day >= days:
                continue
            kind = e.get("kind")
            if kind in ("llm.start", "tool.start", "session.start"):
                counts[day][int(((ts + tz_offset) % 86400) // 3600)] += 1
            if ts >= today and kind in ("llm.end", "llm.error"):
                calls.append({"ts": ts, "ms": e.get("duration_ms") or 0, "tokens_in": e.get("tokens_in") or 0,
                              "tokens_out": e.get("tokens_out") or 0,
                              "failed": kind == "llm.error" or e.get("status") not in (None, "ok")})
    return {"days": [first + d * 86400 for d in range(days)], "counts": counts, "model_calls": calls}


def _mtime(path: Path) -> float:
    try:
        return path.stat().st_mtime
    except OSError:
        return 0.0


def today(home: Path, tz_offset: int, now: float | None = None) -> dict[str, Any]:
    """What Hermes put into its memory since the board's midnight — names and counts only, never the text:
    memory files written today (`memories/*.md`, entries split by «§») and skills created or changed today (by their
    SKILL.md; `created` when the folder itself is new today)."""
    now = time.time() if now is None else now
    since = int((now + tz_offset) // 86400) * 86400 - tz_offset
    memory = []
    for name in sorted(_visible(home / "memories")):
        f = home / "memories" / name
        if not name.endswith(".md") or _mtime(f) < since:
            continue
        try:
            text = f.read_text(encoding="utf-8")
        except OSError:
            continue
        memory.append({"file": name, "entries": _entries(f), "at": _mtime(f)})
    skills = []
    root = home / "skills"
    for skill_md in root.glob("**/SKILL.md"):
        at = _mtime(skill_md)
        if at < since:
            continue
        folder = skill_md.parent
        try:
            born = folder.stat().st_birthtime          # macOS; Linux has no birth time in stat
        except (OSError, AttributeError):
            born = None
        skills.append({"name": folder.name, "at": at, "created": born is not None and born >= since})
    skills.sort(key=lambda s: -s["at"])
    return {"since": since, "memory": memory, "skills": skills[:12]}


def paths(home: Path) -> dict[str, str]:
    """Where the core keeps things, as this process sees them: Hermes' data, the pulse journal, Vera's data beside it
    (`VERA_DATA`), the home of Hermes' processes. The board shows these instead of the Mac's own folders."""
    out = {"hermes_home": str(home), "pulse": str(pulse_dir()), "home": os.environ.get("HOME", "")}
    if os.environ.get("VERA_DATA"):
        out["vera_data"] = os.environ["VERA_DATA"]
    return out


def _process() -> dict[str, Any] | None:
    """This process (the gateway, which loads the plugin) with its children: memory and CPU time so far."""
    try:
        import psutil
        me = psutil.Process()
        procs = [me] + me.children(recursive=True)
        rss, cpu = 0, 0.0
        for p in procs:
            try:
                rss += p.memory_info().rss
                t = p.cpu_times()
                cpu += t.user + t.system
            except Exception:  # noqa: BLE001 — a child may be gone
                continue
        return {"pid": me.pid, "rss_bytes": rss, "cpu_seconds": round(cpu, 3), "processes": len(procs), "at": time.time()}
    except Exception:  # noqa: BLE001
        return None


def board(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-pulse.board` → everything the board shows from Hermes' folder, in one call:
    {ok, data_usage, skill_usage (Hermes' `skills/.usage.json` as it is), platforms (`gateway_state.json` →
    platforms), activity {days, counts, model_calls}, process {pid, rss_bytes, cpu_seconds, processes, at},
    today {since, memory [{file, entries, at}], skills [{name, at, created}]}, paths {hermes_home, pulse, home, vera_data}}.
    `tz_offset` — the board's offset from UTC in seconds (days and hours are the board's own)."""
    tz = 0
    if isinstance(params, dict) and isinstance(params.get("tz_offset"), (int, float)):
        tz = int(params["tz_offset"])
    home = _hermes_home()
    try:
        state = _json_file(home / "gateway_state.json")
        return {"ok": True, "data_usage": data_usage(home),
                "skill_usage": _json_file(home / "skills" / ".usage.json") or {},
                "platforms": (state or {}).get("platforms") if isinstance(state, dict) else {},
                "activity": activity(tz), "process": _process(), "today": today(home, tz), "paths": paths(home)}
    except Exception as exc:  # noqa: BLE001 — report, never raise
        return {"ok": False, "error": type(exc).__name__}


def _is_gateway() -> bool:
    """The process is Hermes' gateway (`hermes gateway run`, or its module), not a one-off CLI run that loads plugins too."""
    return any("gateway" in a for a in sys.argv[:3])


def register(ctx: Any) -> None:
    for name, fn in HOOKS.items():
        ctx.register_hook(name, fn)
    if _is_gateway():
        _write("process.start", name="gateway")
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("recent", recent)
        register_rpc("backlog", backlog)
        register_rpc("board", board)
