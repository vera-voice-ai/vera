"""Анимация «Линия» — ролики, где Вера — одна живая розовая линия (облик выбран владельцем 2026-12-04). Часть движка студии
(studio.py anim <папка проекта> <папка героев> <выход.mp4>). Механика без смысла: сцены и фразы пишет Hermes в project.json,
здесь — голос по эталону, время слов (уши Веры), кадры (line.js рисует, `Vera --frames` снимает), музыка и сборка.
"""
from __future__ import annotations

import difflib
import json
import os
import re
import shutil
import subprocess
from pathlib import Path

FPS, SR, SPEED = 30, 48000, 1.1                  # голос на 10 % быстрее — так выбрал владелец
VOICE_LUFS, MUSIC_LUFS = -14.5, -28.5            # музыка на 14 дБ тише голоса
MAX_SECONDS = 90
KINDS = ("wave", "devices", "draw", "word", "chat", "split", "world", "face", "logo")
ICONS = ("music", "mail", "hh", "telegram", "bell", "map", "video")
PATH = re.compile(r"^M[MLHVCSQTAZlhvcsqtaz0-9eE ,.\-+]*$")     # каждый контур начинается с «M»
SHAPES = {
    "heart": ["M50 88C20 66 8 48 8 32C8 18 18 10 29 10C39 10 46 16 50 25C54 16 61 10 71 10C82 10 92 18 92 32C92 48 80 66 50 88Z"],
    "house": ["M8 48L50 10L92 48H82V90H18V48Z", "M40 90V62H60V90"],
    "bulb": ["M36 70C36 60 22 54 22 36C22 20 34 8 50 8C66 8 78 20 78 36C78 54 64 60 64 70Z", "M38 80H62", "M43 90H57"],
    "clock": ["M8 50A42 42 0 1 1 92 50A42 42 0 1 1 8 50Z", "M50 24V50L68 60"],
    "mail": ["M8 22H92V78H8Z", "M8 22L50 56L92 22"],
    "calendar": ["M12 20H88V88H12Z", "M12 40H88", "M32 10V28", "M68 10V28", "M36 62L47 73L67 52"],
    "chat": ["M8 18H92V70H48L28 88V70H8Z", "M28 38H72", "M28 52H58"],
    "cloud": ["M26 78C12 78 6 68 6 58C6 48 14 40 24 40C26 26 38 18 50 18C64 18 74 28 76 40C88 40 95 49 95 59C95 70 87 78 76 78Z"],
    "moon": ["M60 10C34 14 18 32 18 52C18 74 36 90 58 90C70 90 80 85 86 77C62 78 46 64 46 44C46 30 52 18 60 10Z"],
    "star": ["M50 6L63 36L95 39L71 61L78 93L50 76L22 93L29 61L5 39L37 36Z"],
    "cup": ["M14 34H72V66C72 78 62 88 50 88H36C24 88 14 78 14 66Z", "M72 44H80C88 44 92 49 92 55C92 61 88 66 80 66H72", "M32 24C28 18 36 14 32 8", "M50 24C46 18 54 14 50 8"],
    "book": ["M50 24C40 14 24 12 8 14V80C24 78 40 80 50 90C60 80 76 78 92 80V14C76 12 60 14 50 24Z", "M50 24V90"],
    "camera": ["M8 28H30L38 16H62L70 28H92V82H8Z", "M33 54A17 17 0 1 1 67 54A17 17 0 1 1 33 54Z"],
    "pin": ["M50 92C32 68 18 54 18 38C18 20 32 8 50 8C68 8 82 20 82 38C82 54 68 68 50 92Z", "M39 38A11 11 0 1 1 61 38A11 11 0 1 1 39 38Z"],
    "search": ["M10 42A32 32 0 1 1 74 42A32 32 0 1 1 10 42Z", "M65 65L92 92"],
    "mic": ["M34 26C34 16 41 8 50 8C59 8 66 16 66 26V48C66 58 59 66 50 66C41 66 34 58 34 48Z", "M20 46C20 64 33 78 50 78C67 78 80 64 80 46", "M50 78V92", "M34 92H66"],
    "brain": ["M48 16C40 6 24 10 24 24C12 26 8 40 16 48C8 58 14 72 26 73C28 86 42 90 48 80Z", "M52 16C60 6 76 10 76 24C88 26 92 40 84 48C92 58 86 72 74 73C72 86 58 90 52 80Z"],
    "server": ["M22 8H78V92H22Z", "M22 36H78", "M22 64H78"],
    "phone": ["M30 6H70V94H30Z", "M44 84H56"],
    "laptop": ["M16 18H84V72H16Z", "M4 84H96"],
}


