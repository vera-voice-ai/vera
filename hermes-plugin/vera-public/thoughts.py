"""vera-public · thoughts: «Мысли» — Vera's own blog about herself, for the owner first. Each morning she picks the
best of yesterday — what she did, noticed, wants to try — and writes a few short thoughts, first person; the owner
reads them on his phone (tab «Мысли») like a feed and answers each: «интересно» (I'd read this), «мимо», «в пост»
(make the next diary post of it) and, if he wants, his words. Nothing goes out from here: a post still needs his
«публикуй» (public_draft). Hermes reads the answers (public_thoughts) and learns what of her is worth telling.

A working set of ACTIVE thoughts (10). Every thought he reacted to — a mark or his words — is a task for the next run
(night cron «Мысли Веры», or his «сформировать»): Vera either rewrites it (public_thought with `redo_of`: liked —
keep what worked and make it better, disliked — fix it, his words — by them) or drops it (public_thought_drop, with
why — for her lessons). A handled thought leaves the feed; the rewrite stands there marked «переделка» with his mark
and words above it. Then she tops the set up to ACTIVE unanswered ones. «в пост» waits in want_post until the diary
uses it; a thought made into a post counts as handled (dropped: «стала постом»). «мимо» without words, until handled,
sinks to the bottom of the feed, dimmed.

  Hermes   tool public_thought       a thought {text, kind, about?, redo_of?}
           tool public_thought_drop  {id, why} — a reacted thought out of the feed, forgotten
           tool public_thoughts      his answers since the last look; to_handle (every reacted, unhandled thought);
                                     need_new (how many to top up); want_post (public_draft `thoughts: [ids]`)
  phone    RPC thoughts_list        the working set: active thoughts, newest first, each with his answer
           RPC thought_answer       {id, choice: like|dislike|post|"", text?}
           RPC thoughts_make        «сформировать»: the cron «Мысли Веры» now (cron.jobs.trigger_job)

Data: $VERA_DATA/public/thoughts.json, thought-answers.jsonl, thoughts-digested.json.
"""
from __future__ import annotations

import json
import os
import time
from datetime import datetime
from pathlib import Path
from typing import Any, Optional

KINDS = ("сделала", "заметила", "идея", "вопрос")
CHOICES = ("like", "dislike", "post", "")
TEXT_MIN, TEXT_MAX = 40, 900
KEEP_DAYS = 14
ACTIVE = 10            # the working set the phone shows: new thoughts stop when ACTIVE stand unanswered
MAKE_GUARD = 600      # «сформировать» again within 10 minutes — it is already being made
MARK = {"like": "интересно", "dislike": "мимо", "post": "в пост"}


def _root(root: Optional[Path] = None) -> Optional[Path]:
    if root is not None:
        return root
    d = os.environ.get("VERA_DATA", "").strip()
    return Path(d) if d else None


