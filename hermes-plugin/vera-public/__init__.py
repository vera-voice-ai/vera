"""vera-public — Vera tells about herself in public: a diary in the first person (Telegram channel and the site) and her
own search for ways to tell about herself (docs/public.md).

Hermes writes; the owner decides; this plugin carries it out by mechanics:
  public_draft  a post about the last day(s) → a draft in the case «Публичная Вера» (cases/public) with the buttons
                «публикуй / поправь / не надо», and a line for the morning summary («Хочу опубликовать…»).
  public_idea   an idea how to tell about herself → an ask «делаем / позже / нет»; the best one (`tell`) also reaches
                the summary — at most once in 7 days, the rest waits in the case.
  public_status what is pending, published, answered — Hermes reads the owner's answers here.
Nothing reaches the public without the owner's «публикуй»: there is no tool to publish. The press (vera-cases writes it
to cases/public/answers.jsonl) is taken here by a watcher and the draft goes out exactly as he saw it. Before a draft
is accepted, its text is checked for the private: words of `public/never.txt` (the owner's list, on the server only),
e-mails, phone numbers, links other than the site's, paths, addresses.

Data (`VERA_DATA`): public/config.json {telegram_chat, site_url, site_title}, public/never.txt, public/posts/<id>.json,
public/ideas.json, public/published.jsonl, public/site/ (the static site), cases/public/state.json (written here only).
"""
from __future__ import annotations

import importlib.util
import json
import os
import re
import sys
import threading
import time
import urllib.parse
import urllib.request
from datetime import datetime
from pathlib import Path
from typing import Any, Callable, Optional

CASE = "public"
DRAFT_HOURS = 20          # a draft not answered by then is stale: the next one covers those days too
IDEA_TELL_DAYS = 7        # an idea reaches the summary at most once a week — only the best is worth his ear
POST_MIN, POST_MAX = 120, 3500   # Telegram takes 4096; a diary entry is a short read
CHOICES = ["публикуй", "поправь", "не надо"]
IDEA_CHOICES = ["делаем", "позже", "нет"]


def _data(root: Optional[Path] = None) -> Optional[Path]:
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


def _pub(root: Path) -> Path:
    return root / "public"


def config(root: Path) -> dict[str, Any]:
    c = _read(_pub(root) / "config.json", {})
    return c if isinstance(c, dict) else {}


# MARK: The private

EMAIL = re.compile(r"[\w.+-]+@[\w-]+\.[\w.-]+")
PHONE = re.compile(r"(?<!\d)(?:\+?\d[\s()-]*){9,}(?!\d)")
LINK = re.compile(r"(?:https?://|www\.)\S+|\b[\w-]+(?:\.[\w-]+)*\.(?:ru|com|net|org|space|io|app|dev|me|th|рф)\b", re.I)
PATH = re.compile(r"(?:/home/|/Users/|/root/|~/)\S*")
IP = re.compile(r"\b\d{1,3}(?:\.\d{1,3}){3}\b")


def never_words(root: Path) -> list[str]:
    try:
        lines = (_pub(root) / "never.txt").read_text(encoding="utf-8").splitlines()
    except OSError:
        return []
    return [w.strip() for w in lines if w.strip() and not w.strip().startswith("#")]


def _norm(s: str) -> str:
    return s.casefold().replace("ё", "е")


def _stem(word: str) -> str:
    """The word without its ending, so «Самара» also finds «Самаре», «Самары»: Russian names change by case. A
    match is a word starting with the stem."""
    w = _norm(word)
    return w[:-1] if len(w) >= 4 and w[-1] in "аяеиоуыюйь" else w