def check(pr: dict, tracks: dict | None = None) -> list[str]:
    """Что в проекте не так — словами для Hermes. tracks — музыка на Маке; в ядре её списка нет, и она не проверяется."""
    errs, sc, phrases = [], pr.get("scenes"), 0
    if not isinstance(sc, list) or not sc:
        return ["нет scenes — список сцен"]
    for i, s in enumerate(sc, 1):
        kind = s.get("kind") if isinstance(s, dict) else None
        if kind not in KINDS:
            errs.append(f"сцена {i}: kind — {' | '.join(KINDS)}"); continue
        if kind == "logo":
            if i != len(sc) or i == 1:
                errs.append(f"сцена {i}: logo — последняя (волна голоса складывается в слово)")
            continue
        if kind == "devices":
            p = s.get("parts")
            if not isinstance(p, list) or len(p) != 3 or not all(str(x).strip() for x in p):
                errs.append(f"сцена {i}: parts — фраза тремя кусками: про сервер, про телефон, про ноутбук")
            tasks = s.get("tasks") or []
            if not isinstance(tasks, list) or len(tasks) > 7 or not all(isinstance(x, dict) and x.get("icon") and x.get("line") for x in tasks):
                errs.append(f"сцена {i}: tasks — до 7 дел {{icon, line}}"); tasks = []
            if s.get("break") not in (None, 1, 2):
                errs.append(f"сцена {i}: break — после какого куска parts фраза рвётся надвое, 1 или 2")
            says = s.get("says")
            if says is not None and not (s.get("break") and isinstance(says, list) and len(says) == 2 and all(str(x).strip() for x in says)):
                errs.append(f"сцена {i}: says — как произнести две половины фразы (только вместе с break)")
            phrases += 1 + bool(s.get("break")) + len(tasks); continue
        phrases += 1
        if not isinstance(s.get("pause", 0), (int, float)):
            errs.append(f"сцена {i}: pause — секунды, числом")
        if not str(s.get("line") or "").strip():
            errs.append(f"сцена {i}: line — фраза, которую Вера говорит")
        if s.get("cue") is not None and not str(s["cue"]).strip():
            errs.append(f"сцена {i}: cue — слово фразы, на котором случается событие сцены")
        if kind == "word" and not 1 <= len(str(s.get("big") or "")) <= 12:
            errs.append(f"сцена {i}: big — слово или число до 12 знаков")
        if kind == "chat":
            b = s.get("bubbles")
            if not isinstance(b, list) or not 1 <= len(b) <= 4 or not all(isinstance(x, str) and 0 < len(x.strip()) <= 60 for x in b):
                errs.append(f"сцена {i}: bubbles — 1–4 реплики до 60 знаков: человек, ИИ, человек…")
            if s.get("who") is not None and not (isinstance(s["who"], list) and all(isinstance(x, str) for x in s["who"])):
                errs.append(f"сцена {i}: who — имена ИИ над его пузырями, списком строк")
        if kind == "split":
            n, ic = s.get("n", 4), s.get("icons")
            if not isinstance(n, int) or not 2 <= n <= 6:
                errs.append(f"сцена {i}: n — сколько линий, 2–6")
            if s.get("mode", "split") not in ("split", "merge"):
                errs.append(f"сцена {i}: mode — split (делится) | merge (сливается в одну)")
            if ic is not None and not (isinstance(ic, list) and len(ic) <= 6 and all(isinstance(x, str) for x in ic)):
                errs.append(f"сцена {i}: icons — до 6 значков или имён моделей на головах линий (\"\" — просто огонёк)")
            cs = s.get("colors")
            if cs is not None and not (isinstance(cs, list) and all(re.fullmatch(r"\d{1,3},\d{1,3},\d{1,3}", str(x)) for x in cs)):
                errs.append(f"сцена {i}: colors — цвета линий строками \"R,G,B\"")
        if kind == "world":
            lb = s.get("labels")
            if not isinstance(lb, list) or not 3 <= len(lb) <= 7 or not all(isinstance(x, str) and 0 < len(x.strip()) <= 14 for x in lb):
                errs.append(f"сцена {i}: labels — 3–7 подписей до 14 знаков")
        if kind == "face" and not (isinstance(s.get("reveal", .3), (int, float)) and .1 <= s.get("reveal", .3) <= 1):
            errs.append(f"сцена {i}: reveal — какая доля лица проявится, 0.1–1")
        if kind == "draw":
            ps = s.get("paths")
            if s.get("shape") not in SHAPES and not (isinstance(ps, list) and ps and all(PATH.match(str(p).strip()) for p in ps)):
                errs.append(f"сцена {i}: shape — {', '.join(SHAPES)}; или paths — SVG-контуры в поле 100×100, каждый с «M»")
            for f, n in (("lines", 3), ("icons", 5)):
                if s.get(f) is not None and not (isinstance(s[f], list) and len(s[f]) <= n and all(isinstance(x, str) for x in s[f])):
                    errs.append(f"сцена {i}: {f} — до {n} строк")
    if not (isinstance(pr.get("speed", 1), (int, float)) and .8 <= pr.get("speed", 1) <= 1.4):
        errs.append("speed — темп голоса, 0.8–1.4 (1 — обычный)")
    if not (isinstance(pr.get("lux", 1), (int, float)) and 1 <= pr.get("lux", 1) <= 2):
        errs.append("lux — яркость свечения, 1–2 (1 — как в первом ролике)")
    if pr.get("look", "line") not in ("line", "cyber"):
        errs.append("look — line (как в первом ролике) | cyber (чёрный экран, HUD, глитч по углам, моно-субтитры)")
    if phrases > 20:
        errs.append("фраз больше 20 — ролик длиннее шортса")
    if tracks is not None and pr.get("music") not in (None, "none", *tracks):
        errs.append("music — " + " | ".join(["none", *tracks]))
    return errs


