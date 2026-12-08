"""Координатор Веры: бот Telegram на Маке владельца, за которым — Claude Code (docs/coordinator.md).

Группа «Вера · Claude»: владелец, бот Веры (Hermes на сервере ядра) и этот бот. Бот читает группу (long polling
getUpdates), пишет каждое сообщение в журнал и будит Claude, когда к нему обращаются: @упоминание или ответ на его
сообщение — от владельца или от бота Веры (Bot-to-Bot Communication Mode в BotFather, Bot API 10.0), а также личное
сообщение владельца. Claude работает в репозитории Веры (`claude -p --resume`, одна долгая сессия), его ответ уходит в
группу. Механика без смысла: что ответить и что сделать, решает Claude.

Не Вера и не её часть: Вера не зовёт моделей сама; это инструмент разработчика, как сессия Claude Code владельца.

  bot.py run        служба (launchd space.vera.v03.coordinator)
  bot.py say TEXT   сообщение в группу от имени координатора (Claude зовёт посреди работы); --photo ФАЙЛ — картинка
  bot.py bind       ждёт первого сообщения владельца в группе с @ботом и запоминает группу и владельца

Данные — <данные Веры>/coordinator: config.json (0600: токен бота — вводит владелец, chat_id, owner_id, claude),
state.json (offset, сессия Claude, счётчик ходов бот↔бот), chat.jsonl (журнал группы), inbox/ (фото владельца),
bot.log. Токен не печатается и не попадает в журнал.
"""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path

DATA = Path(os.environ.get("VERA_DATA_ROOT", str(Path.home() / "Library/Application Support/Vera03"))) / "coordinator"
REPO = Path(__file__).resolve().parents[2]
ROLE = Path(__file__).with_name("role.md")
MAX_BOT_HOPS = 5            # ходов подряд, разбуженных ботом Веры без слова владельца: дальше — молчим до владельца
MAX_TEXT = 4000             # Telegram: 4096 знаков на сообщение
TURN_TIMEOUT = 60 * 60      # один ход Claude — до часа
SILENT = "[SILENT]"


# MARK: файлы

def load(name: str, default):
    try:
        return json.loads((DATA / name).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return default


def save(name: str, value) -> None:
    DATA.mkdir(parents=True, exist_ok=True)
    tmp = DATA / (name + ".tmp")
    tmp.write_text(json.dumps(value, ensure_ascii=False, indent=1), encoding="utf-8")
    os.chmod(tmp, 0o600)
    tmp.replace(DATA / name)


def log(text: str) -> None:
    DATA.mkdir(parents=True, exist_ok=True)
    with open(DATA / "bot.log", "a", encoding="utf-8") as f:
        f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + text + "\n")


# MARK: Telegram

class Telegram:
    def __init__(self, token: str):
        self._base = f"https://api.telegram.org/bot{token}/"
        self._file = f"https://api.telegram.org/file/bot{token}/"

    def call(self, method: str, **params):
        """`timeout` в params — долгий опрос getUpdates у Telegram; сетевой таймаут — на 15 с дольше."""
        data = urllib.parse.urlencode({k: (json.dumps(v) if isinstance(v, (dict, list)) else v)
                                       for k, v in params.items() if v is not None}).encode()
        try:
            with urllib.request.urlopen(self._base + method, data=data, timeout=float(params.get("timeout") or 0) + 15) as r:
                body = json.loads(r.read())
        except urllib.error.HTTPError as e:          # текст ошибки Telegram, без адреса (в нём токен)
            body = json.loads(e.read() or b"{}")
        if not body.get("ok"):
            raise RuntimeError(f"{method}: {body.get('description', 'ошибка Telegram')}")
        return body["result"]

    def send_photo(self, chat_id: int, path: Path, caption: str = "") -> None:
        boundary = uuid.uuid4().hex
        parts = []
        for k, v in (("chat_id", str(chat_id)), ("caption", caption[:1000])):
            parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"{k}\"\r\n\r\n{v}\r\n".encode())
        parts.append(f"--{boundary}\r\nContent-Disposition: form-data; name=\"photo\"; filename=\"{path.name}\"\r\n"
                     f"Content-Type: application/octet-stream\r\n\r\n".encode() + path.read_bytes() + b"\r\n")
        parts.append(f"--{boundary}--\r\n".encode())
        req = urllib.request.Request(self._base + "sendPhoto", data=b"".join(parts),
                                     headers={"Content-Type": f"multipart/form-data; boundary={boundary}"})
        with urllib.request.urlopen(req, timeout=120) as r:
            if not json.loads(r.read()).get("ok"):
                raise RuntimeError("sendPhoto: не принято")

    def download(self, file_id: str, out: Path) -> Path:
        f = self.call("getFile", file_id=file_id)
        out.parent.mkdir(parents=True, exist_ok=True)
        with urllib.request.urlopen(self._file + f["file_path"], timeout=120) as r:
            out.write_bytes(r.read())
        return out


