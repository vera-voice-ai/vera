"""vera-mac · studio: shorts made from pictures and voices on the owner's Mac (tool mac_studio). Hermes writes — the
heroes (how they look, how they sound) and the project (the shots: what is in the picture, who says what); the Mac only
draws (FLUX.2 klein), speaks (Qwen3-TTS) and joins (ffmpeg), by those words. How to write a good project — the bundled
skill `vera-mac:studio` (skills/studio/SKILL.md).

It rides the video hands' queue (video.py: request files under `$VERA_DATA/mac-video/`, the Mac takes them every 2 s);
a finished short lands in the Mac's «готовые», and `mac_video send` brings it here to be shown.

`pictures` — a series of single pictures (no voice, no assembly) drawn in the background: the Mac sends each one here
the moment it is drawn (RPC `studio_pic`, in chunks) and this plugin posts it to the owner's Telegram chat by Vera's bot
(the first of TELEGRAM_ALLOWED_USERS — the owner), with no model in between: a turn delivers its attachments only at
its end, and the owner wants to see them one by one. A failed series is told the same way (`studio_note`).
"""
from __future__ import annotations

import base64
import importlib.util
import json
import os
import re
import sys
import time
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Any, Optional

ACTIONS = ("heroes", "hero", "pictures", "probes", "feed", "drop", "render", "anim", "status")
MOTIONS = ("depth", "pull", "drift", "two", "in", "out")
SOUNDS = ("night", "rain", "wind", "room", "city", "pad", "none")
MAX_LINE = 140
INTOS = ("cut", "fade", "black", "slide", "zoom", "wipe")
MAX_SHOTS = 10                                # кадров в одной пробе-сцене
MAX_BATCH_SHOTS = 40                          # кадров в пачке: ~40 с Мака на кадр — до получаса
SIZES = ("vertical", "square", "wide")
PAINTERS = ("flux", "google")              # flux — FLUX.2 klein на Маке; google — Nano Banana Pro через Antigravity
MAX_PICTURES = 12
MAX_PIC_BYTES = 10 * 1024 * 1024           # Telegram's sendPhoto
NAME = re.compile(r"^[\w][\w-]{0,59}$")
MAX_PROJECT_BYTES = 200_000

