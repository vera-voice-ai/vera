#!/usr/bin/env python3
"""The case «Отклики» (docs/cases.md): the scout's «отклик» presses become texts the owner sends himself.

The owner pressed «отклик» on a scout card → the scout queues the order (cases/scout/к-отклику.jsonl). Hermes (cron
«Отклики: тексты») writes a reply for each; this script keeps the case. Each draft is a card with the order's link and
a line for his own words, in one of two modes (his decision 2026-12-03 — «где возможно, сама; где не может — только ты»):
  Вера сама   a free reply she can file through Vera's browser on the Mac (hh.ru, Habr Career): «отправь сама» —
              the cron «Отклики: по нажатию» files it within minutes; if it cannot, the card comes back as «только ты»;
  только ты   Telegram posts (a bot cannot write first), paid replies on the exchanges: he opens, pastes, sends,
              presses «отправил».
A card the owner answered and that comes back (rewritten after «поправь», returned after a failed filing, or her
doubt) gets a new ask id (`otklik-<id>-r<n>`): «Дела» hide an answered ask id for good, and the reworked card would
never reach him.
Sent ones go to the scout's register of applications (scout.py applied): the same company is not offered again.

  vera-otkliki.py pending        the queue without a text yet (or sent back for a fix), a JSON line each
  vera-otkliki.py put <id> <file> the reply for order <id> → a draft card
  vera-otkliki.py skip <id> <why> Vera would not write it (the order is closed, not his profile): the card comes back to
                                 him with why — «всё равно пиши» sends it back to her, «согласен» drops it. His
                                 «отклик» is his decision; she argues, he decides.
  vera-otkliki.py due            what waits for Vera now: «отправь сама» to file, «поправь» to rewrite (JSON lines)
  vera-otkliki.py sent <id>      she filed it (into the register)
  vera-otkliki.py failed <id> <why>  she could not file it: back to him as «только ты», with why
  vera-otkliki.py gate           for the cron's script: sync, then {"wakeAgent": …} — the model wakes only for work
  vera-otkliki.py sync           his presses taken in, the case rewritten

Paths: VERA_DATA (default ~/vera-data), SCOUT_DIR (default ~/.hermes/workspace/scout).
"""
from __future__ import annotations

import json
import os
import sqlite3
import subprocess
import sys
import time
from pathlib import Path
from typing import Any

DATA = Path(os.environ.get("VERA_DATA") or Path.home() / "vera-data")
SCOUT = Path(os.environ.get("SCOUT_DIR") or Path.home() / ".hermes" / "workspace" / "scout")
CASE = DATA / "cases" / "otkliki"
QUEUE = DATA / "cases" / "scout" / "к-отклику.jsonl"
CHOICES = ["отправил", "поправь", "не надо"]
SELF = "отправь сама"
SELF_CHOICES = [SELF, "поправь", "не надо"]
REPLY = "свой ответ"
INSIST, AGREE = "всё равно пиши", "согласен"


def ask_id(d: dict[str, Any]) -> str:
    rev = int(d.get("rev") or 1)
    return f"otklik-{d['id']}" + (f"-r{rev}" if rev > 1 else "")


def _order_id(ask: str) -> str:
    return ask[len("otklik-"):].split("-r")[0]


def _result(d: dict[str, Any], text: str) -> None:
    """What came of his answer, under the ask he answered."""
    d["result"] = text
    d.setdefault("results", {})[ask_id(d)] = text
# Where Vera files a reply herself: free, through her browser on the Mac, under his resume (sites he is logged in on).
SELF_HOSTS = ("hh.ru", "career.habr.com")


def _host(url: str | None) -> str:
    from urllib.parse import urlparse
    h = (urlparse(url or "").hostname or "").lower()
    return h


def _paid(cost: str | None) -> bool:
    """The scout's own rule: a cost that is not «бесплатно…» is a paid reply."""
    return bool(cost) and not cost.strip().lower().startswith("бесплат")


def mode(d: dict[str, Any]) -> str:
    """«vera» — she can file it herself; «owner» — only he can."""
    if d.get("owner_only"):
        return "owner"
    h = _host(d.get("url"))
    own_site = any(h == s or h.endswith("." + s) for s in SELF_HOSTS)
    return "vera" if own_site and not _paid(d.get("cost")) else "owner"