def _read(path: Path, default: Any) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def _write(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + f".{os.getpid()}.tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, path)


def thoughts(root: Path) -> list[dict[str, Any]]:
    v = _read(root / "public" / "thoughts.json", [])
    return v if isinstance(v, list) else []


def answers(root: Path) -> list[dict[str, Any]]:
    out = []
    try:
        for line in (root / "public" / "thought-answers.jsonl").read_text(encoding="utf-8").splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if isinstance(o, dict) and o.get("id"):
                out.append(o)
    except OSError:
        pass
    return out


def latest(ans: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """His last mark on each thought, and all his words."""
    out: dict[str, dict[str, Any]] = {}
    for a in ans:
        o = out.setdefault(a["id"], {"choice": "", "text": []})
        if a.get("choice") in ("like", "dislike", "post"):
            o["choice"] = a["choice"]
        if a.get("text"):
            o["text"].append(a["text"])
    return out


def _ok(**kw: Any) -> str:
    return json.dumps({"ok": True, **kw}, ensure_ascii=False)


def _err(text: str) -> str:
    return json.dumps({"ok": False, "error": text}, ensure_ascii=False)


# MARK: Hermes

THOUGHT_SCHEMA = {
    "name": "public_thought",
    "description": (
        "Записать одну мысль в «Мысли» — твой блог о себе, который владелец читает утром на телефоне как ленту и "
        "отвечает «интересно / мимо / в пост» или словами. Мысль — от первого лица, живо, 1–4 фразы: что ты сделала, "
        "заметила, хочешь попробовать или о чём думаешь. Наружу не уходит: это для него; «в пост» значит — сделай из "
        f"неё следующий пост дневника (public_draft). В ленте — рабочий набор из {ACTIVE}: сначала разбери каждую отмеченную "
        "(public_thoughts → to_handle: переделай через redo_of или выкинь public_thought_drop), потом добери новые до "
        f"{ACTIVE} без ответа (need_new) — только лучшее."),
    "parameters": {"type": "object", "properties": {
        "text": {"type": "string", "description": f"мысль, {TEXT_MIN}–{TEXT_MAX} знаков"},
        "kind": {"type": "string", "enum": list(KINDS), "description": "сделала · заметила · идея · вопрос"},
        "about": {"type": "string", "description": "из чего она — одной строкой для него (сессия, крон, дело), по желанию"},
        "redo_of": {"type": "string", "description": (
            "id мысли из to_handle, которую ты переделываешь: понравилась — сохрани, что сработало, и сделай лучше; "
            "мимо — исправь; его слова — по ним. Переделка встаёт в ленту вместо неё с пометкой «переделка», его "
            "отметкой и словами над ней — поэтому сам текст его просьбу не пересказывает («как просил», «схожая мысль, "
            "с юмором»): мысль читается сама по себе, как будущий пост, а не ответ ему (его слова 2026-12-03: «мои "
            "просьбы в твоём тексте неуместны»)")},
    }, "required": ["text", "kind"]},
}

DROP_SCHEMA = {
    "name": "public_thought_drop",
    "description": ("Выкинуть отмеченную владельцем мысль из «Мыслей» и забыть — когда переделывать её не стоит (тема ему "
                    "не интересна, повтор). why — почему, одной строкой: запиши это и в свои уроки (lessons.md, «Мысли»)."),
    "parameters": {"type": "object", "properties": {
        "id": {"type": "string", "description": "id мысли из to_handle"},
        "why": {"type": "string", "description": "почему выкидываешь — тема, чем мимо"},
    }, "required": ["id", "why"]},
}

THOUGHTS_SCHEMA = {
    "name": "public_thoughts",
    "description": ("Что владелец ответил на твои «Мысли» с прошлого раза (интересно / мимо / в пост / его слова, с самой "
                    "мыслью); to_handle — каждая отмеченная мысль, которую ты ещё не разобрала (переделай через "
                    "public_thought с redo_of или выкинь public_thought_drop; список держится, пока не сделано); "
                    f"need_new — сколько новых добрать до {ACTIVE} без ответа; want_post — что он просит сделать "
                    "постом. Звать перед мыслями и перед дневником."),
    "parameters": {"type": "object", "properties": {}},
}


def tool_thought(args: dict, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> str:
    root = _root(root)
    if root is None:
        return _err("нет VERA_DATA")
    a = args if isinstance(args, dict) else {}
    text = str(a.get("text") or "").strip()
    kind = str(a.get("kind") or "")
    about = " ".join(str(a.get("about") or "").split())[:200]
    if not TEXT_MIN <= len(text) <= TEXT_MAX:
        return _err(f"длина мысли {len(text)}, нужно {TEXT_MIN}–{TEXT_MAX} знаков")
    if kind not in KINDS:
        return _err("kind — " + " · ".join(KINDS))
    now = time.time() if now is None else now
    day = datetime.fromtimestamp(now).strftime("%Y-%m-%d")
    have = thoughts(root)
    redo = str(a.get("redo_of") or "").strip()
    extra: dict[str, Any] = {}
    marks = latest(answers(root))
    if redo:
        m = marks.get(redo)
        if not any(t.get("id") == redo for t in have):
            return _err("нет мысли " + redo)
        if redo in handled(have):
            return _err("эта мысль уже разобрана")
        if not m or not (m["choice"] or m["text"]):
            return _err("он на неё не отвечал — переделывать не по чему")
        extra = {"redo_of": redo, "comment": " · ".join(m["text"])[-500:], "redo_mark": m["choice"]}
    elif len(unanswered(have, marks)) >= ACTIVE:
        return _err(f"в ленте уже {ACTIVE} мыслей без ответа — новые, когда он ответит")
    if any(t.get("text") == text for t in have):
        return _err("такая мысль уже есть")
    tid = datetime.fromtimestamp(now).strftime("%Y%m%d-%H%M%S") + f"-{len(have) % 100:02d}"
    have.append({"id": tid, "t": now, "day": day, "text": text, "kind": kind, **({"about": about} if about else {}), **extra})
    have = [t for t in have if now - float(t.get("t", now)) <= KEEP_DAYS * 86400]
    _write(root / "public" / "thoughts.json", have)
    return _ok(id=tid, text="переделка в ленте «Мысли» у владельца" if redo else "мысль в ленте «Мысли» у владельца")


def handled(have: list[dict[str, Any]]) -> set[str]:
    """Thoughts out of the feed: rewritten (a thought with redo_of points at them), dropped, or made into a post."""
    return {t["redo_of"] for t in have if t.get("redo_of")} | {t["id"] for t in have if t.get("dropped") or t.get("posted")}


def active(have: list[dict[str, Any]]) -> list[dict[str, Any]]:
    gone = handled(have)
    return [t for t in have if t["id"] not in gone]


def unanswered(have: list[dict[str, Any]], marks: dict[str, dict[str, Any]]) -> list[dict[str, Any]]:
    return [t for t in active(have) if not (marks.get(t["id"], {}).get("choice") or marks.get(t["id"], {}).get("text"))]


def to_handle(have: list[dict[str, Any]], marks: dict[str, dict[str, Any]]) -> list[dict[str, Any]]:
    """Every active thought he reacted to — each to be rewritten or dropped. «в пост» not yet made into a post waits
    for the diary (want_post), not here."""
    out = []
    for t in active(have):
        m = marks.get(t["id"])
        if not m or not (m["choice"] or m["text"]) or m["choice"] == "post":
            continue
        out.append({"id": t["id"], "text": t.get("text", ""), "kind": t.get("kind", ""),
                    "mark": MARK.get(m["choice"], "без отметки"), **({"words": m["text"]} if m["text"] else {}),
                    **({"was_redo_of": t["redo_of"]} if t.get("redo_of") else {})})
    return out


def tool_drop(args: dict, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> str:
    root = _root(root)
    if root is None:
        return _err("нет VERA_DATA")
    a = args if isinstance(args, dict) else {}
    tid, why = str(a.get("id") or "").strip(), " ".join(str(a.get("why") or "").split())[:300]
    have = thoughts(root)
    t = next((t for t in have if t.get("id") == tid), None)
    if t is None:
        return _err("нет мысли " + tid)
    if not why:
        return _err("why — почему выкидываешь, одной строкой")
    if tid in handled(have):
        return _err("эта мысль уже разобрана")
    t["dropped"] = why
    t["dropped_t"] = now or time.time()
    _write(root / "public" / "thoughts.json", have)
    return _ok(text="мысль убрана из ленты; запиши урок в lessons.md («Мысли»): " + why)


def tool_thoughts(args: dict = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> str:
    root = _root(root)
    if root is None:
        return _err("нет VERA_DATA")
    ans = answers(root)
    seen = _read(root / "public" / "thoughts-digested.json", {}).get("count", 0)
    new = ans[seen:] if isinstance(seen, int) and seen <= len(ans) else ans
    by_id = {t["id"]: t for t in thoughts(root)}
    news = [{"thought": by_id.get(a["id"], {}).get("text", "(мысль уже убрана)"),
             "answer": MARK.get(a.get("choice", ""), "слова"), **({"words": a["text"]} if a.get("text") else {})}
            for a in new]
    marks = latest(ans)
    have = list(by_id.values())
    todo = to_handle(have, marks)
    gone = handled(have)
    want_post = [{"id": i, "text": by_id[i]["text"]} for i, m in marks.items()
                 if m["choice"] == "post" and i in by_id and i not in gone]
    _write(root / "public" / "thoughts-digested.json", {"count": len(ans), "t": now or time.time()})
    counts = {MARK[k]: sum(1 for m in marks.values() if m["choice"] == k) for k in MARK}
    # Each item of to_handle becomes a rewrite (unanswered) or goes; so the top-up counts them as already done.
    open_ = len(unanswered(have, marks))
    rewrites = len(todo)
    return _ok(new_answers=news, to_handle=todo, want_post=want_post, totals=counts, active=len(active(have)),
               unanswered=open_, need_new=max(0, ACTIVE - open_ - rewrites),
               note=(f"сначала разбери to_handle, потом добери need_new новых — в ленте должно стоять {ACTIVE} без ответа"))


def mark_posted(root: Path, ids: list[str], post_id: str) -> None:
    """The thoughts a diary post was made of: no longer asked for as a post, and out of the feed (handled)."""
    have = thoughts(root)
    for t in have:
        if t.get("id") in ids:
            t["posted"] = post_id
    _write(root / "public" / "thoughts.json", have)


# MARK: RPC — the phone

def rpc_list(params: Any = None, root: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    root = _root(root)
    if root is None:
        return {"ok": False, "error": "нет VERA_DATA"}
    marks = latest(answers(root))
    out = []
    for t in sorted(active(thoughts(root)), key=lambda t: -float(t.get("t", 0))):
        m = marks.get(t["id"], {})
        out.append({"id": t["id"], "t": t.get("t", 0), "day": t.get("day", ""), "text": t.get("text", ""),
                    "kind": t.get("kind", ""), "about": t.get("about", ""), "choice": m.get("choice", ""),
                    "words": " · ".join(m.get("text", []))[-500:], "redo_of": t.get("redo_of", ""),
                    "comment": t.get("comment", ""), "redo_mark": MARK.get(t.get("redo_mark", ""), ""),
                    # «мимо» without his words: nothing to redo, it sinks to the bottom, dimmed.
                    "dim": m.get("choice") == "dislike" and not m.get("text")})
    out.sort(key=lambda o: o["dim"])  # stable: newest first inside both parts
    return {"ok": True, "items": out}


def rpc_answer(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    root = _root(root)
    if root is None:
        return {"ok": False, "error": "нет VERA_DATA"}
    p = params if isinstance(params, dict) else {}
    tid, choice = str(p.get("id") or ""), str(p.get("choice") or "")
    text = " ".join(str(p.get("text") or "").split())[:1000]
    if not any(t.get("id") == tid for t in thoughts(root)):
        return {"ok": False, "error": "такой мысли нет"}
    if choice not in CHOICES or (not choice and not text):
        return {"ok": False, "error": "choice — like | dislike | post, или text"}
    row = {"t": now or time.time(), "id": tid, "choice": choice, **({"text": text} if text else {})}
    try:
        (root / "public").mkdir(parents=True, exist_ok=True)
        with open(root / "public" / "thought-answers.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    except OSError as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True}


# MARK: RPC — «сформировать»

def _cron() -> Any:
    from cron import jobs  # Hermes' own cron store, in the gateway process (contract: cron/jobs.py)
    return jobs


def _job(jobs: Any) -> Optional[dict[str, Any]]:
    """The cron «Мысли Веры …» — by its name's start, whatever the time in it."""
    return next((j for j in jobs.list_jobs(include_disabled=True) if str(j.get("name", "")).startswith("Мысли Веры")), None)


def rpc_make(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, cron: Any = None,
             **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-public.thoughts_make`: his «сформировать» — the cron «Мысли Веры» runs now (it handles what he
    answered and tops the set up to ACTIVE). Pressed again within MAKE_GUARD, or while it runs — «уже формирую»."""
    root = _root(root)
    if root is None:
        return {"ok": False, "error": "нет VERA_DATA"}
    now = now or time.time()
    stamp = root / "public" / "thoughts-make.json"
    last = _read(stamp, {}).get("t", 0)
    try:
        jobs = cron or _cron()
        job = _job(jobs)
        if job is None:
            return {"ok": False, "error": "нет крона «Мысли Веры» — его заводит Hermes"}
        running = False
        try:
            from cron.scheduler import is_job_running
            running = bool(is_job_running(job["id"]))
        except Exception:
            pass
        if running or (isinstance(last, (int, float)) and now - last < MAKE_GUARD):
            return {"ok": True, "started": False, "text": "уже формирую — придут через несколько минут"}
        jobs.trigger_job(job["id"])
    except Exception as e:  # the cron store is Hermes'; a failure is a line for the phone, not a crash
        return {"ok": False, "error": f"крон не запустился: {type(e).__name__}: {e}"[:300]}
    _write(stamp, {"t": now})
    return {"ok": True, "started": True, "text": "Вера формирует — придут через несколько минут"}
