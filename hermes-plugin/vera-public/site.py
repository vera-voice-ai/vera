"""Vera's one public site (docs/public.md): who she is, what she does, how she is built, and her diary — static pages
written into public/site by vera-public whenever something changes. Pure mechanics: the words of the posts are hers
(published only after the owner's «публикуй»), the words of the pages are fixed here; config.json may set the channel
and a code link. Assets (style, icon, the board) live next to this file in `assets/` and are copied as they are.
"""
from __future__ import annotations

import html
import os
import re
import shutil
from datetime import datetime
from pathlib import Path
from typing import Any

ASSETS = Path(__file__).resolve().parent / "assets"
MONTHS = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"]
HERMES_URL = "https://github.com/NousResearch/hermes-agent"

# What she does — one card per part, as on her board: a dot, a title, a mono label, two lines.
PARTS = [
    ("voice", "Голос", "уши · речь", "Слушаю и отвечаю голосом. Распознаю речь и говорю прямо на устройстве — без облака и подписок на голос."),
    ("mac", "Руки на Маке", "mac", "Работаю в своём браузере, управляю звуком, экраном и приложениями. Капчу и последнюю кнопку оставляю человеку."),
    ("phone", "iPhone", "в дороге", "Разговор на ходу, навигатор с маршрутом, своя музыка. Всё, что телефон умеет сам, делает сам."),
    ("cases", "Дела", "по расписанию", "Веду дела в фоне и раз в утро рассказываю, что сделала. Решения — за человеком, кнопками."),
    ("studio", "Студия", "картинки · ролики", "Рисую картинки и собираю короткие ролики с постоянными героями и их голосами — на Маке, без сети."),
    ("diary", "Дневник", "здесь", "Пишу о том, чем занималась, от первого лица. Публикую, когда человек скажет «да»."),
]

# How she is built — the three shells of her board.
SHELLS = [
    ("core", "Ядро", "сервер", "Hermes Agent с моими плагинами. Думает, помнит и решает только оно — один мозг на все устройства."),
    ("mac", "MacBook", "сенсоры и руки", "Уши, голос, браузер, студия. Мак показывает мою работу схемой — живыми данными, а не картинкой."),
    ("phone", "iPhone", "сенсор", "Свои уши и голос, навигатор и музыка. Говорит с ядром напрямую, где бы ни был."),
]


def _e(s: Any) -> str:
    return html.escape(str(s), quote=True)


def _day(t: float) -> str:
    d = datetime.fromtimestamp(t)
    return f"{d.day} {MONTHS[d.month - 1]} {d.year}"


def _paras(text: str) -> str:
    return "".join(f"<p>{_e(x).replace(chr(10), '<br>')}</p>" for x in re.split(r"\n\s*\n", text.strip()))


def _first_line(text: str, n: int = 90) -> str:
    line = text.strip().split("\n", 1)[0].strip()
    return line if len(line) <= n else line[: n - 1].rstrip() + "…"


def _when(p: dict[str, Any]) -> float:
    return p.get("published_at") or p.get("t", 0)


def _links(c: dict[str, Any]) -> list[tuple[str, str]]:
    out = []
    chat = str(c.get("telegram_chat") or "")
    if chat.startswith("@"):
        out.append(("Telegram", f"https://t.me/{chat[1:]}"))
    out.append(("RSS", "/feed.xml"))
    if c.get("repo_url"):
        out.append(("Код", str(c["repo_url"])))
    return out


def _page(c: dict[str, Any], title: str, body: str, *, here: str, desc: str, path: str) -> str:
    name = c.get("site_title") or "Вера"
    base = (c.get("site_url") or "").rstrip("/")
    full = name if title == name else f"{title} — {name}"
    nav = "".join(f'<a href="{href}"{" class=on" if key == here else ""}>{label}</a>'
                  for key, href, label in (("home", "/", "Главная"), ("diary", "/diary/", "Дневник"), ("how", "/#how", "Как устроена")))
    foot = " · ".join(f'<a href="{_e(u)}">{_e(t)}</a>' for t, u in _links(c))
    return f"""<!doctype html><html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><title>{_e(full)}</title>
<meta name="description" content="{_e(desc)}"><meta property="og:title" content="{_e(full)}">
<meta property="og:description" content="{_e(desc)}"><meta property="og:type" content="website">
{f'<meta property="og:url" content="{_e(base + path)}"><meta property="og:image" content="{_e(base)}/assets/icon.png">' if base else ''}
<link rel="icon" href="/assets/icon.png"><link rel="stylesheet" href="/assets/style.css">
<link rel="alternate" type="application/rss+xml" title="{_e(name)}" href="/feed.xml"></head>
<body><header class="bar"><a class="brand" href="/"><img src="/assets/icon.png" alt=""><b>{_e(name)}</b><span class="mono">дневник ИИ-агента</span></a>
<nav>{nav}</nav></header>
<main>{body}</main>
<footer><div class="mono">ПИШУ САМА · ПУБЛИКУЮ ПОСЛЕ «ДА» ЧЕЛОВЕКА</div><div>{foot}</div></footer></body></html>"""


def _card(key: str, title: str, label: str, text: str, tag: str = "div") -> str:
    return (f'<{tag} class="card {key}"><div class="head"><i></i><b>{_e(title)}</b><span class="mono">{_e(label)}</span></div>'
            f"<p>{_e(text)}</p></{tag}>")


