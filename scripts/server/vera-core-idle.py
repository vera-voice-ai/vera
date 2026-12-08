#!/usr/bin/env python3
"""Is Vera's core busy? Run on the server as vera (scripts/server-deploy.sh before restarting the gateway,
scripts/core-idle.sh from the Mac before restarting Vera, whose browser Hermes may be using).

Busy when, by the vera-pulse journal ($HERMES_HOME/vera-pulse/<day>.jsonl): a model or tool call started in the last
30 minutes has not ended (an interrupted one older than that is not counted), the agent waits for the owner's answer,
or the last call ended under 20 s ago (a turn between its calls); by the gateway's state.db: a message accepted but
not finished (session_admissions not terminal — queued behind a running turn, it starts no call yet), a turn lease
held, a background subagent at work (async_delegations); or by the cron's jobs.json: a job fires within 3 min —
except a job behind a wake gate (its script named *-gate.py, e.g. «Отклики: по нажатию» every 5 min): its gate is
nothing to cut, and once it wakes the model its calls are in the journal above.

    vera-core-idle.py              print what keeps it busy; exit 0 — idle, 1 — busy
    vera-core-idle.py --wait 1800  wait up to that many seconds for idle (checks every 15 s)
"""
import datetime as dt
import json
import os
import sys
import time
from pathlib import Path

HOME = Path(os.environ.get("HERMES_HOME") or Path.home() / ".hermes")
OPEN_FOR = 30 * 60
GAP = 20
CRON_AHEAD = 3 * 60
STARTS = {"llm.start": "модель", "tool.start": "инструмент", "human.wait": "ждёт ответа"}
ENDS = {"llm.end": "llm.start", "llm.error": "llm.start", "tool.end": "tool.start", "human.done": "human.wait"}


def busy(now: float) -> list[str]:
    reasons, started, last_end = [], {}, 0.0
    for day in sorted({dt.date.fromtimestamp(now - OPEN_FOR), dt.date.fromtimestamp(now)}):
        try:
            lines = (HOME / "vera-pulse" / f"{day:%Y-%m-%d}.jsonl").read_text(encoding="utf-8").splitlines()
        except OSError:
            continue
        for line in lines:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            kind, ts = e.get("kind"), e.get("ts") or 0
            if ts < now - OPEN_FOR:
                continue
            key = e.get("call_id") or e.get("session") or ""
            # A tool called from inside execute_code is journaled with a start only, no call_id and no end; its
            # parent's own call covers it.
            if kind == "tool.start" and not e.get("call_id"):
                continue
            if kind in STARTS:
                started[(kind, key)] = (ts, e.get("name") or e.get("model") or "", e.get("platform") or "")
            elif kind in ENDS:
                started.pop((ENDS[kind], key), None)
                last_end = max(last_end, ts)
    for (kind, _), (ts, name, platform) in sorted(started.items(), key=lambda x: x[1][0]):
        reasons.append(f"{STARTS[kind]} {name} ({platform or '?'}) — {int(now - ts)} с")
    if not reasons and now - last_end < GAP:
        reasons.append(f"ход между вызовами — последний закончился {int(now - last_end)} с назад")
    try:
        import sqlite3
        db = sqlite3.connect(f"file:{HOME / 'state.db'}?mode=ro", uri=True, timeout=5)
        queued = db.execute("select count(*) from session_admissions where status != 'terminal'").fetchone()[0]
        if queued:
            reasons.append(f"сообщений в очереди шлюза: {queued}")
        leases = db.execute("select count(*) from session_turn_leases where expires_at > ?", (now,)).fetchone()[0]
        if leases:
            reasons.append(f"идёт ход (аренд хода: {leases})")
        subs = db.execute("select count(*) from async_delegations where completed_at is null").fetchone()[0]
        if subs:
            reasons.append(f"сабагентов в работе: {subs}")
        db.close()
    except Exception:
        pass
    try:
        jobs = json.loads((HOME / "cron" / "jobs.json").read_text(encoding="utf-8"))
        for j in jobs.get("jobs", []) if isinstance(jobs, dict) else jobs:
            nxt = j.get("next_run_at")
            if str(j.get("script") or "").endswith("-gate.py"):
                continue
            if j.get("enabled") and nxt:
                at = dt.datetime.fromisoformat(nxt).timestamp()
                if 0 <= at - now <= CRON_AHEAD:
                    reasons.append(f"крон «{j.get('name')}» через {int(at - now)} с")
    except (OSError, ValueError):
        pass
    return reasons


def main() -> int:
    wait = int(sys.argv[sys.argv.index("--wait") + 1]) if "--wait" in sys.argv else 0
    deadline = time.time() + wait
    said = None
    while True:
        reasons = busy(time.time())
        if not reasons:
            print("ядро свободно")
            return 0
        text = "; ".join(reasons)
        if text != said:
            print("ядро занято: " + text, flush=True)
            said = text
        if time.time() >= deadline:
            return 1
        time.sleep(15)


if __name__ == "__main__":
    sys.exit(main())