SCHEMA = {
    "name": "mac_studio",
    "description": (
        "Vera's studio on the owner's Mac: short vertical videos (1080×1920) drawn and voiced there from your words — "
        "pictures in one painted graphic-novel style, each hero with a lasting look and voice, a caption per line. "
        "Read the skill vera-mac:studio before the first project. "
        "heroes: the heroes there are (id — name: look). "
        "hero (hero: {id, name, look[, style, painter, voice, ref_line, look_seed, voice_seed]}): create or change a hero — look "
        "in English; painter — who draws the sheet (see pictures); style (English) — the hero's own drawing style instead of the studio's painted graphic novel; "
        "voice (English description) and ref_line (a Russian sentence in his manner) — only when the hero will speak, "
        "without them only the sheet is drawn (~30 s). The preview «герой-<id>.mp4» (sheet with voice) or "
        "«герой-<id>.png» (sheet) — show it with mac_video send. A new look_seed / voice_seed — another variant. "
        "pictures (name: the series' name; items: [{picture: English scene, style?: English, size?: vertical|square|"
        "wide, seed?, who?: [hero ids], caption?: Russian, shown under the picture, painter?: flux|google}], 1–12): "
        "single pictures, no voice — answers at once; painter flux (default) — FLUX.2 klein on the Mac, offline; google "
        "— Nano Banana Pro on the owner's Google subscription: keeps heroes from their sheets much closer, writes legible "
        "text and draws comic panels, ~1 min each, no seed (a repeat draws anew), limited by the subscription's quota; "
        "use google when the owner asks for it, for comics, or for text in the picture. The Mac draws them one by one (~20–60 s each) and each goes straight to the owner's "
        "Telegram as soon as it is drawn, in order — do not send them yourself. "
        "render (name: the short's name, latin/cyrillic, digits, «-»; project: {title, subtitle, style?, shots: "
        "[{who: [hero ids in the picture], picture: English scene, line: {who, text: Russian}, seed?} …]}): starts the "
        "short and answers at once — about a minute per new picture; unchanged shots are reused, so to fix one shot "
        "render the same name again with only that shot changed. "
        "anim (name; project: {look?: line|cyber, music?, speed?, lux?, scenes: [...]}): an animated short in Vera's own look — one living pink neon line, "
        "her voice, beat and subtitles; no drawn pictures. Read the skill vera-mac:anim first (scenes and their fields). "
        "Answers at once, 3–6 min to make; unchanged phrases are reused. "
        "status (name): progress, or the result «<name>.mp4» — then mac_video send <name>.mp4 to show the owner. "
        "probes (name: the batch, e.g. лента-2026-12-04; items: [{picture: English scene, line?: Russian, ≤140 chars, "
        "said and shown as a subtitle, speaker?: a hero id whose voice says the line (your own voice — vera), voice?: "
        "English description of a new voice instead, hero?: a hero id — his look and voice, style?: English, motion?: "
        "depth (camera through the scene, default) | pull | drift | two (a second frame, then: English — what changed; "
        "dissolves into it) | in | out (flat zoom), sound?: night|rain|wind|room|city|pad|none, seconds?: 3–8 when there "
        "is no line, seed?, redo_of?: the id of an answered probe this is the new version of, after? / before?: the id "
        "of a finished («ок») frame this one goes next to (its picture is the model), scene?: the scene's name — frames "
        "of one place, heroes, light and style; shots?: [1–10 shots of one scene instead of the single picture — each "
        "{picture, line?, motion?, then?, seconds?, seed?, keep?: true — the same framing as the previous shot with "
        "something changed (drawn as an edit of it; a new angle or size is drawn fresh from its own picture), into?: transition from the previous shot — cut | fade | black | slide | zoom | wipe}], ≤40 shots per "
        "batch; or instead cut: [ids of finished frames of a scene, in order] — the Mac "
        "joins them into one clip of the scene (no drawing), note: Russian — what this "
        "probe tries, shown to the owner}], 1–12): probes of a frame for the owner's «Лента» on his phone — 3–8 s each, "
        "~1–2 min to make; answers at once, each goes to his feed as soon as it is made. Read the skill vera-mac:studio "
        "(section «Лента») first. "
        "feed: the working set — every answered probe to handle (redo it with redo_of or drop it), the finished frames, "
        "how many new probes make ten, the path of his taste file — keep it up to date. "
        "drop (items: [{id, why}]): these probes leave his feed for good."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "action": {"type": "string", "enum": list(ACTIONS)},
            "name": {"type": "string", "description": "render/anim/status: the short's name"},
            "hero": {"type": "object", "description": "hero: {id, name, look, style?, painter?, voice?, ref_line?, look_seed?, voice_seed?}"},
            "project": {"type": "object", "description": "render: {title, subtitle, style?, shots: [...]}; anim: {music?, scenes: [...]}"},
            "items": {"type": "array", "items": {"type": "object"},
                      "description": "pictures: [{picture, style?, size?, seed?, who?, caption?, painter?}]; "
                                     "probes: [{picture, line?, speaker?, voice?, hero?, style?, motion?, then?, sound?, seconds?, seed?, "
                                     "redo_of?, after?, before?, scene?, note}] or [{cut: [ids], scene, note}]; drop: [{id, why}]"},
        },
        "required": ["action"],
    },
}


def _video():
    name = "vera_mac_video"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("video.py"))
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def _out(ok: bool, text: str) -> str:
    return json.dumps({"ok": ok, "text": text}, ensure_ascii=False)


def check_hero(h: Any) -> list[str]:
    if not isinstance(h, dict):
        return ["hero — объект {id, name, look[, style, voice, ref_line]}"]
    errs = []
    if not NAME.match(str(h.get("id") or "")):
        errs.append("hero.id — латиница/кириллица, цифры, «-», до 60 знаков (например mira)")
    for k, what in (("name", "имя по-русски"), ("look", "внешность по-английски")):
        if not str(h.get(k) or "").strip():
            errs.append(f"hero.{k} — {what}")
    if h.get("painter") not in (None, *PAINTERS):
        errs.append(f"hero.painter — {' | '.join(PAINTERS)}")
    if bool(str(h.get("voice") or "").strip()) != bool(str(h.get("ref_line") or "").strip()):
        errs.append("голос — вместе voice (по-английски) и ref_line (фраза по-русски), или без обоих: тогда только лист")
    return errs


def check_pictures(items: Any) -> list[str]:
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_PICTURES:
        return [f"items — список от 1 до {MAX_PICTURES} картинок: начни с одной, серию — когда она понравилась"]
    errs = []
    for i, it in enumerate(items, 1):
        if not isinstance(it, dict) or not str(it.get("picture") or "").strip():
            errs.append(f"картинка {i}: picture — что нарисовать, по-английски"); continue
        if it.get("size") not in (None, *SIZES):
            errs.append(f"картинка {i}: size — {' | '.join(SIZES)}")
        if it.get("painter") not in (None, *PAINTERS):
            errs.append(f"картинка {i}: painter — {' | '.join(PAINTERS)}")
        who = it.get("who", [])
        if not isinstance(who, list) or not all(isinstance(x, str) for x in who):
            errs.append(f"картинка {i}: who — список id героев ([] — без героев)")
    return errs