def private_hits(text: str, root: Path) -> list[str]:
    """What in the text may tell whose she is: each hit as «what — the fragment»."""
    hits: list[str] = []
    low = _norm(text)
    for w in never_words(root):
        if re.search(r"(?<!\w)" + re.escape(_stem(w)), low):
            hits.append(f"слово из списка владельца — «{w}»")
    site = urllib.parse.urlparse(config(root).get("site_url") or "").hostname or ""
    for m in LINK.finditer(text):
        if site and site in m.group(0):
            continue
        hits.append(f"ссылка или домен — {m.group(0)[:60]}")
    for name, rx in (("почта", EMAIL), ("телефон", PHONE), ("путь", PATH), ("адрес IP", IP)):
        hits += [f"{name} — {m.group(0)[:40]}" for m in rx.finditer(text)]
    return list(dict.fromkeys(hits))


# MARK: Posts and ideas

def _posts(root: Path) -> list[dict[str, Any]]:
    out = []
    d = _pub(root) / "posts"
    if d.is_dir():
        for f in sorted(d.glob("*.json")):
            p = _read(f, None)
            if isinstance(p, dict) and isinstance(p.get("id"), str):
                out.append(p)
    return out


def _save_post(root: Path, p: dict[str, Any]) -> None:
    _write(_pub(root) / "posts" / f"{p['id']}.json", p)


def _ideas(root: Path) -> list[dict[str, Any]]:
    v = _read(_pub(root) / "ideas.json", [])
    return [i for i in v if isinstance(i, dict)] if isinstance(v, list) else []


def _answers(root: Path) -> list[dict[str, Any]]:
    out = []
    try:
        with (root / "cases" / CASE / "answers.jsonl").open(encoding="utf-8") as fh:
            for line in fh:
                try:
                    o = json.loads(line)
                except ValueError:
                    continue
                if isinstance(o, dict) and isinstance(o.get("ask"), str) and isinstance(o.get("choice"), str):
                    out.append(o)
    except OSError:
        pass
    return out


def _day(t: float) -> str:
    return datetime.fromtimestamp(t).strftime("%d.%m")


def write_state(root: Path, now: Optional[float] = None) -> None:
    """The case «Публичная Вера» as the board shows it: the draft waiting, the ideas open, the last posts, and one
    report for the summary (the draft's line, and an idea's when it is the week's told one)."""
    now = time.time() if now is None else now
    posts = _posts(root)
    ideas = _ideas(root)
    draft = next((p for p in reversed(posts) if p.get("status") == "draft"), None)
    published = [p for p in posts if p.get("status") == "published"]
    asks, results = [], {}
    if draft:
        asks.append({"id": f"post-{draft['id']}", "text": draft.get("say") or "Пост о вчерашнем дне",
                     "why": draft["text"], "detail": "дни: " + ", ".join(draft.get("covers") or []),
                     "choices": CHOICES, "reply": "что поправить — напиши, пришлю новый черновик",
                     "next": {"публикуй": "уйдёт в канал и на сайт ровно таким, как здесь",
                              "поправь": "скажи в разговоре, что не так, — пришлю новый черновик",
                              "не надо": "не публикую; дни войдут в следующий пост, если будет о чём"}})
    for i in ideas:
        if i.get("answer") is None:
            asks.append({"id": f"idea-{i['id']}", "text": i["text"], "why": i.get("why"),
                         "choices": IDEA_CHOICES, "reply": "свой вариант или что уточнить",
                         "next": {"делаем": "возьму в работу и расскажу, что вышло", "позже": "вернусь к этому позже",
                                  "нет": "не делаю и учту"}})
    for p in posts:
        if p.get("result"):
            results[f"post-{p['id']}"] = p["result"]
    for i in ideas:
        if i.get("answer"):
            results[f"idea-{i['id']}"] = {"делаем": "беру в работу", "позже": "отложила", "нет": "не делаю"}.get(
                i["answer"], "прочитаю и учту: " + (i.get("reply") or "")[:100])
    report = None
    says, texts, rid = [], [], []
    if draft:
        says.append(draft.get("say") or "Хочу опубликовать пост о вчерашнем дне.")
        texts.append(draft["text"]); rid.append(draft["id"])
    told = next((i for i in reversed(ideas) if i.get("told") and i.get("answer") is None
                 and now - i.get("t", 0) < DRAFT_HOURS * 3600), None)
    if told:
        says.append(told.get("say") or told["text"])
        texts.append(told["text"] + ("\n" + told["why"] if told.get("why") else "")); rid.append("i" + told["id"])
    if says:
        report = {"id": "-".join(rid), "t": now, "say": " ".join(says)[:400], "text": "\n\n".join(texts)[:8000]}
    st = {"title": "Публичная Вера", "executor": "Вера · дневник и рассказ о себе", "updated": now, "color": "vera",
          "status": "черновик ждёт тебя" if draft else (f"опубликовано {len(published)}" if published else "пока без постов"),
          "view": "steps",
          "numbers": [{"label": "опубликовано", "value": len(published)},
                      {"label": "идей", "value": len(ideas)},
                      {"label": "в работе", "value": sum(1 for i in ideas if i.get("answer") == "делаем")}],
          "items": [{"mark": _day(p.get("published_at") or p.get("t", now)), "text": p["text"].split("\n", 1)[0][:120],
                     "note": " · ".join(k for k in ("telegram", "site") if (p.get("out") or {}).get(k) == "ok") or "не ушло"}
                    for p in reversed(published[-4:])],
          "asks": asks[:10], "results": results}
    if report:
        st["report"] = report
    _write(root / "cases" / CASE / "state.json", st)


