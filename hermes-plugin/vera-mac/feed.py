"""vera-mac · feed: the owner's «Лента» — probes of a frame the studio makes at night (mac_studio probes), watched on
his phone in the morning like a feed of shorts, each answered «нравится / не то / ок» and, if he wants, in his own words.

A working set, not an archive (the owner's rule, 2026-12-03): about ten probes are in front of him. Every probe he
answered changes on the next run — Hermes makes a new version of it (`redo_of`: liked → keep what worked, make it
better; disliked → fix; his words → by his words) or drops it and forgets (`drop`, the why goes to the taste file) —
and the set is topped up to ten unanswered. «ок» means the frame is finished: it is kept (no clean-up) and becomes a
frame of a short; the next probes may be its neighbours (`after` / `before` — the frame next to it) until the short is
whole. The phone's «сформировать» runs the same cron now (RPC feed_make → Hermes' cron trigger).

Mechanics only: Hermes decides what to try (and reads the answers to learn his taste); the Mac makes the clips; here
they are kept, handed to the phone and the answers written down.

  Mac → core   RPC feed_put     a finished probe, in chunks (the same way as studio_pic), with what it tests
  phone        RPC feed_list    the feed: newest batch first, each probe with its line, note, length, his answer
               RPC feed_get     a clip in chunks (by offset) — the phone keeps it, so it is fetched once
               RPC feed_answer  {id, choice: like|dislike|ok|"", text?} — his mark and his words
               RPC feed_make    «сформировать»: the feed's cron, now
  Hermes       mac_studio feed  what to handle (every answered probe not yet redone or dropped, with what it was and
                                his words), the finished frames, how many to add to make ten; his taste is kept by
                                Hermes in feed/вкус.md (it writes it, the plugin only names the path)
               mac_studio drop  {items: [{id, why}]} — dropped probes leave his feed

Data: $VERA_DATA/feed/ — clips/<batch>/<NN>.mp4, items.json (the index), answers.jsonl, digested.json, вкус.md.
"""
from __future__ import annotations

import base64
import json
import os
import re
import shutil
import time
from pathlib import Path
from typing import Any, Optional

NAME = re.compile(r"^[\w][\w-]{0,59}$")
CLIP = re.compile(r"^\d{2}\.mp4$")
MAX_CLIP_BYTES = 40 * 1024 * 1024
CHUNK = 512 * 1024
KEEP_DAYS = 14
LIST_LIMIT = 80
CHOICES = ("like", "dislike", "ok", "")
SET = 10                      # the working set in front of him
CRON = "Лента: пробы кадра"     # its cron — by name
MAKE_GUARD = 600
META = ("line", "caption", "picture", "style", "voice", "motion", "sound", "length", "redo_of", "after", "before",
        "scene", "cut", "shots")


def root() -> Path:
    return Path(os.environ.get("VERA_DATA", "")) / "feed"


def _read(path: Path, default: Any) -> Any:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return default


def _write(path: Path, value: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, path)


def items() -> dict[str, dict[str, Any]]:
    v = _read(root() / "items.json", {})
    return v if isinstance(v, dict) else {}


def answers() -> list[dict[str, Any]]:
    out = []
    try:
        for line in (root() / "answers.jsonl").read_text(encoding="utf-8").splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if isinstance(o, dict) and o.get("id"):
                out.append(o)
    except OSError:
        pass
    return out


def _latest(ans: list[dict[str, Any]]) -> dict[str, dict[str, Any]]:
    """His last word on each probe: the last mark, and every comment joined."""
    out: dict[str, dict[str, Any]] = {}
    for a in ans:
        o = out.setdefault(a["id"], {"choice": "", "text": []})
        if a.get("choice") in ("like", "dislike", "ok"):
            o["choice"] = a["choice"]
        if a.get("text"):
            o["text"].append(a["text"])
    return out


def _clean(now: float) -> None:
    """Clips older than two weeks go (the index keeps their words for the taste; the answers stay) — not finished
    frames: those are a short's."""
    have = items()
    done = {k for k, m in _latest(answers()).items() if m["choice"] == "ok"}
    changed = False
    for k, it in have.items():
        if it.get("file") and k not in done and now - float(it.get("t", now)) > KEEP_DAYS * 86400:
            try:
                (root() / "clips" / it["batch"] / it["file"]).unlink(missing_ok=True)
            except OSError:
                pass
            it["file"] = ""; changed = True
    if changed:
        _write(root() / "items.json", have)
        for d in (root() / "clips").glob("*"):
            if d.is_dir() and not any(d.iterdir()):
                shutil.rmtree(d, ignore_errors=True)


# MARK: RPC — the Mac

