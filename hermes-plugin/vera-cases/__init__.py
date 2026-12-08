"""vera-cases — «Дела»: the owner's inbox on Vera's board (docs/cases.md).

A case is a folder `<VERA_DATA>/cases/<id>/`:
  state.json     written by the case's executor (a Hermes cron, Claude for Vera's development) — the contract:
                 {title, executor, status, updated, color, view: "bars"|"steps", numbers: [{label, value}],
                  items: [{mark, text, note}],
                  asks: [{id, text, why?, detail?, url?, choices: [..], next?: {choice: what happens then}}],
                  results: {ask id: what the executor did with the answer},
                  report: {id, t, say, text?, important?} — the latest run's result: `say` one phrase for the voice,
                  `text` the whole of it for the board; no result — no report (never «nothing found»),
                  today: [{start, end?, title, where?, url?}] — the owner's meetings (start/end: unix seconds or ISO
                  8601 with offset); the Mac shows them brightly on top of «Дела» with a countdown}
  answers.jsonl  appended here, one line per press: {t, ask, choice, text} — the executor reads it and drops the ask.
                 An ask with `reply` (a hint, e.g. «что поправить») also takes the owner's own words:
                 {t, ask, choice: "свой ответ", reply, text}.
  heard.jsonl    appended here when the owner heard a report (or read it on the board): {t, report, how}.

Cases Vera herself runs in conversation (`executor` starts with «Вера», e.g. «Вера · по разговору») have no cron to
read their answers, and the owner's Telegram chat is one session for weeks — a rule «look at your cases when a
conversation starts» never fires there. So `pre_llm_call` lays the facts into the turn: which presses on such cases have
no result yet and what the ask promised for them (`next`). Once an hour per press, in any of the owner's channels (not
in cron runs or subagents), until a result is written or the press is a week old. Facts only — what to do is Hermes'.

RPC `plugin.vera-cases.list` → every case with its asks still unanswered and its report (heard or not);
`plugin.vera-cases.answer` {case, ask, choice | reply} → appends the answer; `plugin.vera-cases.heard` {case, report, how}
→ marks the report heard. Nothing here decides what an answer means or when a report is offered: the Mac does that by
mechanics (the owner at the computer, his «да»), the executor by what it writes.
"""
from __future__ import annotations

import json
from datetime import datetime
import os
import re
import time
from pathlib import Path
from typing import Any, Optional

ID_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,40}$")
MAX_STATE = 256 * 1024
MAX_SAY = 400
MAX_TEXT = 8000
HOW = ("voice", "board")
# The owner's own words instead of a button — only where the executor asked for them (`reply` on the ask).
REPLY = "свой ответ"
MAX_REPLY = 2000


def _data() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) if data else None


def _answers(folder: Path) -> list[dict[str, Any]]:
    out = []
    try:
        with (folder / "answers.jsonl").open(encoding="utf-8") as fh:
            for line in fh:
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if isinstance(o, dict) and isinstance(o.get("ask"), str):
                    out.append(o)
    except OSError:
        pass
    return out


def _heard(folder: Path) -> set[str]:
    out = set()
    try:
        with (folder / "heard.jsonl").open(encoding="utf-8") as fh:
            for line in fh:
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if isinstance(o, dict) and isinstance(o.get("report"), str):
                    out.add(o["report"])
    except OSError:
        pass
    return out


def _report(st: dict[str, Any], folder: Path) -> Optional[dict[str, Any]]:
    """The latest run's result. A report without a phrase for the voice is no report: an executor that found nothing
    writes none, and an empty one never reaches the owner."""
    r = st.get("report")
    if not isinstance(r, dict) or not _s(r.get("id")) or not _s(r.get("say")):
        return None
    t = r.get("t")
    return {"id": r["id"], "t": t if isinstance(t, (int, float)) and not isinstance(t, bool) else None,
            "say": r["say"].strip()[:MAX_SAY], "text": (_s(r.get("text")) or "").strip()[:MAX_TEXT] or None,
            "important": r.get("important") is True, "heard": r["id"] in _heard(folder)}


def _s(v: Any) -> Optional[str]:
    return v if isinstance(v, str) and v.strip() else None