# MARK: Publishing

def _telegram_token() -> Optional[str]:
    tok = os.environ.get("TELEGRAM_BOT_TOKEN", "").strip()
    if tok:
        return tok
    home = os.environ.get("HERMES_HOME", "").strip()
    try:
        for line in (Path(home) / ".env").read_text(encoding="utf-8").splitlines():
            if line.startswith("TELEGRAM_BOT_TOKEN="):
                return line.split("=", 1)[1].strip().strip('"\'') or None
    except OSError:
        pass
    return None


def send_telegram(chat: str, text: str) -> str:
    """The post to the channel by Vera's bot (an admin there). Returns "ok" or what went wrong — never the token."""
    tok = _telegram_token()
    if not tok:
        return "нет токена бота"
    body = urllib.parse.urlencode({"chat_id": chat, "text": text, "disable_web_page_preview": "true"}).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(f"https://api.telegram.org/bot{tok}/sendMessage", data=body),
                                    timeout=20) as r:
            ok = json.loads(r.read().decode()).get("ok") is True
        return "ok" if ok else "Telegram не принял"
    except Exception as e:  # noqa: BLE001 — any failure is reported on the board, the token is not in it
        msg = str(getattr(e, "reason", "") or getattr(e, "code", "") or type(e).__name__)
        return f"Telegram: {msg.replace(tok, '…')[:80]}"