def _why_owner(d: dict[str, Any]) -> str:
    if d.get("owner_only"):
        return "только ты: " + d["owner_only"]
    if _host(d.get("url")) in ("t.me", "telegram.me"):
        return "только ты: напиши автору поста в Telegram — первым писать людям Вера не может"
    if _paid(d.get("cost")):
        return f"только ты: отклик платный ({d['cost']})"
    return "только ты: на этой площадке Вера не подаёт"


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


def _lines(path: Path) -> list[dict[str, Any]]:
    out = []
    try:
        for line in path.read_text(encoding="utf-8").splitlines():
            try:
                o = json.loads(line)
            except ValueError:
                continue
            if isinstance(o, dict):
                out.append(o)
    except OSError:
        pass
    return out


def queue() -> list[dict[str, Any]]:
    """The scout's queue, once per order (the last line wins)."""
    q: dict[str, dict[str, Any]] = {}
    for o in _lines(QUEUE):
        if o.get("id") is not None:
            q[str(o["id"])] = o
    return list(q.values())


def drafts() -> dict[str, dict[str, Any]]:
    out = {}
    d = CASE / "drafts"
    if d.is_dir():
        for f in d.glob("*.json"):
            o = _read(f, None)
            if isinstance(o, dict) and o.get("id"):
                out[str(o["id"])] = o
    return out


def _order_text(oid: str) -> str:
    """What the order says, from the scout's base (hh does not answer the server; the scout kept the text)."""
    try:
        c = sqlite3.connect(f"file:{SCOUT / 'scout.db'}?mode=ro", uri=True)
        row = c.execute("SELECT text FROM opportunities WHERE id = ?", (int(oid),)).fetchone()
        return (row[0] or "")[:2500] if row else ""
    except (sqlite3.Error, ValueError):
        return ""


def pending() -> list[dict[str, Any]]:
    have = drafts()
    out = []
    # The latest presses first: a run takes at most a few, and the fresh orders go stale fastest.
    for o in reversed(queue()):
        d = have.get(str(o["id"]))
        if d and d.get("status") != "fix":
            continue
        item = {k: o.get(k) for k in ("id", "title", "url", "source", "company", "cost")}
        item["order"] = _order_text(str(o["id"]))
        if d:
            item["fix"] = d.get("fix") or "поправить (без подробностей)"
            item["previous"] = d.get("text")
        out.append(item)
    return out


def put(oid: str, text: str, now: float | None = None) -> None:
    o = next((q for q in queue() if str(q["id"]) == oid), None)
    if o is None:
        raise SystemExit(f"заказа {oid} нет в очереди отклика")
    text = text.strip()
    if not 50 <= len(text) <= 4000:
        raise SystemExit(f"длина текста {len(text)}, нужно 50–4000 знаков")
    old = drafts().get(oid) or {}
    _write(CASE / "drafts" / f"{oid}.json", {"id": oid, "title": (o.get("title") or "").strip(), "url": o.get("url"),
                                           "source": o.get("source"), "company": o.get("company"), "cost": o.get("cost"),
                                           "text": text, "status": "draft", "t": now or time.time(),
                                           "rev": old.get("rev", 1), "results": old.get("results", {})})
    write_state(now)


def skip(oid: str, why: str, now: float | None = None) -> None:
    o = next((q for q in queue() if str(q["id"]) == oid), None)
    if o is None:
        raise SystemExit(f"заказа {oid} нет в очереди отклика")
    old = drafts().get(oid) or {}
    _write(CASE / "drafts" / f"{oid}.json", {"id": oid, "title": (o.get("title") or "").strip(), "url": o.get("url"),
                                           "source": o.get("source"), "company": o.get("company"), "cost": o.get("cost"),
                                           "text": "", "status": "doubt", "doubt": why.strip()[:300] or "без причины",
                                           "t": now or time.time(), "rev": old.get("rev", 1),
                                           "results": old.get("results", {})})
    write_state(now)