def put(params: Any = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.feed_put`: a chunk of a probe {id, batch, file, n, total, offset, data, last, line, caption,
    picture, style, voice, motion, length}; the last chunk puts it in the feed."""
    p = params if isinstance(params, dict) else {}
    rid = "".join(c for c in str(p.get("id") or "") if c.isalnum())[:32]
    batch, file = str(p.get("batch") or ""), os.path.basename(str(p.get("file") or ""))
    if not rid or not NAME.match(batch) or not CLIP.match(file):
        return {"ok": False, "error": "нет id, пачки или файла NN.mp4"}
    try:
        data = base64.b64decode(str(p.get("data") or ""), validate=True)
    except ValueError:
        return {"ok": False, "error": "не base64"}
    folder = root() / "clips" / batch
    part = folder / f".{rid}.part"
    try:
        folder.mkdir(parents=True, exist_ok=True)
        size = part.stat().st_size if part.exists() else 0
        if int(p.get("offset") or 0) != size or size + len(data) > MAX_CLIP_BYTES:
            part.unlink(missing_ok=True)
            return {"ok": False, "error": "кусок не по порядку или ролик больше 40 МБ"}
        with open(part, "ab") as f:
            f.write(data)
        if not p.get("last"):
            return {"ok": True}
        target = folder / file
        part.replace(target)
    except OSError as e:
        return {"ok": False, "error": str(e)}
    now = now or time.time()
    key = f"{batch}/{file[:2]}"
    have = items()
    have[key] = {"id": key, "batch": batch, "file": file, "n": int(p.get("n") or 0), "total": int(p.get("total") or 0),
                 "t": now, "size": target.stat().st_size,
                 **{k: (p.get(k) if k in ("length", "shots") else str(p.get(k) or "")[:1500 if k == "picture" else 600])
                    for k in META}}
    old = have.get(have[key]["redo_of"]) if have[key]["redo_of"] != key else None
    if old is not None and not old.get("handled"):
        old["handled"] = {"how": "redone", "by": key, "t": now}
    _write(root() / "items.json", have)
    _clean(now)
    return {"ok": True}


# MARK: RPC — the phone

def list_(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.feed_list`: the probes there are clips of, newest batch first (in order inside a batch),
    each with his answer so far."""
    last = _latest(answers())
    every = items()
    have = [it for it in every.values() if it.get("file") and not it.get("handled")]
    # Newest batch first (a batch is as new as its newest clip), in order inside it.
    newest: dict[str, float] = {}
    for it in have:
        newest[it["batch"]] = max(newest.get(it["batch"], 0), float(it.get("t", 0)))
    have.sort(key=lambda it: (-newest[it["batch"]], it.get("n", 0)))
    out = []
    for it in have[:LIST_LIMIT]:
        a = last.get(it["id"], {})
        prev = last.get(it.get("redo_of") or "", {})
        was = {"like": "нравилось", "dislike": "не то", "ok": "ок"}.get(prev.get("choice", ""), "")
        out.append({"id": it["id"], "batch": it["batch"], "n": it.get("n", 0), "total": it.get("total", 0),
                    "t": it.get("t", 0), "size": it.get("size", 0), "line": it.get("line", ""),
                    "note": it.get("caption", ""), "length": it.get("length") or 0,
                    "choice": a.get("choice", ""), "text": " · ".join(a.get("text", []))[-500:],
                    "redo": bool(it.get("redo_of")), "shots": int(it.get("shots") or 1),
                    "said": " · ".join(x for x in [was, " · ".join(prev.get("text", []))[-300:]] if x)})
    return {"ok": True, "items": out}


def get(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.feed_get`: {id, offset} → {data (base64, up to 512 KB), size, last}."""
    p = params if isinstance(params, dict) else {}
    it = items().get(str(p.get("id") or ""))
    if not it or not it.get("file"):
        return {"ok": False, "error": "такой пробы нет"}
    path = root() / "clips" / it["batch"] / it["file"]
    try:
        size = path.stat().st_size
        off = max(0, int(p.get("offset") or 0))
        with open(path, "rb") as f:
            f.seek(off)
            chunk = f.read(CHUNK)
    except (OSError, ValueError) as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True, "size": size, "data": base64.b64encode(chunk).decode(), "last": off + len(chunk) >= size}


