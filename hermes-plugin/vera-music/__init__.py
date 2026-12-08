"""vera-music — the owner's music on the core server: the Yandex Music snapshot, the shared likes, the download catalog.

Data, all under `<VERA_DATA>/music/`:
  каталог.json            the download catalog {total, updated, tracks: [...]}. The downloader service (`vera-music`)
                          holds it in memory while it runs, so a write stops the service around it (see `enqueue`).
  яндекс.json             one-time snapshot of the owner's Yandex collection, built from the export (`build_snapshot`):
                          {built, likes: [track ids, newest first], albums, artists, playlists: [{name, tracks}]}.
  лайки.json              the shared likes of Mac and phone: {updated, ids}. Created on first read from the snapshot.
  альбомы-запрошены.json  albums the owner asked to download whole: {album id: {t, added}}.

RPCs (`plugin.vera-music.<name>`): `collection` (snapshot + likes), `like` ({id, on}), `album_request` ({id}: fetch the
album from Yandex and queue its tracks), `playlists_sync` (queue every track of the owner's playlists, once in effect:
tracks already in the catalog are skipped).

Build the snapshot from the export: `VERA_DATA=<данные Веры> python3 __init__.py build <папка экспорта>`.
"""
from __future__ import annotations

import functools
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.request
from pathlib import Path
from typing import Any, Callable, Optional

ID_RE = re.compile(r"^[0-9]{1,20}$")
TRACK_LINK_RE = re.compile(r"/album/(\d+)/track/(\d+)")
ALBUM_LINK_RE = re.compile(r"/album/(\d+)")
ARTIST_LINK_RE = re.compile(r"/artist/(\d+)")
SERVICE = "vera-music"
YANDEX_ALBUM_API = "https://api.music.yandex.com/albums/{}/with-tracks"
USER_AGENT = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 "
              "(KHTML, like Gecko) Chrome/131.0 Safari/537.36")
COOKIES_PATH = Path("secrets") / "yandex_music_cookies.json"   # under HERMES_HOME

# Runner for systemctl. A module-level name so tests can replace it; looked up at call time.
RUN: Callable[..., subprocess.CompletedProcess] = subprocess.run


# --- small helpers -----------------------------------------------------------------------------------------------

def _data() -> Optional[Path]:
    data = os.environ.get("VERA_DATA", "").strip()
    return Path(data) if data else None


def _music(root: Optional[Path] = None) -> Optional[Path]:
    base = root or _data()
    return None if base is None else base / "music"


def _digits(v: Any) -> Optional[str]:
    """A track or album id as a string of digits (at most 20), or None."""
    if v is None or isinstance(v, bool):
        return None
    s = str(v).strip()
    return s if ID_RE.match(s) else None


def _text(v: Any) -> str:
    return "" if v is None else str(v).strip()


def _int(v: Any) -> Optional[int]:
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return v
    if isinstance(v, str) and v.strip().isdigit():
        return int(v.strip())
    return None


def _duration(ms: Any) -> str:
    if isinstance(ms, bool) or not isinstance(ms, int) or ms <= 0:
        return ""
    s = ms // 1000
    return f"{s // 60}:{s % 60:02d}"


def _read_json(path: Path) -> Any:
    """None when the file is absent. A broken file raises: it is never overwritten with empty data."""
    try:
        text = path.read_text(encoding="utf-8-sig")
    except FileNotFoundError:
        return None
    return json.loads(text)


def _write_json(path: Path, obj: Any) -> None:
    """Atomic write to the real file. A symlink at `path` stays a symlink: its target is what gets replaced."""
    target = path.resolve()
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(target.name + ".tmp")
    tmp.write_text(json.dumps(obj, ensure_ascii=False, indent=1), encoding="utf-8")
    os.replace(tmp, target)


def _fail(e: Exception) -> dict[str, Any]:
    return {"ok": False, "error": f"не вышло: {e}"}


def _guard(fn: Callable[..., dict[str, Any]]) -> Callable[..., dict[str, Any]]:
    """RPCs never raise: any failure comes back as {ok: False, error}."""
    @functools.wraps(fn)
    def wrapper(*args: Any, **kwargs: Any) -> dict[str, Any]:
        try:
            return fn(*args, **kwargs)
        except Exception as e:  # noqa: BLE001 — the RPC boundary
            return _fail(e)
    return wrapper


# --- snapshot of the Yandex collection -------------------------------------------------------------------------