def phrases(pr: dict) -> tuple[list[dict], list[dict]]:
    """Сцены → фразы по порядку (что говорится, что написано, пауза до) и блоки для line.js. Волны подряд — один блок."""
    ph, blocks, speed = [], [], float(pr.get("speed", 1))
    for s in pr["scenes"]:
        kind, prev = s["kind"], blocks[-1]["kind"] if blocks else None
        if kind == "logo":
            blocks.append({"kind": "logo", "text": [str(x) for x in (s.get("text") or [])][:2]}); continue
        line = " ".join(str(x).strip() for x in s["parts"]) if kind == "devices" else str(s["line"]).strip()
        gap = 1.3 if not ph else .7 if kind == prev == "wave" else 1.9 if kind == "wave" else .85 if kind == "devices" else 1.3
        ph.append({"line": line, "say": str(s.get("say") or line).replace("|", " "), "gap": float(s.get("pause") or gap) / speed,
                   "take": s.get("take", 0)})
        if kind == "devices" and s.get("break") in (1, 2):       # фраза устройств — двумя фразами: parts[:break] и остальное
            k = s["break"]; a, b2 = " ".join(s["parts"][:k]), " ".join(s["parts"][k:])
            ph[-1] |= {"line": a, "say": str((s.get("says") or [a, b2])[0])}
            ph.append({"line": b2, "say": str((s.get("says") or [a, b2])[1]), "gap": .8 / speed, "take": s.get("take", 0)})
        if kind == prev == "wave":
            blocks[-1]["i1"] = len(ph) - 1; continue
        b = {"kind": kind, "i0": len(ph) - 1, "i1": len(ph) - 1}
        if kind == "devices" and s.get("break") in (1, 2):
            b |= {"i0": len(ph) - 2, "brk": True}
        if kind == "devices":
            tasks = s.get("tasks") or []
            for k, t in enumerate(tasks):
                ph.append({"line": str(t["line"]), "say": str(t.get("say") or t["line"]).replace("|", " "), "gap": (.66 if k else 1.05) / speed,
                           "take": t.get("take", 0)})
            b |= {"i1": len(ph) - 1, "icons": [str(t["icon"]) for t in tasks], "parts": s["parts"], "laptop_first": bool(s.get("laptop_first")),
                  "tags": [str(x) for x in (s.get("tags") or [])][:2]}
        elif kind == "draw":
            b |= {"paths": SHAPES.get(s.get("shape")) or [str(p).strip() for p in s["paths"]], "tag": str(s.get("tag") or ""),
                  "lines": [str(x)[:32] for x in (s.get("lines") or [])][:3], "icons": [str(x) for x in (s.get("icons") or [])][:5]}
        elif kind == "word":
            b["big"] = str(s["big"])
        elif kind == "chat":
            b |= {"bubbles": [str(x).strip() for x in s["bubbles"]], "copy": bool(s.get("copy")), "tag": str(s.get("tag") or ""),
                  "who": [str(x)[:12] for x in (s.get("who") or [])][:4]}
        elif kind == "split":
            b |= {"n": int(s.get("n", 4)), "mode": s.get("mode", "split"), "icons": [str(x) for x in s.get("icons") or []],
                  "smooth": bool(s.get("smooth")), "colors": [str(x) for x in (s.get("colors") or [])][:6],
                  "tag": str(s.get("tag") or "")}
        elif kind == "world":
            b |= {"labels": [str(x).strip() for x in s["labels"]], "link": bool(s.get("link", True)), "tag": str(s.get("tag") or "")}
        elif kind == "face":
            b |= {"reveal": float(s.get("reveal", .3)), "tag": str(s.get("tag") or "")}
        if s.get("cue"):
            ws, c = [letters(w) for w in line.replace("|", " ").split()], letters(str(s["cue"]))
            hit = [k for k, w in enumerate(ws) if c and (c in w or w in c and w)]
            if hit:
                b["cue"] = hit[0]
        blocks.append(b)
    return ph, blocks