def answer(params: Any = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.feed_answer`: {id, choice: like|dislike|"", text?} — his mark and his words on a probe."""
    p = params if isinstance(params, dict) else {}
    pid, choice = str(p.get("id") or ""), str(p.get("choice") or "")
    text = " ".join(str(p.get("text") or "").split())[:1000]
    if pid not in items():
        return {"ok": False, "error": "такой пробы нет"}
    if choice not in CHOICES or (not choice and not text):
        return {"ok": False, "error": "choice — like | dislike | ok, или text"}
    row = {"t": now or time.time(), "id": pid, "choice": choice, **({"text": text} if text else {})}
    try:
        root().mkdir(parents=True, exist_ok=True)
        with open(root() / "answers.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(row, ensure_ascii=False) + "\n")
    except OSError as e:
        return {"ok": False, "error": str(e)}
    return {"ok": True}


# MARK: Hermes — what to do with the feed

def _what(it: dict[str, Any]) -> str:
    return "; ".join(f"{k}: {it[k]}" for k in ("line", "caption", "picture", "style", "voice", "motion", "sound")
                     if it.get(k))


def digest(now: Optional[float] = None) -> str:
    """For Hermes' run over the feed: every answered probe not yet handled (redo or drop it), the finished frames, how
    many new ones make the set ten, the taste file. New answers since the last look are marked, so the taste file gets
    them once."""
    ans = answers()
    seen = _read(root() / "digested.json", {}).get("count", 0)
    fresh = {a["id"] for a in (ans[seen:] if isinstance(seen, int) and seen <= len(ans) else ans)}
    _write(root() / "digested.json", {"count": len(ans), "t": now or time.time()})
    have = items()
    marks = _latest(ans)
    mark = {"like": "нравится", "dislike": "не то", "ok": "ок"}
    live = {k: it for k, it in have.items() if it.get("file") and not it.get("handled")}
    todo, done = [], []
    for k, it in sorted(live.items()):
        m = marks.get(k)
        if not m:
            continue
        words = " · ".join(m["text"])
        line = (f"- {k} — {mark.get(m['choice'], 'без отметки')}{(' «' + words + '»') if words else ''}"
                f"{' (новое)' if k in fresh else ''} · {_what(it)}")
        (done if m["choice"] == "ok" else todo).append(line)
    waiting = sum(1 for k in live if k not in marks)
    taste = root() / "вкус.md"
    head = (f"Лента: перед ним {len(live)} проб — без ответа {waiting}, отвечено и ждёт тебя {len(todo)}, готовых кадров "
            f"{len(done)}. Его вкус — файл {taste} ({'есть' if taste.exists() else 'ещё нет — заведи'}).")
    out = [head]
    if todo:
        out.append(f"Обработай каждую (переделай — probes с redo_of: <id>, или выкинь — mac_studio drop):\n" + "\n".join(todo))
    else:
        out.append("Отвеченных без обработки нет.")
    if done:
        out.append("Готовые кадры («ок» — из них собирается шортс; соседние — probes с after / before: <id> и тем же "
                   "scene):\n" + "\n".join(done))
        scenes: dict[str, list[str]] = {}
        for k, it in live.items():
            if marks.get(k, {}).get("choice") == "ok" and it.get("scene") and not it.get("cut"):
                scenes.setdefault(it["scene"], []).append(k)
        cuts = {it.get("scene"): " ".join(sorted(str(it.get("cut", "")).split())) for it in have.values() if it.get("cut")}
        ready = [f"- {sc}: {' '.join(sorted(ids))}{' (склейка этих кадров уже есть)' if cuts.get(sc) == ' '.join(sorted(ids)) else ''}"
                 for sc, ids in sorted(scenes.items()) if len(ids) >= 2]
        if ready:
            out.append("Сцены, где готовых кадров два и больше — склей их (probes с cut: [ids по порядку], scene, note), "
                       "он оценит сцену целиком:\n" + "\n".join(ready))
    add = max(0, SET - waiting - len(todo))
    out.append(f"Новых проб нужно: {add} (переделки идут в счёт; чтобы без ответа было {SET}).")
    return "\n".join(out)


def drop(entries: Any, now: Optional[float] = None) -> str:
    """`mac_studio drop`: these probes leave his feed for good (their words stay for the taste)."""
    have = items()
    gone, unknown = [], []
    for e in entries if isinstance(entries, list) else []:
        pid = str((e or {}).get("id") or "") if isinstance(e, dict) else str(e)
        if pid not in have:
            unknown.append(pid); continue
        have[pid]["handled"] = {"how": "dropped", "why": str((e or {}).get("why") or "")[:300] if isinstance(e, dict) else "",
                                "t": now or time.time()}
        gone.append(pid)
    if gone:
        _write(root() / "items.json", have)
    return f"убрано из ленты: {len(gone)}" + (f"; таких нет: {', '.join(unknown)}" if unknown else "")


def make(params: Any = None, trigger: Any = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.feed_make` — «сформировать» on the phone: the feed's cron runs now (not twice in ten
    minutes)."""
    now = now or time.time()
    last = _read(root() / "make.json", {}).get("t", 0)
    if now - float(last or 0) < MAKE_GUARD:
        return {"ok": True, "text": "уже формирую — пробы придут по одной"}
    try:
        if trigger is None:
            from cron.jobs import trigger_job as trigger
        job = trigger(CRON)
    except Exception as e:  # noqa: BLE001 — the phone gets one line
        return {"ok": False, "error": f"крон ленты не запустился: {e}"}
    if not job:
        return {"ok": False, "error": f"нет крона «{CRON}»"}
    _write(root() / "make.json", {"t": now})
    return {"ok": True, "text": "формирую: Вера разберёт твои ответы и закажет пробы — Мак делает их по одной"}