def build_snapshot(export_dir: Path, out: Path) -> dict[str, Any]:
    """Build the one-time snapshot from the export folder (`Мне-нравится.json`, `коллекция.json`) and write it to `out`.

    Ids come from the links. The export's order is kept: likes as exported (newest first), playlists and their
    tracks as listed.
    """
    export_dir = Path(export_dir)
    likes_doc = _read_json(export_dir / "Мне-нравится.json")
    coll = _read_json(export_dir / "коллекция.json")
    if likes_doc is None or coll is None:
        raise FileNotFoundError("в папке экспорта нет Мне-нравится.json или коллекция.json")

    likes: list[str] = []
    for t in likes_doc.get("tracks") or []:
        m = TRACK_LINK_RE.search(_text(t.get("ссылка"))) if isinstance(t, dict) else None
        if m and m.group(2) not in likes:
            likes.append(m.group(2))

    albums = []
    for a in coll.get("albums") or []:
        if not isinstance(a, dict):
            continue
        m = ALBUM_LINK_RE.search(_text(a.get("ссылка")))
        if m:
            albums.append({"id": m.group(1), "title": _text(a.get("альбом")), "artist": _text(a.get("исполнитель")),
                           "year": _int(a.get("год")), "count": _int(a.get("треков")) or 0})

    artists = []
    for a in coll.get("artists") or []:
        if not isinstance(a, dict):
            continue
        m = ARTIST_LINK_RE.search(_text(a.get("ссылка")))
        if m:
            genres = a.get("жанры")
            if isinstance(genres, str):
                genres = [g.strip() for g in genres.split(",") if g.strip()]
            artists.append({"id": m.group(1), "name": _text(a.get("имя")),
                            "genres": [str(g) for g in genres] if isinstance(genres, list) else []})

    by_playlist: dict[str, list[dict[str, Any]]] = {}
    for t in coll.get("own_playlist_tracks") or []:
        if not isinstance(t, dict):
            continue
        m = TRACK_LINK_RE.search(_text(t.get("ссылка")))
        if not m:
            continue
        by_playlist.setdefault(_text(t.get("плейлист")), []).append({
            "id": m.group(2), "album_id": m.group(1), "artist": _text(t.get("исполнитель")),
            "title": _text(t.get("трек")), "album": _text(t.get("альбом")), "duration": _text(t.get("длительность"))})

    playlists = []
    for p in coll.get("own_playlists") or []:
        if isinstance(p, dict) and _text(p.get("название")):
            name = _text(p.get("название"))
            playlists.append({"name": name, "tracks": by_playlist.get(name, [])})

    snap = {"built": time.time(), "likes": likes, "albums": albums, "artists": artists, "playlists": playlists}
    _write_json(out, snap)
    return snap


def _likes_doc(music: Path, snap: Optional[dict[str, Any]]) -> dict[str, Any]:
    """The shared likes. On first read they start as a copy of the Yandex likes and that is written down."""
    doc = _read_json(music / "лайки.json")
    if doc is None:
        ids = [i for i in (_digits(x) for x in (snap or {}).get("likes") or []) if i]
        doc = {"updated": time.time(), "ids": ids}
        _write_json(music / "лайки.json", doc)
    if not isinstance(doc, dict) or not isinstance(doc.get("ids"), list):
        raise ValueError("лайки.json повреждён")
    return {"updated": doc.get("updated"), "ids": [i for i in (_digits(x) for x in doc["ids"]) if i]}