def check_shot(sh: Any, tag: str, first: bool) -> list[str]:
    """Кадр пробы: сама проба (один кадр) или элемент её shots."""
    if not isinstance(sh, dict) or not str(sh.get("picture") or "").strip():
        return [f"{tag}: picture — что в кадре, по-английски"]
    errs = []
    if len(str(sh.get("line") or "")) > MAX_LINE:
        errs.append(f"{tag}: line длиннее {MAX_LINE} знаков — на кадр 3–8 с, одна фраза")
    if sh.get("motion") not in (None, *MOTIONS):
        errs.append(f"{tag}: motion — {' | '.join(MOTIONS)}")
    if sh.get("motion") == "two" and not str(sh.get("then") or "").strip():
        errs.append(f"{tag}: motion two — нужен then: что изменилось во втором кадре, по-английски")
    for k in ("hero", "speaker"):
        if sh.get(k) is not None and not NAME.match(str(sh.get(k))):
            errs.append(f"{tag}: {k} — id героя" + (" (Вера — vera)" if k == "speaker" else ""))
    if sh.get("into") is not None and (first or sh.get("into") not in INTOS):
        errs.append(f"{tag}: into — переход из предыдущего кадра: {' | '.join(INTOS)} (у первого кадра его нет)")
    sec = sh.get("seconds")
    if sec is not None and not (isinstance(sec, (int, float)) and 3 <= sec <= 8):
        errs.append(f"{tag}: seconds — от 3 до 8")
    return errs


def check_probes(items: Any) -> list[str]:
    if not isinstance(items, list) or not 1 <= len(items) <= MAX_PICTURES:
        return [f"items — список от 1 до {MAX_PICTURES} проб"]
    errs, total = [], 0
    for i, it in enumerate(items, 1):
        if isinstance(it, dict) and it.get("cut") is not None:
            ids = it["cut"]
            if not isinstance(ids, list) or not 1 <= len(ids) <= 12 or not all(
                    re.match(r"^[\w-]{1,60}/\d{2}$", str(x)) for x in ids):
                errs.append(f"проба {i}: cut — список id готовых кадров сцены по порядку, «<пачка>/NN», до 12")
            if not str(it.get("note") or "").strip():
                errs.append(f"проба {i}: note — что за сцена (по-русски, владелец увидит в ленте)")
            continue
        if not isinstance(it, dict):
            errs.append(f"проба {i}: объект"); continue
        if not str(it.get("note") or "").strip():
            errs.append(f"проба {i}: note — что эта проба пробует (по-русски, владелец увидит в ленте)")
        shots = it.get("shots")
        if shots is not None:
            if not isinstance(shots, list) or not 1 <= len(shots) <= MAX_SHOTS:
                errs.append(f"проба {i}: shots — список кадров сцены, от 1 до {MAX_SHOTS}"); continue
            total += len(shots)
            for k, sh in enumerate(shots, 1):
                errs += check_shot(sh, f"проба {i}, кадр {k}", first=k == 1)
        else:
            total += 1
            errs += check_shot(it, f"проба {i}", first=True)
        if it.get("scene") is not None and not NAME.match(str(it.get("scene"))):
            errs.append(f"проба {i}: scene — имя сцены: буквы, цифры, «-»")
        if it.get("sound") not in (None, *SOUNDS):
            errs.append(f"проба {i}: sound — {' | '.join(SOUNDS)}")
        for k in ("redo_of", "after", "before"):
            if it.get(k) is not None and not re.match(r"^[\w-]{1,60}/\d{2}$", str(it.get(k))):
                errs.append(f"проба {i}: {k} — id пробы ленты, «<пачка>/NN»")
    if total > MAX_BATCH_SHOTS:
        errs.append(f"в пачке {total} кадров — не больше {MAX_BATCH_SHOTS} (кадр ~40 с Мака): меньше проб или кадров")
    return errs


def check_anim(p: Any) -> list[str]:
    """The same check the Mac's engine makes (hands/anim.py), before the Mac is asked."""
    if not isinstance(p, dict):
        return ["project — объект {music?, scenes}"]
    if len(json.dumps(p, ensure_ascii=False).encode()) > MAX_PROJECT_BYTES:
        return ["проект слишком большой"]
    name = "vera_mac_anim"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("hands") / "anim.py")
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name].check(p)