def _case(folder: Path) -> Optional[dict[str, Any]]:
    try:
        f = folder / "state.json"
        if f.stat().st_size > MAX_STATE:
            return None
        st = json.loads(f.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None
    if not isinstance(st, dict):
        return None
    answers = _answers(folder)
    done = {a["ask"] for a in answers}
    asks = [a for a in st.get("asks") or [] if isinstance(a, dict) and isinstance(a.get("id"), str)
            and a["id"] not in done and isinstance(a.get("text"), str)]
    out = {k: st.get(k) for k in ("title", "executor", "status", "updated", "color", "view")}
    out["id"] = folder.name
    out["title"] = out["title"] if isinstance(out["title"], str) else folder.name
    out["numbers"] = [n for n in st.get("numbers") or [] if isinstance(n, dict) and "label" in n][:8]
    out["items"] = [i for i in st.get("items") or [] if isinstance(i, dict) and isinstance(i.get("text"), str)][:8]
    out["asks"] = [{"id": a["id"], "text": a["text"], "why": _s(a.get("why")), "detail": _s(a.get("detail")),
                    "url": a["url"] if _s(a.get("url")) and a["url"].startswith(("https://", "http://")) else None,
                    "choices": [c for c in a.get("choices") or [] if isinstance(c, str)][:3],
                    "next": {k: v for k, v in (a.get("next") or {}).items() if isinstance(k, str) and _s(v)}
                    if isinstance(a.get("next"), dict) else {},
                    "reply": _s(a.get("reply"))} for a in asks][:10]
    # The owner's last answers and what the executor made of them (`results`; none yet — it has not read them).
    results = st.get("results") if isinstance(st.get("results"), dict) else {}
    out["answers"] = [{"ask": a["ask"], "choice": a.get("choice"), "text": _s(a.get("text")), "t": a.get("t"),
                       "reply": _s(a.get("reply")),
                       "result": _s(results.get(a["ask"]))} for a in answers[-6:]][::-1]
    out["report"] = _report(st, folder)
    out["today"] = _today(st.get("today"))
    return out


def _when(v: Any) -> Optional[float]:
    """Unix seconds from a number or an ISO 8601 time with its offset (a time without one is ambiguous — dropped)."""
    if isinstance(v, (int, float)) and not isinstance(v, bool):
        return float(v)
    if isinstance(v, str):
        try:
            d = datetime.fromisoformat(v.strip().replace("Z", "+00:00"))
        except ValueError:
            return None
        return d.timestamp() if d.tzinfo else None
    return None


def _today(v: Any) -> list[dict[str, Any]]:
    out = []
    for e in v if isinstance(v, list) else []:
        if not isinstance(e, dict) or not _s(e.get("title")) or (start := _when(e.get("start"))) is None:
            continue
        end = _when(e.get("end"))
        url = _s(e.get("url"))
        out.append({"start": start, "end": end if end and end > start else None, "title": e["title"].strip()[:120],
                    "where": (_s(e.get("where")) or "")[:80] or None,
                    "url": url if url and url.startswith(("https://", "http://")) else None})
    return sorted(out, key=lambda e: e["start"])[:8]


def list_cases(params: Any = None, root: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-cases.list` → {ok, cases: [...]}: every case folder with a readable state, the asks still
    unanswered; newest update first."""
    root = root or _data()
    if root is None:
        return {"ok": False, "error": "нет VERA_DATA"}
    base = root / "cases"
    cases = []
    if base.is_dir():
        for d in sorted(base.iterdir()):
            if d.is_dir() and ID_RE.match(d.name):
                c = _case(d)
                if c:
                    cases.append(c)
    cases.sort(key=lambda c: -(c.get("updated") or 0) if isinstance(c.get("updated"), (int, float)) else 0)
    return {"ok": True, "cases": cases}


def answer(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-cases.answer` {case, ask, choice} → {ok}: the owner pressed a button; appended to the case's
    answers.jsonl only if that ask is open and offers that choice."""
    root = root or _data()
    p = params if isinstance(params, dict) else {}
    case, ask, choice = str(p.get("case", "")), str(p.get("ask", "")), str(p.get("choice", ""))
    if root is None or not ID_RE.match(case):
        return {"ok": False, "error": "нет такого дела"}
    folder = root / "cases" / case
    c = _case(folder)
    open_ask = next((a for a in (c or {}).get("asks", []) if a["id"] == ask), None)
    if open_ask is None:
        return {"ok": False, "error": "вопрос уже закрыт или его нет"}
    reply = str(p.get("reply") or "").strip()[:MAX_REPLY]
    if reply:
        if not open_ask["reply"]:
            return {"ok": False, "error": "здесь свой ответ не предусмотрен"}
        choice = REPLY
    elif open_ask["choices"] and choice not in open_ask["choices"]:
        return {"ok": False, "error": "такого ответа нет"}
    entry = {"t": round(time.time() if now is None else now, 3), "ask": ask, "choice": choice, "text": open_ask["text"]}
    if reply:
        entry["reply"] = reply
    line = json.dumps(entry, ensure_ascii=False)
    with (folder / "answers.jsonl").open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    return {"ok": True}


def heard(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-cases.heard` {case, report, how: "voice"|"board"} → {ok}: the owner heard the case's current
    report (or marked it read on the board); appended to heard.jsonl once."""
    root = root or _data()
    p = params if isinstance(params, dict) else {}
    case, report, how = str(p.get("case", "")), str(p.get("report", "")), str(p.get("how", "voice"))
    if root is None or not ID_RE.match(case):
        return {"ok": False, "error": "нет такого дела"}
    folder = root / "cases" / case
    r = (_case(folder) or {}).get("report")
    if r is None or r["id"] != report:
        return {"ok": False, "error": "отчёт уже сменился или его нет"}
    if r["heard"]:
        return {"ok": True}
    line = json.dumps({"t": round(time.time() if now is None else now, 3), "report": report,
                       "how": how if how in HOW else "voice"}, ensure_ascii=False)
    with (folder / "heard.jsonl").open("a", encoding="utf-8") as fh:
        fh.write(line + "\n")
    return {"ok": True}


# MARK: presses waiting for Vera

OWN = "Вера"
REMIND_EVERY = 3600
REMIND_FOR = 7 * 86400
MAX_REMIND = 6


def _own(st: dict[str, Any]) -> bool:
    ex = st.get("executor")
    return isinstance(ex, str) and ex.strip().startswith(OWN)


def waiting(root: Path, now: float) -> list[dict[str, Any]]:
    """Presses on Vera's own cases without a result, a week back at most: newest last."""
    out = []
    base = root / "cases"
    if not base.is_dir():
        return out
    for d in sorted(base.iterdir()):
        if not (d.is_dir() and ID_RE.match(d.name)):
            continue
        try:
            st = json.loads((d / "state.json").read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue
        if not isinstance(st, dict) or not _own(st):
            continue
        results = st.get("results") if isinstance(st.get("results"), dict) else {}
        asks = {a["id"]: a for a in st.get("asks") or [] if isinstance(a, dict) and isinstance(a.get("id"), str)}
        last: dict[str, dict[str, Any]] = {}
        for a in _answers(d):
            last[a["ask"]] = a
        for ask, a in last.items():
            t = a.get("t")
            if _s(results.get(ask)) or not isinstance(t, (int, float)) or now - t > REMIND_FOR:
                continue
            q = asks.get(ask) or {}
            nxt = q.get("next") if isinstance(q.get("next"), dict) else {}
            out.append({"case": d.name, "title": _s(st.get("title")) or d.name, "ask": ask, "t": float(t),
                        "text": _s(a.get("text")) or _s(q.get("text")) or ask, "choice": _s(a.get("choice")) or "",
                        "reply": _s(a.get("reply")), "promised": _s(nxt.get(a.get("choice")))})
    return sorted(out, key=lambda w: w["t"])


def _reminded_file(root: Path) -> Path:
    return root / "cases" / ".reminded.json"


def reminder(root: Path, now: float) -> Optional[str]:
    """The turn's note about waiting presses, or None: each press once an hour (across channels)."""
    items = waiting(root, now)
    if not items:
        return None
    f = _reminded_file(root)
    try:
        seen = json.loads(f.read_text(encoding="utf-8"))
        seen = seen if isinstance(seen, dict) else {}
    except (OSError, ValueError):
        seen = {}
    keys = {f"{w['case']}:{w['ask']}:{w['t']}": w for w in items}
    due = [w for k, w in keys.items() if k not in seen or now - float(seen[k] or 0) >= REMIND_EVERY]
    if not due:
        return None
    for w in due:
        seen[f"{w['case']}:{w['ask']}:{w['t']}"] = now
    seen = {k: v for k, v in seen.items() if k in keys}
    try:
        tmp = f.with_suffix(".tmp")
        tmp.write_text(json.dumps(seen, ensure_ascii=False), encoding="utf-8")
        tmp.replace(f)
    except OSError:
        pass
    lines = []
    for w in due[-MAX_REMIND:]:
        when = time.strftime("%d.%m %H:%M", time.localtime(w["t"]))
        said = f"«{w['choice']}»" + (f": «{w['reply'][:300]}»" if w["reply"] else "")
        lines.append(f"• {w['title']} (cases/{w['case']}), {when}: «{w['text'][:160]}» → {said}"
                     + (f"; обещано: {w['promised'][:200]}" if w["promised"] else ""))
    return ("[Вера: нажатия владельца в «Делах», которые ведёшь ты, — без итога; это не сообщение владельца]\n"
            + "\n".join(lines) + "\n"
            "Владелец нажал и ждёт, что обещано. Сначала ответь на его реплику, потом сделай обещанное (или поручи "
            "сабагенту), впиши итог в results дела по id вопроса и сними вопрос из asks — без итога кнопка выглядит "
            "проигнорированной. Если нажатие устарело или его уже сделали — так и впиши в results.")


def pre_llm_call(session_id: str = "", platform: str = "", parent_session_id: str = "", **_: Any) -> Optional[dict]:
    if platform == "cron" or parent_session_id:
        return None
    try:
        root = _data()
        note = reminder(root, time.time()) if root else None
        return {"context": note} if note else None
    except Exception:  # never break a turn over a reminder
        return None


def register(ctx: Any) -> None:
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("list", list_cases)
        register_rpc("answer", answer)
        register_rpc("heard", heard)
    register_hook = getattr(ctx, "register_hook", None)
    if callable(register_hook):
        register_hook("pre_llm_call", pre_llm_call)
