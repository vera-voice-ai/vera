"""Stage Vera's downloaded music for the phone: the files Hermes downloaded (its workspace, soulseek/музыка) under
clear names «Artist - Title.ext», and library.json with artist / title / album / year from its catalog (каталог.json),
which is more exact than the files' own tags. Hard links: no copies on disk.

Only files that are the track asked for go to the phone. The older downloads on the Mac kept the peer's file name, so
two tracks could land on one file (the second download overwrote «01 - Animals.flac»), and a loose search took a
stranger for the track («Время» got Кино's «Время есть, а денег нет»). A FLAC whose own title and length both
disagree with the catalog is not this track; of several tracks on one file only the one it really is stays. Files
without readable tags (mp3, m4a) are judged by their name only when shared. What is left out is written to <report>
(the tracks to download again), each with what the file really is.

Usage: stage.py <workspace> <stage-dir> [<report.json>]"""
import json
import os
import re
import struct
import sys
from collections import defaultdict

ws, stage = sys.argv[1], sys.argv[2]
report = sys.argv[3] if len(sys.argv) > 3 else None
root = os.path.join(ws, "soulseek")
catalog = json.load(open(os.path.join(root, "каталог.json"), encoding="utf-8"))["tracks"]
local = os.path.join(root, "музыка")


def flac_info(path):
    """Length in seconds and the Vorbis comments of a FLAC file; (None, {}) for anything else or a broken header."""
    tags, secs = {}, None
    try:
        with open(path, "rb") as f:
            if f.read(4) != b"fLaC":
                return None, {}
            while True:
                head = f.read(4)
                if len(head) < 4:
                    break
                kind, size = head[0] & 0x7F, int.from_bytes(head[1:], "big")
                data = f.read(size)
                if kind == 0 and len(data) >= 18:   # STREAMINFO: sample rate (20 bits), total samples (36 bits)
                    rate = data[10] << 12 | data[11] << 4 | data[12] >> 4
                    total = (data[13] & 0x0F) << 32 | int.from_bytes(data[14:18], "big")
                    secs = total / rate if rate else None
                elif kind == 4:   # VORBIS_COMMENT
                    o = 4 + struct.unpack("<I", data[:4])[0]
                    count = struct.unpack("<I", data[o:o + 4])[0]
                    o += 4
                    for _ in range(count):
                        n = struct.unpack("<I", data[o:o + 4])[0]
                        o += 4
                        k, _, v = data[o:o + n].decode("utf-8", "replace").partition("=")
                        o += n
                        tags.setdefault(k.upper(), v)
                if head[0] & 0x80:
                    break
    except (OSError, struct.error, IndexError):
        return None, {}
    return secs, tags


def bare(s):
    """A title without (feat …), [..], remaster notes and punctuation, lowercased."""
    s = re.sub(r"[\(\[].*?[\)\]]", " ", s.lower())
    s = re.sub(r"\b(feat|ft)\b.*", " ", s)
    return re.sub(r"[^\w]+", " ", s).strip()


def seconds(text):
    m = re.fullmatch(r"(\d+):(\d\d)", (text or "").strip())
    return int(m[1]) * 60 + int(m[2]) if m else None


def judge(t, src, info):
    """(score, verdict): +2 the title agrees (the file's own title, else its name), +2 the length within 4 s.
    verdict «чужой» when a FLAC with a title disagrees on both."""
    secs, tags = info
    want = bare(t["title"])
    have = bare(tags.get("TITLE", "")) or bare(re.sub(r"^[\d\s.\-_]+", "", os.path.splitext(os.path.basename(src))[0]))
    title_ok = bool(want) and (have == want or have.endswith(" " + want))
    expected = seconds(t.get("duration"))
    length_ok = secs is not None and expected is not None and abs(secs - expected) <= 4
    score = 2 * title_ok + 2 * length_ok
    if tags.get("TITLE") and not title_ok and not length_ok:
        return score, "чужой"
    return score, "ok"


def path_of(t):
    # Where the file lies in the library: `local` (музыка/<name>) when the core on the server downloaded it and the Mac
    # pulled it (scripts/music-pull.sh — named for the library, not as the peer had it); else the peer's own name.
    if t.get("local"):
        return os.path.join(root, *t["local"].replace("\\", "/").split("/"))
    return os.path.join(local, t["file"].replace("\\", "/").split("/")[-1])


claims = defaultdict(list)   # file → the downloaded tracks that point at it
for t in catalog:
    if t.get("status") == "скачано" and t.get("file"):
        src = path_of(t)
        if os.path.isfile(src):
            claims[src].append(t)

keep, rejected = {}, []
for src, tracks in claims.items():
    info = flac_info(src) if src.lower().endswith(".flac") else (None, {})
    judged = [(*judge(t, src, info), t) for t in tracks]
    fits = [j for j in judged if j[1] == "ok"]
    if len(tracks) > 1:
        # One file, several tracks: it is at most one of them, the one it agrees with best; a tie — none.
        fits.sort(key=lambda j: -j[0])
        fits = fits[:1] if fits and fits[0][0] > 0 and (len(fits) == 1 or fits[0][0] > fits[1][0]) else []
    for score, verdict, t in judged:
        if fits and t is fits[0][2]:
            keep[id(t)] = src
        else:
            secs, tags = info
            rejected.append({"id": t.get("id"), "artist": t["artist"], "title": t["title"],
                             "duration": t.get("duration"), "file": os.path.basename(src),
                             "is": " - ".join(x for x in (tags.get("ARTIST"), tags.get("TITLE")) if x) or None,
                             "seconds": round(secs) if secs else None,
                             "why": "один файл на несколько треков" if len(tracks) > 1 else "файл — другой трек"})

os.makedirs(stage, exist_ok=True)
for f in os.listdir(stage):
    os.remove(os.path.join(stage, f))

library, seen = [], set()
for t in catalog:
    src = keep.get(id(t))
    if not src:
        continue
    ext = os.path.splitext(src)[1].lower()
    name = re.sub(r'[/\\:]+', " ", f"{t['artist']} - {t['title']}").strip()[:180] + ext
    if name in seen:
        continue
    seen.add(name)
    os.link(src, os.path.join(stage, name))
    entry = {"file": name, "artist": t["artist"], "title": t["title"]}
    for k in ("album", "year", "duration", "id", "album_id"):
        if t.get(k):
            entry[k] = t[k]
    library.append(entry)

json.dump(library, open(os.path.join(stage, "library.json"), "w", encoding="utf-8"), ensure_ascii=False, indent=1)
if report:
    tmp = report + ".tmp"
    json.dump({"tracks": rejected}, open(tmp, "w", encoding="utf-8"), ensure_ascii=False, indent=1)
    os.replace(tmp, report)
print(len(library))