def _feed():
    name = "vera_mac_feed"
    if name not in sys.modules:
        spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name("feed.py"))
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
    return sys.modules[name]


def check_project(p: Any) -> list[str]:
    if not isinstance(p, dict):
        return ["project — объект {title, subtitle, shots}"]
    shots = p.get("shots")
    if not isinstance(shots, list) or not shots:
        return ["project.shots — непустой список планов"]
    errs = []
    if len(shots) > 20:
        errs.append("планов больше 20 — шортс так не делают; 5–8 обычно")
    for i, s in enumerate(shots, 1):
        if not isinstance(s, dict):
            errs.append(f"план {i} — объект"); continue
        if not str(s.get("picture") or "").strip():
            errs.append(f"план {i}: picture — что на картинке, по-английски")
        who = s.get("who", [])
        if not isinstance(who, list) or not all(isinstance(x, str) for x in who):
            errs.append(f"план {i}: who — список id героев в кадре ([] — без героев)")
        ln = s.get("line")
        if ln is not None and not (isinstance(ln, dict) and str(ln.get("who") or "").strip() and str(ln.get("text") or "").strip()):
            errs.append(f"план {i}: line — {{who, text}}")
        if ln is None and not s.get("seconds"):
            errs.append(f"план {i}: нет line — тогда seconds, сколько держать кадр")
    if len(json.dumps(p, ensure_ascii=False).encode()) > MAX_PROJECT_BYTES:
        errs.append("проект слишком большой")
    return errs


def handle(args: dict, **_: Any) -> str:
    a = args if isinstance(args, dict) else {}
    action = a.get("action")
    if action not in ACTIONS:
        return _out(False, f"action — одно из {', '.join(ACTIONS)}")
    video = _video()
    if action == "heroes":
        return json.dumps(video.request("studio_heroes", {}), ensure_ascii=False)
    if action == "hero":
        errs = check_hero(a.get("hero"))
        if errs:
            return _out(False, "; ".join(errs))
        return json.dumps(video.request("studio_hero", {"payload": a["hero"]}), ensure_ascii=False)
    if action == "feed":
        return _out(True, _feed().digest())
    if action == "drop":
        if not isinstance(a.get("items"), list) or not a["items"]:
            return _out(False, "drop: items — [{id, why}] — пробы ленты, которые убрать")
        return _out(True, _feed().drop(a["items"]))
    name = str(a.get("name") or "").strip()
    if not NAME.match(name):
        return _out(False, f"{action}: name — имя шортса или серии: буквы, цифры, «-», до 60 знаков")
    if action == "pictures":
        errs = check_pictures(a.get("items"))
        if errs:
            return _out(False, "; ".join(errs))
        if not _owner_chat():
            return _out(False, "некому присылать: в Hermes не задан TELEGRAM_ALLOWED_USERS (владелец)")
        return json.dumps(video.request("studio_pictures", {"name": name, "payload": {"items": a["items"]}}),
                          ensure_ascii=False)
    if action == "probes":
        errs = check_probes(a.get("items"))
        if errs:
            return _out(False, "; ".join(errs))
        if not video.mac_alive():
            # Мак спит (ночью — обычное дело): пачка ждёт его и начнётся, как только он выйдет на связь.
            return json.dumps(video.later("studio_probes", {"name": name, "payload": {"items": a["items"]}}),
                              ensure_ascii=False)
        return json.dumps(video.request("studio_probes", {"name": name, "payload": {"items": a["items"]}}),
                          ensure_ascii=False)
    if action == "status":
        return json.dumps(video.request("studio_status", {"name": name}), ensure_ascii=False)
    if action == "anim":
        errs = check_anim(a.get("project"))
        if errs:
            return _out(False, "; ".join(errs))
        return json.dumps(video.request("studio_anim", {"name": name, "payload": a["project"]}), ensure_ascii=False)
    errs = check_project(a.get("project"))
    if errs:
        return _out(False, "; ".join(errs))
    return json.dumps(video.request("studio_render", {"name": name, "payload": a["project"]}), ensure_ascii=False)


# MARK: pictures to the owner's Telegram — the Mac sends each one as it is drawn

def _hermes_env(key: str) -> str:
    val = os.environ.get(key, "").strip()
    if val:
        return val
    try:
        for line in (Path(os.environ.get("HERMES_HOME", "")) / ".env").read_text(encoding="utf-8").splitlines():
            if line.startswith(key + "="):
                return line.split("=", 1)[1].strip().strip("\"'")
    except OSError:
        pass
    return ""