def sync(now: float | None = None, applied=None) -> int:
    """His presses: «отправил» → sent (and into the scout's register), «поправь» / his words → back for a fix,
    «не надо» → dropped."""
    now = now or time.time()
    seen_f = CASE / "seen.json"
    seen = set(_read(seen_f, []))
    have = drafts()
    new = 0
    for a in _lines(CASE / "answers.jsonl"):
        key = f"{a.get('t')}:{a.get('ask')}"
        if key in seen or not str(a.get("ask", "")).startswith("otklik-"):
            continue
        seen.add(key); new += 1
        d = have.get(_order_id(str(a["ask"])))
        if not d or a["ask"] != ask_id(d) or d.get("status") not in ("draft", "doubt"):
            continue
        choice, reply = a.get("choice"), a.get("reply") if isinstance(a.get("reply"), str) else None
        if d["status"] == "doubt":
            if choice == AGREE and not reply:
                d.update(status="dropped"); _result(d, "согласен — не пишу: " + d.get("doubt", "")[:150])
            else:
                d.update(status="fix", fix="владелец настаивает, напиши отклик несмотря на «" + d.get("doubt", "")[:200]
                         + "»" + (f"; его слова: {reply}" if reply else ""))
                _result(d, "напишу всё равно" + (f": {reply[:100]}" if reply else ""))
        elif choice == SELF:
            d.update(status="to_send"); _result(d, "подаю через Браузер Веры на Маке — в ближайшие минуты")
        elif choice == "отправил":
            d.update(status="sent", sent_at=now); _result(d, "отправлен — записала в реестр, в эту компанию больше не предложу")
            (applied or _applied)(d)
        elif choice == "поправь" or choice == REPLY:
            d.update(status="fix", fix=reply)
            _result(d, "перепишу" + (f": {reply[:100]}" if reply else " — скажи, что не так"))
        else:
            d.update(status="dropped"); _result(d, "не отправляю")
        _write(CASE / "drafts" / f"{d['id']}.json", d)
    _write(seen_f, sorted(seen))
    write_state(now)
    return new


def _answered() -> set[str]:
    """Ask ids whose answers sync has taken in (an answer not yet taken in will be, on the old id)."""
    return {k.split(":", 1)[1] for k in _read(CASE / "seen.json", []) if ":" in k}


def due() -> list[dict[str, Any]]:
    """What Vera has to do now: file the «отправь сама», rewrite the «поправь»."""
    out = []
    for d in drafts().values():
        if d.get("status") == "to_send":
            out.append({"do": "send", **{k: d.get(k) for k in ("id", "title", "url", "source", "company", "text")}})
    for item in pending():
        if item.get("fix"):
            out.append({"do": "fix", **item})
    return out


def mark(oid: str, status: str, why: str = "", now: float | None = None, applied=None) -> None:
    d = drafts().get(oid)
    if d is None or d.get("status") != "to_send":
        raise SystemExit(f"отклика {oid} нет среди «отправь сама»")
    if status == "sent":
        d.update(status="sent", sent_at=now or time.time(), by="vera")
        _result(d, "подала сама через Браузер Веры" + (f" — {why}" if why else "") + "; в реестре")
        (applied or _applied)(d)
    else:
        d.update(status="draft", owner_only=why.strip()[:160] or "не вышло подать")
        _result(d, "не смогла подать: " + (why.strip()[:160] or "без причины") + " — отправь сам")
    _write(CASE / "drafts" / f"{oid}.json", d)
    write_state(now)


def _applied(d: dict[str, Any]) -> None:
    if d.get("url"):
        subprocess.run([sys.executable, str(SCOUT / "scout.py"), "applied", d["url"], "", d.get("company") or ""],
                       cwd=SCOUT, capture_output=True, timeout=60)