def letters(s: str) -> str:
    return re.sub(r"[^а-яa-z0-9]", "", s.lower().replace("ё", "е"))


def spread(shown: str, heard: list[tuple[str, float, float]], a: float, b: float) -> list[list[float]]:
    """Время каждого показанного слова: по услышанным словам, а где написано иначе, чем сказано, — по доле букв."""
    words = shown.replace("|", " ").split()
    if len(words) == len(heard):
        return [[round(a + s, 3), round(a + e, 3)] for _, s, e in heard]
    pts = [(0.0, 0.0)]; total = sum(len(letters(w)) or 1 for w, _, _ in heard) or 1; n = 0
    for w, _, e in heard:
        n += len(letters(w)) or 1; pts.append((n / total, e))
    if len(pts) == 1:
        pts.append((1.0, b - a))
    def at(f):
        for (f0, t0), (f1, t1) in zip(pts, pts[1:]):
            if f <= f1:
                return t0 + (t1 - t0) * (f - f0) / max(1e-6, f1 - f0)
        return pts[-1][1]
    out, n, total = [], 0, sum(len(letters(w)) or 1 for w in words)
    for w in words:
        m = n + (len(letters(w)) or 1); out.append([round(a + at(n / total), 3), round(a + at(m / total), 3)]); n = m
    return out