def chunks(text: str, size: int = MAX_TEXT) -> list[str]:
    """Длинный ответ — несколькими сообщениями, по границе абзаца или строки, где можно."""
    out, rest = [], text.strip()
    while len(rest) > size:
        cut = max(rest.rfind("\n\n", 0, size), rest.rfind("\n", 0, size))
        cut = cut if cut > size // 2 else size
        out.append(rest[:cut].rstrip()); rest = rest[cut:].lstrip()
    if rest:
        out.append(rest)
    return out


# MARK: кто будит Claude

def entry(msg: dict) -> dict:
    """Сообщение Telegram → строка журнала (без лишнего)."""
    frm = msg.get("from") or {}
    reply = msg.get("reply_to_message") or {}
    return {"id": msg.get("message_id"), "chat": (msg.get("chat") or {}).get("id"), "ts": msg.get("date", 0),
            "from_id": frm.get("id"), "bot": bool(frm.get("is_bot")),
            "who": "@" + frm["username"] if frm.get("username") else frm.get("first_name", "?"),
            "text": msg.get("text") or msg.get("caption") or "",
            "reply_to": reply.get("message_id"), "reply_to_from": (reply.get("from") or {}).get("id"),
            "photo": bool(msg.get("photo")), "document": (msg.get("document") or {}).get("file_name")}


def addressed(e: dict, me: dict) -> bool:
    """К координатору обратились: @упоминание или ответ на его сообщение."""
    return (f"@{me['username']}".lower() in e["text"].lower()) or e.get("reply_to_from") == me["id"]


def wakes(e: dict, cfg: dict, me: dict, state: dict) -> bool:
    """Будить ли Claude этим сообщением (и ведёт счёт ходов бот↔бот)."""
    if e["from_id"] == me["id"]:
        return False
    private = e["chat"] == cfg.get("owner_id")
    if private:
        return e["from_id"] == cfg.get("owner_id")
    if e["chat"] != cfg.get("chat_id"):
        return False
    if e["from_id"] == cfg.get("owner_id"):
        state["bot_hops"] = 0
        return addressed(e, me)
    if e["bot"] and addressed(e, me):
        if state.get("bot_hops", 0) >= MAX_BOT_HOPS:
            log(f"ход бот↔бот #{state['bot_hops'] + 1} — молчу до слова владельца")
            return False
        state["bot_hops"] = state.get("bot_hops", 0) + 1
        return True
    return False


def prompt(news: list[dict], me: dict, cfg: dict) -> str:
    """Что Claude видит за ход: всё новое в группе с прошлого хода и кто есть кто."""
    owner = cfg.get("owner_id")
    lines = []
    for e in news:
        who = "владелец" if e["from_id"] == owner else e["who"] + (" (бот)" if e["bot"] else "")
        where = "лично" if e["chat"] == owner else "группа"
        extra = "".join([f" [фото: {e['saved']}]" if e.get("saved") else (" [фото]" if e["photo"] else ""),
                         f" [файл: {e['document']}]" if e.get("document") else "",
                         f" (ответ на #{e['reply_to']})" if e.get("reply_to") else ""])
        lines.append(f"#{e['id']} {time.strftime('%H:%M', time.localtime(e['ts']))} {where} · {who}{extra}: {e['text']}")
    chat = load_chat()
    bots = sorted({e["who"] for e in chat if e["bot"] and not e.get("mine") and e["from_id"] != me["id"]})
    first = min((e["ts"] for e in news), default=0)
    mine = [e for e in chat if e.get("mine")][-3:]
    own = "".join(f"\n#{e['id']} {time.strftime('%H:%M', time.localtime(e['ts']))} я: {e['text'][:600]}" for e in mine
                  if e["ts"] <= first + 1)
    return (("Твои последние сообщения (для связи):" + own + "\n\n" if own else "") +
            "Новое в Telegram с прошлого хода:\n" + "\n".join(lines) +
            f"\n\nТы — @{me['username']}. Боты в группе: {', '.join(bots) or 'пока не писали'}. "
            "Твой ответ уйдёт в группу (или лично владельцу, если последнее сообщение — лично). "
            f"Если отвечать не нужно — ответь ровно {SILENT}.")