def _owner_chat() -> str:
    """The owner's direct chat with Vera's bot: the first allowed user (a DM's chat id is the user's id)."""
    first = _hermes_env("TELEGRAM_ALLOWED_USERS").split(",")[0].strip()
    return first if first.lstrip("-").isdigit() else ""


def _telegram(method: str, fields: dict[str, str], photo: Optional[Path] = None) -> str:
    """One Bot API call to the owner's chat. "ok" or what went wrong — never the token."""
    tok, chat = _hermes_env("TELEGRAM_BOT_TOKEN"), _owner_chat()
    if not tok or not chat:
        return "нет токена бота или владельца"
    fields = {"chat_id": chat, **fields}
    if photo is None:
        body, ctype = urllib.parse.urlencode(fields).encode(), "application/x-www-form-urlencoded"
    else:
        b = uuid.uuid4().hex
        parts = [f"--{b}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode() for k, v in fields.items()]
        parts.append(f"--{b}\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"{photo.name}\"\r\n"
                     f"Content-Type: image/{'jpeg' if photo.suffix == '.jpg' else 'png'}\r\n\r\n".encode() + photo.read_bytes() + f"\r\n--{b}--\r\n".encode())
        body, ctype = b"".join(parts), f"multipart/form-data; boundary={b}"
    try:
        req = urllib.request.Request(f"https://api.telegram.org/bot{tok}/{method}", data=body,
                                     headers={"Content-Type": ctype})
        with urllib.request.urlopen(req, timeout=60) as r:
            return "ok" if json.loads(r.read().decode()).get("ok") is True else "Telegram не принял"
    except Exception as e:  # noqa: BLE001 — reported, the token is not in it
        msg = str(getattr(e, "reason", "") or getattr(e, "code", "") or type(e).__name__)
        return f"Telegram: {msg.replace(tok, '…')[:80]}"


def _pics() -> Path:
    return Path(os.environ.get("VERA_DATA", "")) / "video-files" / "studio"


def pic(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.studio_pic` for the Mac: a chunk of a drawn picture {id, name, file, n, total, caption,
    offset, data, last}; the last chunk posts it to the owner. ok — taken (a Telegram failure is logged, not retried:
    the Mac would send it again and again)."""
    p = params if isinstance(params, dict) else {}
    rid = "".join(c for c in str(p.get("id") or "") if c.isalnum())[:32]
    name = str(p.get("name") or "")
    file = os.path.basename(str(p.get("file") or ""))
    if not rid or not NAME.match(name) or not re.match(r"^\d{2}\.(png|jpg)$", file):
        return {"ok": False, "error": "нет id, имени серии или файла"}
    try:
        data = base64.b64decode(str(p.get("data") or ""), validate=True)
    except ValueError:
        return {"ok": False, "error": "не base64"}
    folder = _pics() / name
    part = folder / f".{rid}.part"
    try:
        folder.mkdir(parents=True, exist_ok=True)
        size = part.stat().st_size if part.exists() else 0
        if int(p.get("offset") or 0) != size or size + len(data) > MAX_PIC_BYTES:
            part.unlink(missing_ok=True)
            return {"ok": False, "error": "кусок не по порядку или картинка больше 10 МБ"}
        with open(part, "ab") as f:
            f.write(data)
        if not p.get("last"):
            return {"ok": True}
        target = folder / file
        part.replace(target)
    except OSError as e:
        return {"ok": False, "error": str(e)}
    n, total = int(p.get("n") or 0), int(p.get("total") or 0)
    cap = f"{n}/{total}" + (f" · {str(p.get('caption')).strip()[:200]}" if str(p.get("caption") or "").strip() else "")
    sent = _telegram("sendPhoto", {"caption": cap}, target)
    _log(f"{name}/{file}: {sent}")
    return {"ok": True, "telegram": sent}


def note(params: Any = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-mac.studio_note` for the Mac: one line to the owner (a series that failed)."""
    text = str((params or {}).get("text") or "").strip()[:1000] if isinstance(params, dict) else ""
    if not text:
        return {"ok": False}
    sent = _telegram("sendMessage", {"text": text})
    _log(f"note: {sent}")
    return {"ok": sent == "ok"}


def _log(line: str) -> None:
    try:
        _pics().mkdir(parents=True, exist_ok=True)
        with open(_pics() / "sent.log", "a", encoding="utf-8") as f:
            f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + line + "\n")
    except OSError:
        pass