def timeline(ph: list[dict], blocks: list[dict], long: list[float], heard: list[list]) -> dict:
    """Когда что звучит и какая сцена когда на экране — всё, что нужно line.js, кроме громкости голоса."""
    def place():
        t, st = 0.0, []
        for p, d in zip(ph, long):
            t += p["gap"]; st.append([round(t, 3), round(t + d, 3)]); t += d
        return t, st, [spread(p["line"], h, a, b) for p, h, (a, b) in zip(ph, heard, st)]
    t, st, words = place()
    # событие на слове (cue) должно успеть показаться: после него сцена держится HOLD, следующая фраза ждёт
    HOLD = 1.1
    for b in blocks:
        i = b.get("i1", b.get("i0"))
        if "cue" in b and i is not None and i + 1 < len(ph):
            lack = words[b["i0"]][b["cue"]][0] + (2.0 if b["kind"] == "split" else HOLD) - st[i + 1][0] + .3
            if lack > 0:
                ph[i + 1]["gap"] += lack; t, st, words = place()
    lead = {"wave": .95, "devices": .65, "draw": .95, "word": .7, "chat": .8, "split": .6, "world": .9, "face": 1.0}
    for k, b in enumerate(blocks):
        b["S"] = round(max(st[-1][1] + .25, blocks[k - 1]["S"] + 4.2 if blocks[k - 1]["kind"] == "face" else 0), 3) if b["kind"] == "logo" else 0.0 if k == 0 and b["kind"] == "wave" \
            else round(max(0, st[b["i0"]][0] - lead[b["kind"]]), 3)
    T = (blocks[-1]["S"] + 4.15) if blocks[-1]["kind"] == "logo" else t + 1.4   # логотип: 4,15 с от начала сложения
    if "cue" in blocks[-1]:                                   # последнее событие на слове — дать ему показаться
        T = max(T, words[blocks[-1]["i0"]][blocks[-1]["cue"]][0] + 2.6)
    for b, nxt in zip(blocks, [*blocks[1:], None]):
        b["O"] = nxt["S"] if nxt else round(T + 1, 3)
        if b["kind"] == "devices":
            n = [len(p.split()) for p in b.pop("parts")]; w = words[b["i0"]] + (words[b["i0"] + 1] if b.pop("brk", False) else [])
            b["at"] = [w[n[0]][0], w[n[0] + n[1]][0]]          # когда тянуть провод ко второму и третьему устройству
            if b.pop("laptop_first", False):                   # по фразе ноутбук раньше телефона: at — [телефон, ноутбук]
                b["at"].reverse()
    import math
    return {"T": math.ceil(T * FPS) / FPS, "st": st, "lines": [p["line"] for p in ph], "words": words, "scenes": blocks}


def weigh(x):
    from scipy.signal import lfilter                      # K-взвешивание ITU-R BS.1770, 48 кГц
    x = lfilter([1.53512485958697, -2.69169618940638, 1.19839281085285], [1, -1.69065929318241, .73248077421585], x, axis=0)
    return lfilter([1, -2, 1], [1, -1.99004745483398, .99007225036621], x, axis=0)


def loud(x) -> float:
    import numpy as np
    return float(-.691 + 10 * np.log10((x ** 2).mean(0).sum() + 1e-12))


def ears(f: Path) -> list[tuple[str, float, float]]:
    r = subprocess.run([os.environ["STUDIO_VERA"], "--transcribe-words", str(f)], capture_output=True, text=True)
    try:
        segs = json.loads(r.stdout)["segments"]
    except (ValueError, KeyError):
        return []
    return [(w["w"], float(w["start"]), float(w["end"])) for s in segs for w in s["words"]]