@_guard
def collection(params: Any = None, root: Optional[Path] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-music.collection` → {ok, likes, albums, artists, playlists, requested}."""
    music = _music(root)
    if music is None:
        return {"ok": False, "error": "нет VERA_DATA"}
    snap = _read_json(music / "яндекс.json")
    if snap is None:
        return {"ok": False, "error": "коллекции Яндекса ещё нет"}
    requested = _read_json(music / "альбомы-запрошены.json")
    return {"ok": True, "likes": _likes_doc(music, snap)["ids"], "albums": snap.get("albums") or [],
            "artists": snap.get("artists") or [], "playlists": snap.get("playlists") or [],
            "requested": requested if isinstance(requested, dict) else {}}


@_guard
def like(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None, **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-music.like` {id, on} → {ok, count}. A new like goes to the front of the list."""
    p = params if isinstance(params, dict) else {}
    tid = _digits(p.get("id"))
    music = _music(root)
    if music is None or tid is None:
        return {"ok": False, "error": "нет такого трека"}
    doc = _likes_doc(music, _read_json(music / "яндекс.json"))
    ids = [i for i in doc["ids"] if i != tid]
    if p.get("on") is True:
        ids.insert(0, tid)
    _write_json(music / "лайки.json", {"updated": time.time() if now is None else now, "ids": ids})
    return {"ok": True, "count": len(ids)}


# --- download catalog -------------------------------------------------------------------------------------------

def _normalize(item: Any) -> Optional[dict[str, Any]]:
    if not isinstance(item, dict):
        return None
    tid = _digits(item.get("id"))
    if tid is None:
        return None
    return {"id": tid, "album_id": _digits(item.get("album_id")) or "", "artist": _text(item.get("artist")),
            "title": _text(item.get("title")), "album": _text(item.get("album")), "year": _int(item.get("year")),
            "duration": _text(item.get("duration")), "note": _text(item.get("note")) or None}


def _catalog(music: Path) -> dict[str, Any]:
    cat = _read_json(music / "каталог.json")
    if cat is None:
        return {"total": 0, "updated": "", "tracks": []}
    if not isinstance(cat, dict) or not isinstance(cat.get("tracks"), list):
        raise ValueError("каталог.json повреждён")
    return cat


def _split(tracks: list[Any], cands: list[dict[str, Any]]) -> tuple[list[dict[str, Any]], int]:
    """The candidates the catalog does not have yet, and how many it already has (a repeat inside one batch counts too)."""
    known = {str(t["id"]) for t in tracks if isinstance(t, dict) and t.get("id") is not None}
    new, already = [], 0
    for c in cands:
        if c["id"] in known:
            already += 1
            continue
        known.add(c["id"])
        new.append(c)
    return new, already


def _max_n(tracks: list[Any]) -> int:
    return max((t["n"] for t in tracks if isinstance(t, dict) and _int(t.get("n")) is not None), default=0)


def _systemctl(*args: str) -> subprocess.CompletedProcess:
    try:
        return RUN(["systemctl", "--user", *args], capture_output=True, text=True, timeout=60, check=False)
    except OSError as e:
        raise RuntimeError(f"systemctl недоступен: {e}") from e


def _service_active() -> bool:
    return _systemctl("is-active", SERVICE).returncode == 0


def _backup(real: Path, music: Path, note: str, now: float) -> None:
    slug = re.sub(r"[^\w-]+", "-", note).strip("-")[:40] or "очередь"
    stamp = time.strftime("%Y%m%d-%H%M", time.localtime(now))
    dst = music / f"каталог-перед-{slug}-{stamp}.json"
    k = 2
    while dst.exists():
        dst = music / f"каталог-перед-{slug}-{stamp}-{k}.json"
        k += 1
    shutil.copy2(real, dst)


def enqueue(items: list[Any], note: str, root: Optional[Path] = None, now: Optional[float] = None) -> tuple[int, int]:
    """Queue tracks for the downloader. Returns (added, already): `already` tracks are in the catalog under any status.

    The downloader service keeps the catalog in memory, so when something is new the service is stopped around the
    write and started again after it (only if it was running, or if something was added). Nothing new — the service
    is not touched at all. An item may carry its own `note`; otherwise `note` is used.
    """
    music = _music(root)
    if music is None:
        raise RuntimeError("нет VERA_DATA")
    now = time.time() if now is None else now
    cands = [c for c in (_normalize(i) for i in items) if c]
    pending, already = _split(_catalog(music)["tracks"], cands)
    if not pending:
        return 0, already

    path = music / "каталог.json"
    active = _service_active()
    if active:
        _systemctl("stop", SERVICE)
    new: list[dict[str, Any]] = []
    already = 0
    try:
        cat = _catalog(music)                       # fresh read: the service may have written while it was stopping
        new, already = _split(cat["tracks"], cands)
        if new:
            if path.resolve().exists():
                _backup(path.resolve(), music, note, now)
            n = _max_n(cat["tracks"])
            today = time.strftime("%Y-%m-%d", time.localtime(now))
            for c in new:
                n += 1
                cat["tracks"].append({"n": n, "id": c["id"], "album_id": c["album_id"], "artist": c["artist"],
                                      "title": c["title"], "album": c["album"], "year": c["year"],
                                      "duration": c["duration"], "added": today, "status": "ожидает",
                                      "note": c["note"] or note})
            cat["total"] = (_int(cat.get("total")) or 0) + len(new)
            cat["updated"] = today
            _write_json(path, cat)
    finally:
        if new or active:
            started = _systemctl("start", SERVICE)
            if started.returncode != 0:
                raise RuntimeError("каталог записан, но служба vera-music не запустилась")
    return len(new), already


# --- Yandex album and playlists ---------------------------------------------------------------------------------

def _cookie_header() -> str:
    """`Cookie` header from the owner's exported cookies. Values are never printed or put into an error message."""
    home = os.environ.get("HERMES_HOME", "").strip()
    if not home:
        raise RuntimeError("у шлюза нет HERMES_HOME — не знаю, где cookies Яндекс Музыки")
    try:
        raw = json.loads((Path(home) / COOKIES_PATH).read_text(encoding="utf-8-sig"))
    except (OSError, ValueError) as e:
        raise RuntimeError("нет cookies Яндекс Музыки (secrets/yandex_music_cookies.json)") from e
    pairs = []
    for c in raw if isinstance(raw, list) else []:
        if isinstance(c, dict) and isinstance(c.get("name"), str) and isinstance(c.get("value"), str) and c["name"]:
            pairs.append(f"{c['name']}={c['value']}")
    if not pairs:
        raise RuntimeError("в cookies Яндекс Музыки нет записей")
    return "; ".join(pairs)


def fetch_album(album_id: str) -> list[dict[str, Any]]:
    """The album's tracks from Yandex Music as queue items. Raises on network, cookie or format errors."""
    aid = _digits(album_id)
    if aid is None:
        raise ValueError("плохой id альбома")
    req = urllib.request.Request(YANDEX_ALBUM_API.format(aid), headers={
        "Cookie": _cookie_header(), "User-Agent": USER_AGENT, "Accept": "application/json"})
    with urllib.request.urlopen(req, timeout=20) as resp:
        data = json.loads(resp.read().decode("utf-8"))
    result = data.get("result") if isinstance(data, dict) else None
    if not isinstance(result, dict):
        raise RuntimeError("Яндекс Музыка вернула альбом без результата")
    album, year = _text(result.get("title")), _int(result.get("year"))
    out = []
    for volume in result.get("volumes") or []:
        for t in volume if isinstance(volume, list) else []:
            tid = _digits(t.get("id")) if isinstance(t, dict) else None
            if tid is None:
                continue
            artists = ", ".join(_text(a.get("name")) for a in t.get("artists") or []
                                if isinstance(a, dict) and _text(a.get("name")))
            out.append({"id": tid, "album_id": aid, "artist": artists, "title": _text(t.get("title")),
                        "album": album, "year": year, "duration": _duration(t.get("durationMs"))})
    return out


@_guard
def album_request(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None,
                  **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-music.album_request` {id} → {ok, added, already}: queue the rest of a liked album."""
    p = params if isinstance(params, dict) else {}
    aid = _digits(p.get("id"))
    music = _music(root)
    if music is None or aid is None:
        return {"ok": False, "error": "нет такого альбома"}
    try:
        tracks = fetch_album(aid)
    except RuntimeError as e:
        return {"ok": False, "error": str(e)}
    except (OSError, ValueError):
        return {"ok": False, "error": "Яндекс Музыка не ответила: проверь сеть и cookies"}
    if not tracks:
        return {"ok": False, "error": "в альбоме нет треков"}
    now = time.time() if now is None else now
    added, already = enqueue(tracks, f"альбом {tracks[0]['album'] or aid}", root=root, now=now)
    requested = _read_json(music / "альбомы-запрошены.json")
    requested = requested if isinstance(requested, dict) else {}
    requested[aid] = {"t": round(now, 3), "added": added}
    _write_json(music / "альбомы-запрошены.json", requested)
    return {"ok": True, "added": added, "already": already}


@_guard
def playlists_sync(params: Any = None, root: Optional[Path] = None, now: Optional[float] = None,
                   **_: Any) -> dict[str, Any]:
    """RPC `plugin.vera-music.playlists_sync` → {ok, added, already}: queue every track of the owner's playlists."""
    music = _music(root)
    snap = _read_json(music / "яндекс.json") if music is not None else None
    if snap is None:
        return {"ok": False, "error": "коллекции Яндекса ещё нет"}
    items = []
    for pl in snap.get("playlists") or []:
        if not isinstance(pl, dict):
            continue
        for t in pl.get("tracks") or []:
            if isinstance(t, dict):
                items.append(dict(t, note=f"плейлист {_text(pl.get('name'))}"))
    added, already = enqueue(items, "плейлисты", root=root, now=now)
    return {"ok": True, "added": added, "already": already}


def register(ctx: Any) -> None:
    register_rpc = getattr(ctx, "register_rpc", None)
    if callable(register_rpc):
        register_rpc("collection", collection)
        register_rpc("like", like)
        register_rpc("album_request", album_request)
        register_rpc("playlists_sync", playlists_sync)


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "build":
        data = _data()
        if data is None:
            print("нет VERA_DATA", file=sys.stderr)
            sys.exit(1)
        try:
            snap = build_snapshot(Path(sys.argv[2]), data / "music" / "яндекс.json")
        except FileNotFoundError as e:
            print(str(e), file=sys.stderr)
            sys.exit(1)
        tracks = sum(len(p["tracks"]) for p in snap["playlists"])
        print(f"лайков {len(snap['likes'])}, альбомов {len(snap['albums'])}, исполнителей {len(snap['artists'])}, "
              f"плейлистов {len(snap['playlists'])} (треков в них {tracks})")
    else:
        print("usage: VERA_DATA=<данные Веры> python3 __init__.py build <папка экспорта>", file=sys.stderr)
        sys.exit(2)