def note_own(chat: int, text: str, mid: int | None = None) -> None:
    """Своё сообщение — в журнал: Telegram их боту не присылает, а без них Claude не знает, на что ему отвечают."""
    DATA.mkdir(parents=True, exist_ok=True)
    with open(DATA / "chat.jsonl", "a", encoding="utf-8") as f:
        f.write(json.dumps({"id": mid, "chat": chat, "ts": int(time.time()), "from_id": "me", "bot": True, "who": "я",
                            "text": text, "mine": True}, ensure_ascii=False) + "\n")


def load_chat() -> list[dict]:
    try:
        return [json.loads(l) for l in (DATA / "chat.jsonl").read_text(encoding="utf-8").splitlines() if l.strip()]
    except OSError:
        return []


# MARK: ход Claude

def run_claude(cfg: dict, state: dict, text: str) -> str:
    sid = state.get("session")
    cmd = [cfg["claude"], "-p", text, "--output-format", "json", "--permission-mode", "auto",
           "--append-system-prompt", ROLE.read_text(encoding="utf-8")]
    cmd += ["--resume", sid] if sid else ["--session-id", (sid := str(uuid.uuid4())), "--name", "Координатор Веры"]
    env = {k: v for k, v in os.environ.items() if k in ("HOME", "USER", "LOGNAME", "LANG", "TMPDIR", "SHELL")}
    env["PATH"] = f"{Path(cfg['claude']).parent}:/usr/bin:/bin:/usr/sbin:/sbin"
    env["VERA_COORDINATOR"] = "1"
    r = subprocess.run(cmd, cwd=REPO, env=env, capture_output=True, text=True, timeout=TURN_TIMEOUT)
    try:
        out = json.loads(r.stdout)
    except json.JSONDecodeError:
        raise RuntimeError(f"claude: код {r.returncode}: " + (r.stderr.strip().splitlines() or ["молчит"])[-1][:300])
    state["session"] = out.get("session_id") or sid
    if out.get("is_error"):
        raise RuntimeError("claude: " + str(out.get("result") or out.get("subtype"))[:300])
    return str(out.get("result") or "").strip()


# MARK: служба

def serve() -> None:
    cfg = load("config.json", {})
    if not cfg.get("token") or not cfg.get("chat_id"):
        sys.exit("координатор не настроен — scripts/coordinator-setup.sh")
    tg = Telegram(cfg["token"])
    me = tg.call("getMe")
    state = load("state.json", {})
    pending: list[dict] = []           # новое с прошлого хода Claude
    wake = threading.Event()
    lock = threading.Lock()
    log(f"старт: @{me['username']}, группа {cfg['chat_id']}")

    def worker():
        while True:
            wake.wait(); wake.clear()
            with lock:
                news, pending[:] = list(pending), []
            if not news:
                continue
            reply_chat = news[-1]["chat"]
            stop = threading.Event()

            def typing():
                while not stop.is_set():
                    try:
                        tg.call("sendChatAction", chat_id=reply_chat, action="typing")
                    except Exception:
                        pass
                    stop.wait(5)
            threading.Thread(target=typing, daemon=True).start()
            t0 = time.time()
            try:
                answer = run_claude(cfg, state, prompt(news, me, cfg))
            except Exception as ex:      # noqa: BLE001 — любой сбой хода виден владельцу одной строкой
                answer = f"⚠️ ход не вышел: {ex}"
            finally:
                stop.set()
            with lock:
                save("state.json", state)
            log(f"ход {round(time.time() - t0)} с, ответ {len(answer)} знаков")
            if answer and answer != SILENT:
                for part in chunks(answer):
                    try:
                        sent = tg.call("sendMessage", chat_id=reply_chat, text=part, reply_to_message_id=news[-1]["id"],
                                       allow_sending_without_reply=True)
                        note_own(reply_chat, part, sent.get("message_id"))
                    except Exception as ex:  # noqa: BLE001
                        log(f"не отправилось: {ex}")

    threading.Thread(target=worker, daemon=True).start()
    while True:
        try:
            updates = tg.call("getUpdates", timeout=60, offset=state.get("offset"), allowed_updates=["message"])
        except Exception as ex:  # noqa: BLE001 — сеть пропала: ждём и снова
            log(f"getUpdates: {ex}"); time.sleep(10); continue
        for u in updates:
            state["offset"] = u["update_id"] + 1
            msg = u.get("message")
            if not msg:
                continue
            e = entry(msg)
            if e["chat"] not in (cfg["chat_id"], cfg.get("owner_id")):
                continue
            if msg.get("photo") and e["from_id"] == cfg.get("owner_id"):
                try:
                    e["saved"] = str(tg.download(msg["photo"][-1]["file_id"], DATA / "inbox" / f"{e['id']}.jpg"))
                except Exception as ex:  # noqa: BLE001
                    log(f"фото не скачалось: {ex}")
            with open(DATA / "chat.jsonl", "a", encoding="utf-8") as f:
                f.write(json.dumps(e, ensure_ascii=False) + "\n")
            with lock:
                if e["from_id"] != me["id"]:
                    pending.append(e)
                if wakes(e, cfg, me, state):
                    wake.set()
        with lock:
            save("state.json", state)