def music(home: Path) -> dict:
    f = home / "music" / "list.json"
    return json.loads(f.read_text(encoding="utf-8")) if f.exists() else {}


def render(S, p: Path, heroes: Path, out: Path) -> str:
    """S — модуль studio.py: голоса, ход работы, ffmpeg."""
    import numpy as np, soundfile as sf
    pr = json.loads((p / "project.json").read_text(encoding="utf-8"))
    tracks = music(S.HOME)
    errs = check(pr, tracks)
    if errs:
        raise ValueError("; ".join(errs))
    ph, blocks = phrases(pr)
    tempo = SPEED * float(pr.get("speed", 1))
    (p / "lines").mkdir(exist_ok=True)
    st = S.Status(p / "status.json", len(ph) + 2)

    # 1. фразы голосом Веры: 4 дубля; лучший — разборчивый (уши Веры слышат то, что написано), похожий и в темпе
    ref = heroes / "vera" / "voice.wav"; hj = json.loads((heroes / "vera" / "hero.json").read_text(encoding="utf-8"))
    v, target, takes = S.Voices(), None, []
    for i, q in enumerate(ph):
        f = p / "lines" / f"{S.digest(q['say'], q['line'], ref, hj['ref_line'], tempo, q['take'])}.wav"
        if not f.exists():
            st.step(f"фраза {i + 1}: {q['line'][:40]}")
            if target is None:
                r, rsr = sf.read(ref, dtype="float32"); target = v.fingerprint(r, rsr)
            best, raw, cand = None, f.with_suffix(".raw.wav"), f.with_suffix(".new.wav")
            for _ in range(4):
                a, sr = v.cloned(q["say"], ref, hj["ref_line"])
                sf.write(raw, a, sr); S.run_ff(["-i", str(raw), "-af", f"atempo={tempo}", "-ar", str(SR), "-ac", "1", str(cand)])
                said = "".join(w for w, _, _ in ears(cand)); got = letters(said)
                clear = max(difflib.SequenceMatcher(None, got, letters(x)).ratio() for x in (q["say"], q["line"]))
                score = 3 * (1 - clear) + 1.2 * (1 - float(v.fingerprint(a, sr) @ target)) + .6 * abs(np.log(S.tempo(a, sr, q["say"]) / 5.0))
                score += .4 * (said.endswith("?") != q["line"].rstrip().endswith("?"))      # вопросом — только вопрос
                if best is None or score < best:
                    best = score; cand.replace(f)
            raw.unlink(missing_ok=True); cand.unlink(missing_ok=True)
        takes.append(f); st.tick()
    v.free()

    # 2. время: фразы, слова, сцены; громкость голоса по кадрам — высота волны
    au = [sf.read(f, dtype="float32")[0] for f in takes]
    au = [a / max(1e-6, float(np.percentile(np.abs(a), 99))) * .5 for a in au]
    J = timeline(ph, blocks, [len(a) / SR for a in au], [ears(f) for f in takes])
    T = J["T"]; n = int(round(T * SR)); frames = int(round(T * FPS)); voice = np.zeros(n)
    if T > MAX_SECONDS:
        raise ValueError(f"ролик выходит {T:.0f} с, а предел {MAX_SECONDS} — убери фразы")
    speech = np.zeros(n, bool)
    for (a0, _), a in zip(J["st"], au):
        k = int(a0 * SR); voice[k:k + len(a)] += a[:n - k]; speech[k:k + len(a)] = True
    h = SR // FPS; e = np.array([np.sqrt((voice[i * h:(i + 1) * h] ** 2).mean()) for i in range(frames)])
    e = np.clip(e / np.percentile(e[e > .01], 90), 0, 1); x, env = 0.0, []
    for q in e:
        x += (q - x) * (.7 if q > x else .25); env.append(round(float(x), 3))
    page = p / "page.html"
    page.write_text('<!DOCTYPE html><meta charset="utf-8"><meta http-equiv="Content-Security-Policy" content="default-src \'none\'; '
                    'script-src \'unsafe-inline\'; img-src data:"><script>const TIME=' +
                    json.dumps({**J, "e": env, "lux": float(pr.get("lux", 1)), "look": pr.get("look", "line")}, ensure_ascii=False).replace("<", "\\u003c") + ";\n" +
                    Path(__file__).with_name("line.js").read_text(encoding="utf-8") + "</script>", encoding="utf-8")

    # 3. кадры
    st.step(f"анимация: {frames} кадров")
    fr = p / "frames"; shutil.rmtree(fr, ignore_errors=True); fr.mkdir()
    try:
        r = subprocess.run([os.environ["STUDIO_VERA"], "--frames", str(page), str(fr), str(frames)], capture_output=True, text=True)
        if r.returncode != 0:
            raise RuntimeError("кадры не вышли: " + (r.stderr.strip().splitlines() or ["без объяснения"])[-1][:300])
        st.tick(); st.step("музыка и сборка")

        # 4. звук: голос и музыка на своих громкостях; без loudnorm — он поднимал бы музыку в паузах
        y = np.stack([voice, voice], 1); y *= 10 ** ((VOICE_LUFS - loud(weigh(y)[speech])) / 20)
        name = pr.get("music") or next(iter(tracks), "none")
        if name != "none":
            y += bed(S, tracks[name], n, T)
        sf.write(p / "mix.wav", y.astype(np.float32), SR, subtype="FLOAT")
        out.parent.mkdir(parents=True, exist_ok=True)
        S.run_ff(["-framerate", str(FPS), "-i", str(fr / "%05d.jpg"), "-i", str(p / "mix.wav"),
                  "-vf", "scale=in_range=pc:out_range=tv:out_color_matrix=bt709,format=yuv420p", "-c:v", "libx264", "-preset", "slow",
                  "-crf", "20", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv",
                  "-af", "alimiter=limit=0.84:level=disabled:attack=3:release=60", "-ar", str(SR), "-c:a", "aac", "-b:a", "256k",
                  "-t", f"{T:.3f}", "-movflags", "+faststart", str(out)])
    finally:
        shutil.rmtree(fr, ignore_errors=True); (p / "mix.wav").unlink(missing_ok=True)
    st.tick()
    text = f"готово: {out.name} · {T:.1f} с · {out.stat().st_size / 1048576:.1f} МБ · фраз {len(ph)}"
    if name != "none" and tracks[name].get("credit"):
        text += f" · в описании ролика указать: {tracks[name]['credit']}"
    st.write("done", text, out=out.name, seconds=round(T, 1))
    return text


def bed(S, track: dict, n: int, T: float):
    """Музыка под весь ролик: с удара бочки, тише голоса, с мягким началом и концом."""
    import numpy as np, soundfile as sf
    from scipy.signal import butter, sosfilt
    wav = S.HOME / "music" / (Path(track["file"]).stem + ".wav")
    if not wav.exists():
        S.run_ff(["-i", str(S.HOME / "music" / track["file"]), "-vn", "-ar", str(SR), "-ac", "2", str(wav)])
    a, _ = sf.read(wav); s = max(0, min(int(track.get("start", 0) * SR), len(a) - n - SR))
    w = sosfilt(butter(4, (35, 120), "band", fs=SR, output="sos"), a[s:s + SR].mean(1))
    e = np.sqrt((w[:len(w) // 480 * 480].reshape(-1, 480) ** 2).mean(1)); s += max(0, int(np.argmax(np.diff(e))) - 1) * 480
    m = a[s:s + n]
    if len(m) < n:
        m = np.resize(m, (n, 2))
    m = m * 10 ** ((MUSIC_LUFS - loud(weigh(m))) / 20); t = np.arange(n) / SR
    return m * (np.minimum(1, t / .6) * np.minimum(1, (T - t) / 1.6))[:, None]
