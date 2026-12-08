"""vera-show: `show_owner` — a file to the owner's Telegram now, in the middle of a turn.

Hermes delivers a reply's attachments (MEDIA:…) when the turn ends — a series of pictures, a first frame, a draft arrive
together at the end, and the owner cannot stop wasted work on the first step. This tool posts one file at once by
Vera's bot to the owner's direct chat (the first of TELEGRAM_ALLOWED_USERS: a DM's chat id is the user's id). Pictures
as photos, videos as videos, audio as audio, anything else as a document; with a caption.

Only working files: under Vera's data (~/vera-data), Hermes' workspace and cache, /tmp — resolved, so a link cannot
lead out; never a file whose name looks like a secret (.env, token, key, auth, password, cookie…). The bot token is
read from Hermes' environment and never shown.
"""
from __future__ import annotations

import json
import os
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Any, Optional

MAX_BYTES = 50 * 1024 * 1024        # what a bot may send
MAX_PHOTO = 10 * 1024 * 1024        # sendPhoto; larger pictures go as documents
PHOTO = {".png", ".jpg", ".jpeg", ".webp"}
VIDEO = {".mp4", ".mov", ".m4v"}
AUDIO = {".mp3", ".m4a", ".ogg", ".wav", ".flac"}
SECRET_WORDS = ("env", "token", "secret", "key", "auth", "password", "passwd", "cookie", "credential", "session")

SCHEMA = {
    "name": "show_owner",
    "description": (
        "Show the owner a file right now — in his Telegram chat with you, in the middle of your work: a picture, a "
        "first frame, a draft, a screenshot, a table. Attachments of your reply reach him only when the turn ends, so "
        "use this to show a first step and let him steer before you go on. path — a file on this server under "
        "~/vera-data, ~/.hermes/workspace, ~/.hermes/cache or /tmp (up to 50 MB); caption — one short Russian line "
        "what it is. Pictures come as photos, videos as videos. Not for the final reply's files when nothing follows "
        "— those go as MEDIA: in the reply."
    ),
    "parameters": {
        "type": "object",
        "properties": {
            "path": {"type": "string", "description": "the file to show, absolute path on this server"},
            "caption": {"type": "string", "description": "one short line in Russian"},
        },
        "required": ["path"],
    },
}


def _env(key: str) -> str:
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


def owner_chat() -> str:
    first = _env("TELEGRAM_ALLOWED_USERS").split(",")[0].strip()
    return first if first.lstrip("-").isdigit() else ""


def roots() -> list[Path]:
    home = Path.home()
    hh = Path(os.environ.get("HERMES_HOME") or home / ".hermes")
    data = Path(os.environ.get("VERA_DATA") or home / "vera-data")
    return [p.resolve() for p in (data, hh / "workspace", hh / "cache", Path("/tmp"))]


def check(path: str) -> tuple[Optional[Path], str]:
    """The file if it may be shown, else why not."""
    if not path or not path.startswith("/"):
        return None, "path — абсолютный путь к файлу на сервере"
    try:
        p = Path(path).resolve(strict=True)
    except (OSError, RuntimeError):
        return None, f"файла нет: {path}"
    if not p.is_file():
        return None, "это не файл"
    if not any(p.is_relative_to(r) for r in roots()):
        return None, "показываю только рабочие файлы: ~/vera-data, ~/.hermes/workspace, ~/.hermes/cache, /tmp"
    low = p.name.lower()
    if low.startswith(".") or any(w in low for w in SECRET_WORDS):
        return None, "имя похоже на секрет или служебный файл — такое не показываю"
    if p.stat().st_size > MAX_BYTES:
        return None, "файл больше 50 МБ — бот такой не отправит"
    if p.stat().st_size == 0:
        return None, "файл пустой"
    return p, ""


def method_for(p: Path) -> tuple[str, str]:
    ext = p.suffix.lower()
    if ext in PHOTO and p.stat().st_size <= MAX_PHOTO:
        return "sendPhoto", "photo"
    if ext in VIDEO:
        return "sendVideo", "video"
    if ext in AUDIO:
        return "sendAudio", "audio"
    return "sendDocument", "document"


def send(p: Path, caption: str) -> str:
    """"ok" or what went wrong — never the token."""
    tok, chat = _env("TELEGRAM_BOT_TOKEN"), owner_chat()
    if not tok or not chat:
        return "нет токена бота или владельца (TELEGRAM_ALLOWED_USERS)"
    method, field = method_for(p)
    b = uuid.uuid4().hex
    fields = {"chat_id": chat, **({"caption": caption} if caption else {})}
    parts = [f"--{b}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode() for k, v in fields.items()]
    fname = urllib.parse.quote(p.name)
    parts.append(f"--{b}\r\nContent-Disposition: form-data; name=\"{field}\"; filename=\"{fname}\"\r\n"
                 f"Content-Type: application/octet-stream\r\n\r\n".encode() + p.read_bytes() + f"\r\n--{b}--\r\n".encode())
    try:
        req = urllib.request.Request(f"https://api.telegram.org/bot{tok}/{method}", data=b"".join(parts),
                                     headers={"Content-Type": f"multipart/form-data; boundary={b}"})
        with urllib.request.urlopen(req, timeout=120) as r:
            return "ok" if json.loads(r.read().decode()).get("ok") is True else "Telegram не принял"
    except Exception as e:  # noqa: BLE001 — reported, the token is not in it
        msg = str(getattr(e, "reason", "") or getattr(e, "code", "") or type(e).__name__)
        return f"Telegram: {msg.replace(tok, '…')[:100]}"


def handle(args: dict, **_: Any) -> str:
    a = args if isinstance(args, dict) else {}
    p, why = check(str(a.get("path") or "").strip())
    if p is None:
        return json.dumps({"ok": False, "text": why}, ensure_ascii=False)
    caption = str(a.get("caption") or "").strip()[:1000]
    sent = send(p, caption)
    ok = sent == "ok"
    return json.dumps({"ok": ok, "text": f"владелец видит «{p.name}» в Telegram" if ok else f"не ушло: {sent}"},
                      ensure_ascii=False)


def available() -> bool:
    return bool(owner_chat() and _env("TELEGRAM_BOT_TOKEN"))


def register(ctx: Any) -> None:
    ctx.register_tool(name="show_owner", toolset="vera_show", schema=SCHEMA, handler=handle, check_fn=available,
                      emoji="📤")