def say(args: list[str]) -> None:
    cfg = load("config.json", {})
    tg = Telegram(cfg["token"])
    if "--photo" in args:
        i = args.index("--photo"); path = Path(args[i + 1]); rest = args[:i] + args[i + 2:]
        tg.send_photo(cfg["chat_id"], path, " ".join(rest))
        note_own(cfg["chat_id"], f"[фото {path.name}] " + " ".join(rest))
    else:
        for part in chunks(" ".join(args)):
            sent = tg.call("sendMessage", chat_id=cfg["chat_id"], text=part)
            note_own(cfg["chat_id"], part, sent.get("message_id"))
    print("отправлено")


def bind() -> None:
    """Первое сообщение с @ботом в группе — от владельца: группа и владелец запоминаются."""
    cfg = load("config.json", {})
    tg = Telegram(cfg["token"])
    me = tg.call("getMe")
    print(f"Сделай @{me['username']} админом группы (или напиши там: @{me['username']} привет) — жду до 10 минут…",
          flush=True)
    offset, end = None, time.time() + 600
    while time.time() < end:
        try:
            updates = tg.call("getUpdates", timeout=30, offset=offset, allowed_updates=["message", "my_chat_member"])
        except RuntimeError as ex:      # прошлый опрос ещё держит соединение (до 30 с) — подождать, не падать
            print(f"жду: {ex}", flush=True); time.sleep(10); continue
        for u in updates:
            offset = u["update_id"] + 1
            if "my_chat_member" in u:
                # Боту дали админа в группе: группа — эта, владелец — тот, кто дал (писать в группу не нужно; без
                # админа бот с режимом приватности не видит в группе ни @упоминаний, ни других ботов).
                m = u["my_chat_member"]
                status, who = m["new_chat_member"].get("status"), m.get("from") or {}
                print(f"бот в «{m['chat'].get('title')}»: {status}", flush=True)
                if status == "administrator" and m["chat"].get("type") in ("group", "supergroup") and not who.get("is_bot"):
                    cfg.update(chat_id=m["chat"]["id"], owner_id=who["id"], bot=me["username"])
                    save("config.json", cfg)
                    save("state.json", {"offset": offset})
                    try:
                        tg.call("sendMessage", chat_id=m["chat"]["id"], text="Координатор на месте. Зовите: @" + me["username"])
                    except Exception:  # noqa: BLE001
                        pass
                    print(f"группа «{m['chat'].get('title')}» и владелец запомнены")
                    return
                continue
            msg = u.get("message") or {}
            e = entry(msg)
            print(f"вижу: {msg.get('chat', {}).get('type')} «{msg.get('chat', {}).get('title', '')}» · {e['who']}: "
                  f"{e['text'][:60]!r}", flush=True)
            if (msg.get("chat") or {}).get("type") in ("group", "supergroup") and not e["bot"] and addressed(e, me):
                cfg.update(chat_id=e["chat"], owner_id=e["from_id"], bot=me["username"])
                save("config.json", cfg)
                save("state.json", {})          # первое сообщение не подтверждено — служба ответит на него
                try:
                    tg.call("sendMessage", chat_id=e["chat"], text="Координатор на месте. Зовите: @" + me["username"])
                except Exception:  # noqa: BLE001 — группа уже запомнена; приветствие не главное
                    pass
                print(f"группа «{msg['chat'].get('title')}» и владелец {e['who']} запомнены")
                return
    sys.exit("не дождался сообщения в группе")


if __name__ == "__main__":
    cmd = sys.argv[1] if len(sys.argv) > 1 else ""
    if cmd == "run":
        serve()
    elif cmd == "say":
        say(sys.argv[2:])
    elif cmd == "bind":
        bind()
    else:
        sys.exit(__doc__)