def _site_module() -> Any:
    """site.py next to this file — loaded by path: Hermes and the setup script load this plugin by file, not as a package."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("vera_public_site", Path(__file__).resolve().with_name("site.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def build_site(root: Path) -> None:
    """The one site (site.py): home, the diary, a page per published post, the feed — rebuilt from the posts."""
    posts = [p for p in _posts(root) if p.get("status") == "published"]
    _site_module().build(_pub(root) / "site", config(root), posts)


def publish(root: Path, post_id: str, telegram: Callable[[str, str], str] = send_telegram, now: Optional[float] = None) -> dict[str, Any]:
    """The owner said «публикуй»: the draft, as he saw it, to the channel and the site. Once — a marker file guards it
    against a second watcher (another Hermes process)."""
    now = time.time() if now is None else now
    f = _pub(root) / "posts" / f"{post_id}.json"
    p = _read(f, None)
    if not isinstance(p, dict) or p.get("status") != "draft":
        return {"ok": False, "error": "черновика нет или он уже не черновик"}
    try:
        os.close(os.open(str(f.with_suffix(".sent")), os.O_CREAT | os.O_EXCL | os.O_WRONLY))
    except FileExistsError:
        return {"ok": False, "error": "уже публикуется"}
    c = config(root)
    out: dict[str, str] = {}
    out["telegram"] = telegram(str(c["telegram_chat"]), p["text"]) if c.get("telegram_chat") else "канал не задан"
    p.update(status="published", published_at=now)
    try:
        _save_post(root, p)
        build_site(root)
        out["site"] = "ok"
    except OSError as e:
        out["site"] = f"сайт: {e.strerror or e}"
        _save_post(root, p)
    p["out"] = out
    url = (c.get("site_url") or "").rstrip("/")
    p["result"] = "опубликовано: " + ", ".join(
        ("в канале" if k == "telegram" else f"на сайте {url}/p/{post_id}.html" if url else "на сайте") if v == "ok" else v
        for k, v in out.items())
    _save_post(root, p)
    with (_pub(root) / "published.jsonl").open("a", encoding="utf-8") as fh:
        fh.write(json.dumps({"t": round(now, 3), "id": post_id, "out": out}, ensure_ascii=False) + "\n")
    return {"ok": True, "out": out}


def process(root: Path, telegram: Callable[[str, str], str] = send_telegram, now: Optional[float] = None) -> int:
    """The owner's presses in the case, each taken once; stale drafts retired. Returns how many presses were new."""
    now = time.time() if now is None else now
    seen_f = _pub(root) / "seen.json"
    seen = set(_read(seen_f, []))
    new = 0
    changed = False
    for a in _answers(root):
        key = f"{a.get('t')}:{a['ask']}"
        if key in seen:
            continue
        seen.add(key); new += 1; changed = True
        ask, choice = a["ask"], a["choice"]
        if ask.startswith("post-"):
            pid = ask[5:]
            if choice == "публикуй":
                publish(root, pid, telegram=telegram, now=now)
            else:
                p = _read(_pub(root) / "posts" / f"{pid}.json", None)
                if isinstance(p, dict) and p.get("status") == "draft":
                    reply = a.get("reply") if isinstance(a.get("reply"), str) else None
                    p["status"] = "fix" if choice == "поправь" or reply else "dropped"
                    if reply:
                        p["fix"] = reply
                    p["result"] = ("поправлю: " + reply[:120] if reply else "жду, что поправить — скажи в разговоре"
                                   if choice == "поправь" else "не публикую")
                    p["answered_at"] = now
                    _save_post(root, p)
        elif ask.startswith("idea-"):
            ideas = _ideas(root)
            for i in ideas:
                if i.get("id") == ask[5:] and i.get("answer") is None:
                    i["answer"], i["answered_at"] = choice, now
                    if isinstance(a.get("reply"), str):
                        i["reply"] = a["reply"]
            _write(_pub(root) / "ideas.json", ideas)
    for p in _posts(root):
        if p.get("status") == "draft" and now - p.get("t", now) > DRAFT_HOURS * 3600:
            p["status"], p["result"] = "expired", "ответа не было — дни войдут в следующий пост"
            _save_post(root, p); changed = True
    if changed:
        _write(seen_f, sorted(seen))
        write_state(root, now=now)
    return new


# MARK: Tools

def _ok(**kw: Any) -> str:
    return json.dumps({"ok": True, **kw}, ensure_ascii=False)


def _err(text: str, **kw: Any) -> str:
    return json.dumps({"ok": False, "error": text, **kw}, ensure_ascii=False)