def write_state(now: float | None = None) -> None:
    now = now or time.time()
    have = drafts()
    answered = _answered()
    for d in have.values():       # back to him after an answer — under a new ask id, or «Дела» would hide it
        if d.get("status") in ("draft", "doubt") and ask_id(d) in answered:
            while ask_id(d) in answered:
                d["rev"] = int(d.get("rev") or 1) + 1
            _write(CASE / "drafts" / f"{d['id']}.json", d)
    q = queue()
    doubts = sorted((d for d in have.values() if d.get("status") == "doubt"), key=lambda d: d.get("t", 0))
    ready = sorted((d for d in have.values() if d.get("status") == "draft"), key=lambda d: d.get("t", 0))
    sent = sorted((d for d in have.values() if d.get("status") == "sent"), key=lambda d: d.get("sent_at", 0))
    sending = [d for d in have.values() if d.get("status") == "to_send"]
    waiting = sum(1 for o in q if str(o["id"]) not in have or have[str(o["id"])].get("status") == "fix")
    asks = []
    for d in ready:
        own = mode(d) == "vera"
        asks.append({"id": ask_id(d),
                     "text": ("Вера может сама · " if own else "Только ты · ") + d["title"][:90],
                     "why": d["text"], "url": d.get("url"),
                     "detail": " · ".join(x for x in (("Вера подаст через свой браузер, бесплатно" if own else _why_owner(d)),
                                                      d.get("source"), d.get("cost")) if x),
                     "choices": SELF_CHOICES if own else CHOICES, "reply": "что поправить или свой вариант",
                     "next": {SELF: "подам через Браузер Веры на Маке в ближайшие минуты; не выйдет — верну тебе с причиной",
                              "отправил": "запишу в реестр: в эту компанию больше не предложу",
                              "поправь": "перепишу в ближайшие минуты — напиши, что не так",
                              "не надо": "уберу, похожие учту"}})
    for d in doubts:
        asks.append({"id": ask_id(d), "text": "Вера не стала писать · " + d["title"][:90],
                     "why": d.get("doubt"), "url": d.get("url"),
                     "detail": " · ".join(x for x in ("ты нажал «отклик» у Скаута", d.get("source")) if x),
                     "choices": [INSIST, AGREE], "reply": "что сказать Вере",
                     "next": {INSIST: "напишу отклик в ближайшие минуты, карточка придёт сюда",
                              AGREE: "уберу, похожие учту"}})
    st = {"title": "Отклики", "executor": "Скаут · тексты — крон Hermes 02:30, подача и правки — по нажатию", "updated": now, "color": "ok",
          "view": "steps",
          "status": (f"подаю {len(sending)}" if sending else f"ждут тебя {len(ready) + len(doubts)}" if ready or doubts
                     else "пишу тексты" if waiting else "очередь пуста"),
          "numbers": [{"label": "ждут текста", "value": waiting}, {"label": "готово", "value": len(ready)},
                      {"label": "Вера подаёт", "value": len(sending)}, {"label": "отправлено", "value": len(sent)}],
          "items": [{"mark": time.strftime("%d.%m", time.localtime(d.get("sent_at", now))), "text": d["title"][:110],
                     "note": ("подала Вера · " if d.get("by") == "vera" else "") + (d.get("source") or "")}
                    for d in reversed(sent[-4:])],
          "asks": asks[:10],
          "results": {k: v for d in have.values() for k, v in
                      (({f"otklik-{d['id']}": d["result"]} if d.get("result") else {}) | (d.get("results") or {})).items()}}
    if ready or doubts:
        own = sum(1 for d in ready if mode(d) == "vera")
        say = (f"Готовы тексты откликов: {len(ready)} — в Делах." if ready else "") + (
            f" {own} могу подать сама, нажми «отправь сама»." if own else "") + (
            f" {len(ready) - own} — только ты." if len(ready) > own else "") + (
            f" По {len(doubts)} я бы не писала — скажи, согласен ли." if doubts else "")
        st["report"] = {"id": "otkliki-" + "-".join(ask_id(d) for d in ready + doubts), "t": now, "say": say.strip(),
                        "text": "\n".join(f"• {d['title']} — {d.get('url') or ''}" for d in ready)
                        + "".join(f"\n• не стала писать: {d['title']} — {d.get('doubt')}" for d in doubts)}
    _write(CASE / "state.json", st)


def main(argv: list[str]) -> None:
    cmd = argv[1] if len(argv) > 1 else "sync"
    if cmd == "pending":
        for item in pending():
            print(json.dumps(item, ensure_ascii=False))
    elif cmd == "put" and len(argv) == 4:
        put(argv[2], Path(argv[3]).read_text(encoding="utf-8"))
        print(f"черновик отклика {argv[2]} — в «Делах»")
    elif cmd == "skip" and len(argv) >= 4:
        skip(argv[2], " ".join(argv[3:]))
        print(f"заказ {argv[2]} — без отклика, причина видна на доске")
    elif cmd == "due":
        for item in due():
            print(json.dumps(item, ensure_ascii=False))
    elif cmd == "sent" and len(argv) >= 3:
        mark(argv[2], "sent", " ".join(argv[3:]))
        print(f"отклик {argv[2]} — подан, в реестре")
    elif cmd == "failed" and len(argv) >= 4:
        mark(argv[2], "failed", " ".join(argv[3:]))
        print(f"отклик {argv[2]} — вернула владельцу")
    elif cmd == "gate":
        sync()
        work = due()
        print(json.dumps({"wakeAgent": bool(work), "context": {"send": sum(1 for w in work if w["do"] == "send"),
                                                               "fix": sum(1 for w in work if w["do"] == "fix")}}))
    elif cmd == "sync":
        print(f"ответов новых: {sync()}")
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main(sys.argv)