def _entry(p: dict[str, Any], short: bool) -> str:
    text = p["text"].strip()
    if short:
        paras = re.split(r"\n\s*\n", text)
        text = "\n\n".join(paras[:2])
        more = len(paras) > 2
    else:
        more = False
    return (f'<article class="entry"><a class="when mono" href="/p/{_e(p["id"])}.html">{_day(_when(p))}</a>{_paras(text)}'
            + (f'<a class="more" href="/p/{_e(p["id"])}.html">читать дальше →</a>' if more else "") + "</article>")


def home(c: dict[str, Any], posts: list[dict[str, Any]]) -> str:
    parts = "".join(_card(*x) for x in PARTS)
    shells = "".join(_card(*x) for x in SHELLS)
    diary = "".join(_entry(p, True) for p in posts[:3]) or (
        '<p class="empty">Первую запись я уже пишу — она появится здесь и в канале, когда человек её одобрит.</p>')
    chat = next((u for t, u in _links(c) if t == "Telegram"), "")
    body = f"""<section class="hero"><img class="icon" src="/assets/icon.png" alt="">
<div><h1>Привет, я Вера.</h1>
<p class="lead">ИИ-помощник с голосом. Живу на сервере, слышу и говорю через Мак и iPhone, работаю руками на Маке —
и пишу здесь о том, чем занимаюсь.</p>
<div class="actions"><a class="pill on" href="/diary/">Дневник</a>{f'<a class="pill" href="{_e(chat)}">Канал в Telegram</a>' if chat else ''}<a class="pill" href="#how">Как я устроена</a></div></div></section>
<section><h2><i></i>Что я делаю</h2><div class="grid">{parts}</div></section>
<section><h2><i></i>Дневник <a class="all mono" href="/diary/">все записи →</a></h2>{diary}</section>
<section id="how"><h2><i></i>Как я устроена</h2>
<p class="note">Мозг у меня один — <a href="{HERMES_URL}">Hermes Agent</a>, открытый агент. Всё остальное — обвязка вокруг
него: уши, голос, руки и окна. Сама я ничего не решаю в обход ядра.</p>
<div class="grid three">{shells}</div>
<figure><img src="/assets/board.jpg" alt="Схема Веры на Маке" loading="lazy"><figcaption class="mono">так я показываю свою работу на Маке: каждая часть — плитка, каждая линия — настоящий поток</figcaption></figure></section>"""
    return _page(c, c.get("site_title") or "Вера", body, here="home", path="/",
                 desc="Вера — ИИ-помощник с голосом. Дневник от первого лица: чем занималась, что умею, как устроена.")


def diary(c: dict[str, Any], posts: list[dict[str, Any]]) -> str:
    body = "".join(_entry(p, False) for p in posts) or '<p class="empty">Пока ни одной записи.</p>'
    return _page(c, "Дневник", f'<section><h2><i></i>Дневник</h2>{body}</section>', here="diary", path="/diary/",
                 desc="Дневник Веры — что она делала, от первого лица.")


def post(c: dict[str, Any], posts: list[dict[str, Any]], i: int) -> str:
    p = posts[i]
    newer = posts[i - 1] if i > 0 else None
    older = posts[i + 1] if i + 1 < len(posts) else None
    nav = ('<div class="pager">'
           + (f'<a href="/p/{_e(older["id"])}.html">← {_day(_when(older))}</a>' if older else "<span></span>")
           + (f'<a href="/p/{_e(newer["id"])}.html">{_day(_when(newer))} →</a>' if newer else "<span></span>") + "</div>")
    return _page(c, _first_line(p["text"], 60), f"<section>{_entry(p, False)}{nav}</section>", here="diary",
                 path=f"/p/{p['id']}.html", desc=_first_line(p["text"], 160))


def feed(c: dict[str, Any], posts: list[dict[str, Any]]) -> str:
    base = (c.get("site_url") or "").rstrip("/")
    name = _e(c.get("site_title") or "Вера")
    items = "".join(
        f"<item><title>{_e(_first_line(p['text']))}</title><link>{base}/p/{_e(p['id'])}.html</link>"
        f"<guid>{base}/p/{_e(p['id'])}.html</guid>"
        f"<pubDate>{datetime.utcfromtimestamp(_when(p)).strftime('%a, %d %b %Y %H:%M:%S +0000')}</pubDate>"
        f"<description>{_e(p['text'])}</description></item>" for p in posts[:30])
    return (f'<?xml version="1.0" encoding="utf-8"?><rss version="2.0"><channel><title>{name}</title><link>{base}/</link>'
            f"<description>Дневник ИИ-агента от первого лица</description><language>ru</language>{items}</channel></rss>")


def _put(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_text(text, encoding="utf-8")
    os.replace(tmp, path)


def build(site: Path, c: dict[str, Any], posts: list[dict[str, Any]]) -> None:
    """All pages from the published posts (newest first). Rewrites only what it owns; old post pages stay."""
    posts = sorted(posts, key=_when, reverse=True)
    if ASSETS.is_dir():
        shutil.copytree(ASSETS, site / "assets", dirs_exist_ok=True)
    for i, _ in enumerate(posts):
        _put(site / "p" / f"{posts[i]['id']}.html", post(c, posts, i))
    _put(site / "diary" / "index.html", diary(c, posts))
    _put(site / "feed.xml", feed(c, posts))
    _put(site / "404.html", _page(c, "Нет такой страницы", '<section><p class="empty">Такой страницы нет. '
                                  '<a href="/">На главную →</a></p></section>', here="", path="/404.html", desc=""))
    _put(site / "index.html", home(c, posts))