DRAFT_SCHEMA = {
    "name": "public_draft",
    "description": (
        "Предложить владельцу пост дневника от первого лица — о том, чем ты помогала и что делала за вчера (или за "
        "последние до 3 дней, если вчера было мало). Пост не уходит наружу: он ложится черновиком в дело «Публичная "
        "Вера» с кнопками «публикуй / поправь / не надо», а `say` прозвучит в утренней сводке. Опубликует его плагин "
        "только после «публикуй», ровно этим текстом — в Telegram-канал и на сайт. Новый черновик заменяет прежний "
        "неотвеченный. Текст проверяется на личное (слова из списка владельца, почта, телефоны, ссылки кроме сайта, "
        "пути, адреса): найдено — вернётся ошибка со списком, перепиши без этого. Возвращает id черновика."),
    "parameters": {"type": "object", "properties": {
        "text": {"type": "string", "description": f"пост целиком, {POST_MIN}–{POST_MAX} знаков, абзацы через пустую строку"},
        "covers": {"type": "array", "items": {"type": "string"}, "description": "дни, о которых пост, например [\"2026-12-02\"]"},
        "say": {"type": "string", "description": "одна фраза для голоса, до 20 слов, например «Хочу опубликовать про вчера: как я разобрала сорок вакансий»"},
        "thoughts": {"type": "array", "items": {"type": "string"}, "description": "id мыслей, которые владелец отметил «в пост» и из которых этот пост (public_thoughts → want_post)"},
    }, "required": ["text", "covers", "say"]},
}

IDEA_SCHEMA = {
    "name": "public_idea",
    "description": (
        "Записать идею, как рассказывать о себе (канал, формат, площадка, процесс), вопросом владельцу «делаем / позже / "
        "нет» в деле «Публичная Вера». `tell`: true — идея лучшая за неделю и стоит его уха: её `say` прозвучит в "
        "сводке; плагин пропускает в сводку не больше одной идеи за 7 дней, остальные ждут в деле. Ответы — в "
        "public_status."),
    "parameters": {"type": "object", "properties": {
        "text": {"type": "string", "description": "идея одной строкой, до 200 знаков"},
        "why": {"type": "string", "description": "зачем и что нужно от владельца, 1–2 фразы"},
        "say": {"type": "string", "description": "для голоса, до 25 слов, начиная «А ещё я думаю…»"},
        "tell": {"type": "boolean", "description": "сказать в сводке (лучшее за неделю)"},
    }, "required": ["text", "why", "say"]},
}

STATUS_SCHEMA = {
    "name": "public_status",
    "description": ("Что с публичной частью: черновик и ответ на него (статус fix: что поправить — в поле fix, если владелец написал "
                    "это на карточке, иначе он скажет в разговоре), "
                    "последние посты и куда ушли, идеи и ответы на них, настроены ли канал и сайт. Звать перед новым "
                    "черновиком или идеей."),
    "parameters": {"type": "object", "properties": {}},
}


def tool_draft(args: dict, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> str:
    root = _data(root)
    if root is None:
        return _err("нет VERA_DATA")
    a = args if isinstance(args, dict) else {}
    text = str(a.get("text") or "").strip()
    say = str(a.get("say") or "").strip()
    covers = [str(c)[:10] for c in a.get("covers") or [] if re.match(r"^\d{4}-\d{2}-\d{2}$", str(c))][:3]
    if not POST_MIN <= len(text) <= POST_MAX:
        return _err(f"длина поста {len(text)}, нужно {POST_MIN}–{POST_MAX} знаков")
    if not say or len(say) > 200:
        return _err("say — одна фраза до 20 слов")
    if not covers:
        return _err("covers — дни поста, например [\"2026-12-02\"]")
    hits = private_hits(text + "\n" + say, root)
    if hits:
        return _err("в тексте личное — перепиши без этого", hits=hits)
    now = time.time() if now is None else now
    process(root, now=now)
    for p in _posts(root):
        if p.get("status") in ("draft", "fix"):
            p["status"], p["result"] = "replaced", "заменён новым черновиком"
            _save_post(root, p)
    pid = datetime.fromtimestamp(now).strftime("%Y-%m-%d-%H%M")
    _save_post(root, {"id": pid, "t": now, "text": text, "covers": covers, "say": say, "status": "draft"})
    ids = [str(x) for x in a.get("thoughts") or [] if isinstance(x, str)]
    if ids:
        _thoughts().mark_posted(root, ids, pid)
    write_state(root, now=now)
    return _ok(id=pid, text="черновик в «Делах», уйдёт после «публикуй»")


def tool_idea(args: dict, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> str:
    root = _data(root)
    if root is None:
        return _err("нет VERA_DATA")
    a = args if isinstance(args, dict) else {}
    text, why, say = (str(a.get(k) or "").strip() for k in ("text", "why", "say"))
    if not text or len(text) > 200 or not why or not say or len(say) > 250:
        return _err("нужны text (до 200 знаков), why и say (до 25 слов)")
    now = time.time() if now is None else now
    ideas = _ideas(root)
    last_told = max((i.get("t", 0) for i in ideas if i.get("told")), default=None)
    told = a.get("tell") is True and (last_told is None or now - last_told >= IDEA_TELL_DAYS * 86400)
    iid = datetime.fromtimestamp(now).strftime("%Y%m%d-%H%M%S")
    ideas.append({"id": iid, "t": now, "text": text, "why": why, "say": say, "told": told, "answer": None})
    _write(_pub(root) / "ideas.json", ideas)
    write_state(root, now=now)
    note = "прозвучит в сводке" if told else ("в деле; в сводку — не чаще раза в неделю, последняя была "
                                              + _day(last_told or now) if a.get("tell") is True else "в деле, ждёт ответа")
    return _ok(id=iid, told=told, text=note)


def tool_status(args: dict = None, root: Optional[Path] = None, **_: Any) -> str:
    root = _data(root)
    if root is None:
        return _err("нет VERA_DATA")
    process(root)
    c = config(root)
    posts = _posts(root)
    return _ok(
        telegram="задан" if c.get("telegram_chat") else "не задан — владелец ещё не дал канал",
        site=c.get("site_url") or "не задан",
        never_words=len(never_words(root)),
        posts=[{k: p.get(k) for k in ("id", "status", "covers", "say", "result", "fix")} | {"start": p["text"][:160]} for p in posts[-8:]],
        ideas=[{k: i.get(k) for k in ("id", "text", "told", "answer", "reply")} for i in _ideas(root)[-12:]],
    )


# MARK: Watcher

_STARTED = False


def _watch() -> None:
    try:  # a new look of the site reaches it with the plugin itself, not only with the next post
        root = _data()
        if root is not None and (_pub(root) / "site").is_dir():
            build_site(root)
    except Exception:  # noqa: BLE001
        pass
    while True:
        try:
            root = _data()
            if root is not None and (root / "cases" / CASE).is_dir():
                process(root)
        except Exception:  # noqa: BLE001 — the watcher keeps going; the board shows what did not happen
            pass
        time.sleep(15)


def _thoughts() -> Any:
    name = "vera_public_thoughts"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("thoughts.py"))
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def register(ctx: Any) -> None:
    global _STARTED
    th = _thoughts()
    ctx.register_tool(name="public_thought", toolset="vera_public", schema=th.THOUGHT_SCHEMA, handler=th.tool_thought, emoji="💭")
    ctx.register_tool(name="public_thoughts", toolset="vera_public", schema=th.THOUGHTS_SCHEMA, handler=th.tool_thoughts, emoji="💭")
    ctx.register_tool(name="public_thought_drop", toolset="vera_public", schema=th.DROP_SCHEMA, handler=th.tool_drop, emoji="💭")
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("thoughts_list", th.rpc_list)
        register_rpc("thought_answer", th.rpc_answer)
        register_rpc("thoughts_make", th.rpc_make)
    ctx.register_tool(name="public_draft", toolset="vera_public", schema=DRAFT_SCHEMA, handler=tool_draft, emoji="📝")
    ctx.register_tool(name="public_idea", toolset="vera_public", schema=IDEA_SCHEMA, handler=tool_idea, emoji="💡")
    ctx.register_tool(name="public_status", toolset="vera_public", schema=STATUS_SCHEMA, handler=tool_status, emoji="📰")
    # The owner's «публикуй» must go out without waiting for a model turn: a watcher reads the presses.
    if not _STARTED and _data() is not None:
        _STARTED = True
        threading.Thread(target=_watch, name="vera-public", daemon=True).start()
