"""Студия Веры: герои и шортсы на Маке (руки vera-mac, действия mac_studio). Механика без смысла: что рисовать и
что говорить, пишет Hermes в файлах героя и проекта; здесь — только сделать по ним.

  studio.py hero   <папка героя>                       hero.json → look.png (лист); с голосом — ещё voice.wav (эталон)
                                                       и preview.mp4 (лист под голос)
  studio.py pictures <папка серии> <папка героев>      job.json → 01.png, 02.png… по очереди; ход и готовые файлы —
                                                       в status.json (руки Мака отправляют каждую, как только готова)
  studio.py render <папка проекта> <папка героев> <выход.mp4>   project.json → шортс; ход — в status.json проекта
  studio.py probes <папка пачки> <папка героев>        job.json → 01.mp4, 02.mp4… — пробы кадра на 3–8 с (картинка
                                                       с движением — объём по глубине, второй кадр с
                                                       растворением, наезд, — фраза голосом, звуковой фон, субтитр)
                                                       для ленты владельца;
                                                       готовые — в status.json, руки Мака отправляют их в ядро
  studio.py anim <папка проекта> <папка героев> <выход.mp4>     project.json → ролик «Линия» (anim.py, line.js)

Окружение (его даёт StudioHands): STUDIO_HOME — данные студии (venv с mflux, tts-venv с mlx-audio, models/),
STUDIO_FFMPEG — ffmpeg из коробки, STUDIO_VERA — сама Вера (уши и кадры), STUDIO_AGY — Antigravity CLI (художник
`google`, вход владельца в Google — общий с приложением Antigravity). Запускается питоном tts-venv. Всё уже сделанное кэшируется по содержимому:
поменял одну реплику — переозвучится одна реплика, одну картинку — перерисуется одна.
"""
from __future__ import annotations

import gc
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
from pathlib import Path

HOME = Path(os.environ.get("STUDIO_HOME", ""))
FF = os.environ.get("STUDIO_FFMPEG", "ffmpeg")
AGY = os.environ.get("STUDIO_AGY", "")
PAINTERS = ("flux", "google")
ASPECTS = {(768, 1344): "9:16", (1024, 1024): "1:1", (1344, 768): "16:9", (768, 1024): "3:4"}
MODELS = HOME / "models"
KLEIN = MODELS / "flux2-klein-4b-q8"
STYLE = ("Painted graphic novel style: gouache brush strokes, warm dramatic light, visible paper texture, inked outlines. "
         "No text, no speech bubbles, no watermark.")
VOWELS = re.compile(r"[аеёиоуыэюяАЕЁИОУЫЭЮЯ]")
FONT = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"
W, H, OW, OH, FPS = 768, 1344, 1080, 1920, 30
SIZES = {"vertical": (768, 1344), "square": (1024, 1024), "wide": (1344, 768)}
MAX_PICTURES = 12
MAX_PROBES = 12
PROBE_MIN, PROBE_MAX = 3.0, 8.0
LEAD, TAIL, END = 0.35, 0.55, 2.2


def digest(*parts) -> str:
    h = hashlib.sha1()
    for p in parts:
        h.update((p.read_bytes() if isinstance(p, Path) else json.dumps(p, ensure_ascii=False, sort_keys=True).encode()))
    return h.hexdigest()[:10]


class Status:
    """Ход работы в status.json — его читают руки Мака (status, доска)."""

    def __init__(self, path: Path, total: int):
        self.path, self.total, self.done, self.started = path, total, 0, time.time()
        self.files: list[dict] = []      # готовые картинки серии: каждая запись остаётся до конца — по ней их отправляют

    def write(self, state: str, text: str, **extra):
        data = {"state": state, "text": text, "done": self.done, "total": self.total,
                "started": self.started, "updated": time.time(), **({"files": self.files} if self.files else {}), **extra}
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(data, ensure_ascii=False), encoding="utf-8")
        tmp.replace(self.path)

    def step(self, text: str):
        self.write("running", text)

    def tick(self):
        self.done += 1


# MARK: картинки — FLUX.2 klein 4B (mflux)

def picture(prompt: str, out: Path, refs: list[Path], seed: int, w: int = W, h: int = H, painter: str = "flux") -> None:
    if painter == "google":
        return google_picture(prompt, out, refs, w, h)
    tool = HOME / "venv/bin" / ("mflux-generate-flux2-edit" if refs else "mflux-generate-flux2")
    cmd = [str(tool), "--model", str(KLEIN), "--base-model", "flux2-klein-4b", "--prompt", prompt,
           "--width", str(w), "--height", str(h), "--steps", "4", "--seed", str(seed), "--output", str(out)]
    if refs:
        cmd[1:1] = ["--image-paths", *map(str, refs)]
    out.unlink(missing_ok=True)          # mflux не перезаписывает файл, а кладёт рядом <имя>_1
    env = {"HOME": os.environ.get("HOME", ""), "PATH": "/usr/bin:/bin", "HF_HOME": str(HOME / "hf"),
           "HF_HUB_OFFLINE": "1", "HF_HUB_DISABLE_TELEMETRY": "1"}
    r = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if r.returncode != 0 or not out.exists():
        raise RuntimeError("картинка не вышла: " + (r.stderr.strip().splitlines() or ["mflux молчит"])[-1][:300])


# MARK: картинки — Nano Banana Pro через Antigravity CLI (подписка Google владельца)

def google_picture(prompt: str, out: Path, refs: list[Path], w: int, h: int) -> None:
    """Один ход агента Antigravity без окна (`agy -p`): он зовёт свой generate_image с образцами и кладёт out.png в
    свою временную папку. Условия Antigravity так разрешают: неизменённый CLI, вызванный как инструмент; его вход
    (токены) Вера не трогает. Сида нет — повтор рисует заново. Размер — пропорцией, пиксели решает модель."""
    agy = Path(AGY) if AGY else None
    if not agy or not os.access(agy, os.X_OK):
        raise RuntimeError("художника Google на Маке нет — scripts/antigravity-setup.sh; вход — в приложении Antigravity")
    aspect = ASPECTS.get((w, h)) or ("9:16" if h > w else "16:9" if w > h else "1:1")
    with tempfile.TemporaryDirectory(prefix=".google-", dir=out.parent) as tmp:
        t = Path(tmp)
        names = []
        for k, r in enumerate(refs, 1):
            shutil.copyfile(r, t / f"ref-{k}.png"); names.append(f"ref-{k}.png")
        ask = (f"Call the generate_image tool exactly once, aspect ratio {aspect}. "
               + (f"Pass these files from this folder to it as reference images, in this order: {', '.join(names)}. "
                  if names else "")
               + "Use the image prompt between the lines unchanged.\n-----\n" + prompt + "\n-----\n"
               "Save the result in this folder as out.png (convert with sips if the tool gives another format). "
               "Do nothing else. Reply with the file path, or ERROR: <reason>.")
        env = {"HOME": os.environ.get("HOME", ""), "PATH": "/usr/bin:/bin"}
        try:
            r = subprocess.run([str(agy), "-p", ask, "--output-format", "json", "--print-timeout", "8m",
                                "--disable-slash-commands"], cwd=t, env=env, capture_output=True, text=True, timeout=600)
        except subprocess.TimeoutExpired:
            raise RuntimeError("картинка Google не вышла за 10 минут")
        png = t / "out.png"
        if not png.exists():
            try:
                said = json.loads(r.stdout or "{}")
                why = said.get("error") or said.get("response") or ""
            except json.JSONDecodeError:
                why = ""
            why = str(why).strip() or (r.stderr.strip().splitlines() or ["agy молчит"])[-1]
            raise RuntimeError("картинка Google не вышла: " + why[:300])
        if png.read_bytes()[:8] != b"\x89PNG\r\n\x1a\n":   # агент мог положить JPEG под именем .png
            subprocess.run(["/usr/bin/sips", "-s", "format", "png", str(png), "--out", str(png)],
                           capture_output=True, check=True)
        out.unlink(missing_ok=True)
        shutil.move(png, out)


# MARK: голос — Qwen3-TTS (mlx-audio)

class Voices:
    def __init__(self):
        self.design = self.base = None

    def _load(self, name: str):
        from mlx_audio.tts.utils import load_model
        return load_model(str(MODELS / name))

    def free(self):
        import mlx.core as mx
        self.design = self.base = None
        gc.collect(); mx.clear_cache()

    @staticmethod
    def _join(it):
        import numpy as np
        return np.concatenate([np.array(r.audio) for r in it]).astype(np.float32)

    def designed(self, text: str, description: str):
        if self.design is None:
            self.design = self._load("qwen3-tts-1.7B-VoiceDesign-8bit")
        return trim(self._join(self.design.generate_voice_design(text=text, language="Russian", instruct=description)),
                    self.design.sample_rate), self.design.sample_rate

    def cloned(self, text: str, ref: Path, ref_text: str):
        if self.base is None:
            self.base = self._load("qwen3-tts-1.7B-Base-8bit")
        a = self._join(self.base.generate(text=text, ref_audio=str(ref), ref_text=ref_text, lang_code="ru"))
        return trim(a, self.base.sample_rate), self.base.sample_rate

    def fingerprint(self, a, sr):
        import mlx.core as mx, numpy as np
        if self.base is None:
            self.base = self._load("qwen3-tts-1.7B-Base-8bit")
        e = np.array(self.base.extract_speaker_embedding(mx.array(a), sr=sr)).reshape(-1)
        return e / np.linalg.norm(e)


def trim(a, sr, db=-40):
    import numpy as np
    h = int(sr * 0.01)
    e = np.array([np.sqrt((a[i:i + h] ** 2).mean() + 1e-12) for i in range(0, max(1, len(a) - h), h)])
    on = np.where(20 * np.log10(e) > 20 * np.log10(e.max()) + db)[0]
    return a[max(0, on[0] * h - h * 3): min(len(a), (on[-1] + 1) * h + h * 8)] if len(on) else a


def tempo(a, sr, text) -> float:
    return len(VOWELS.findall(text)) / max(0.1, len(a) / sr)


# MARK: герой

def hero(d: Path) -> str:
    import numpy as np, soundfile as sf
    spec = json.loads((d / "hero.json").read_text(encoding="utf-8"))
    for k in ("name", "look"):
        if not str(spec.get(k) or "").strip():
            raise ValueError(f"у героя нет «{k}»")
    made = spec.get("_made", {})
    said = []
    # Свой стиль героя (style) — вместо стиля студии, а не вдобавок: два стиля в одном промпте смешиваются.
    style = str(spec.get("style") or "").strip() or STYLE
    painter = str(spec.get("painter") or "flux")
    look_key = digest(spec["look"], spec.get("look_seed", 1), style, *([painter] if painter != "flux" else []))
    if made.get("look") != look_key or not (d / "look.png").exists():
        picture(f"Character reference sheet: {spec['look']}. Full body, standing, three-quarter view, plain light beige "
                f"background, nothing else. {style}", d / "look.png", [], int(spec.get("look_seed", 1)), 768, 1024, painter)
        made["look"] = look_key; said.append("лист нарисован")
    if not (str(spec.get("voice") or "").strip() and str(spec.get("ref_line") or "").strip()):
        spec["_made"] = made          # без голоса — только лист: голос добавится, когда появятся voice и ref_line
        (d / "hero.json").write_text(json.dumps(spec, ensure_ascii=False, indent=1), encoding="utf-8")
        (d / "preview.mp4").unlink(missing_ok=True)
        return ", ".join(said + ["без голоса"]) if said else "без изменений, без голоса"
    voice_key = digest(spec["voice"], spec["ref_line"], spec.get("voice_seed", 1))
    if made.get("voice") != voice_key or not (d / "voice.wav").exists():
        v = Voices()
        takes = []
        for _ in range(3):
            a, sr = v.designed(spec["ref_line"], spec["voice"])
            takes.append((abs(np.log(tempo(a, sr, spec["ref_line"]) / 5.0)), a, sr))
        _, a, sr = min(takes, key=lambda t: t[0])
        sf.write(d / "voice.wav", a, sr)
        v.free()
        made["voice"] = voice_key; said.append("голос сделан")
    spec["_made"] = made
    (d / "hero.json").write_text(json.dumps(spec, ensure_ascii=False, indent=1), encoding="utf-8")
    # показ: лист и голос героя одним роликом — его можно отправить владельцу
    run_ff(["-loop", "1", "-i", str(d / "look.png"), "-i", str(d / "voice.wav"),
            "-vf", "scale=768:1024,format=yuv420p", "-c:v", "libx264", "-tune", "stillimage", "-c:a", "aac",
            "-shortest", str(d / "preview.mp4")])
    return ", ".join(said) or "без изменений"


# MARK: шортс

def run_ff(args: list[str]) -> None:
    r = subprocess.run([FF, "-v", "error", "-y", *args], capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError("ffmpeg: " + r.stderr.strip()[-300:])


def caption(path: Path, text: str | None, name: str | None, title: tuple[str, str] | None = None) -> None:
    from PIL import Image, ImageDraw, ImageFont
    img = Image.new("RGBA", (OW, OH), (0, 0, 0, 0)); d = ImageDraw.Draw(img)
    if title:
        for t, size, y in ((title[0], 96, 260), (title[1], 52, 390)):
            if t:
                f = ImageFont.truetype(FONT, size); w = d.textlength(t, font=f)
                d.text(((OW - w) / 2, y), t, font=f, fill="white", stroke_width=6, stroke_fill="black")
    if text:
        f, fn = ImageFont.truetype(FONT, 50), ImageFont.truetype(FONT, 34)
        lines = textwrap.wrap(text, 30); lh = 64; h = len(lines) * lh + 90; y0 = OH - h - 170
        d.rounded_rectangle([60, y0, OW - 60, y0 + h], 26, fill=(255, 248, 216, 240), outline="black", width=5)
        d.text((95, y0 + 18), (name or "").upper(), font=fn, fill=(170, 40, 40))
        for i, l in enumerate(lines):
            d.text((95, y0 + 66 + i * lh), l, font=f, fill="black")
    img.save(path)


def check_project(pr: dict, heroes: Path) -> list[str]:
    """Ошибки проекта — понятные Hermes, до того как что-то считать."""
    errs = []
    shots = pr.get("shots")
    if not isinstance(shots, list) or not shots:
        return ["нет shots — список планов"]
    if len(shots) > 20:
        errs.append("планов больше 20 — шортс слишком длинный")
    seen = set()
    for i, s in enumerate(shots):
        tag = f"план {i + 1}"
        if not str(s.get("picture") or "").strip():
            errs.append(f"{tag}: нет picture — что нарисовать (по-английски)")
        for h in s.get("who") or []:
            if not (heroes / h / "look.png").exists():
                errs.append(f"{tag}: героя «{h}» нет — сначала hero")
        ln = s.get("line")
        if ln:
            if not str(ln.get("text") or "").strip():
                errs.append(f"{tag}: у реплики нет text")
            if not (heroes / str(ln.get("who")) / "voice.wav").exists():
                errs.append(f"{tag}: у реплики нет голоса героя «{ln.get('who')}» — сначала hero")
        elif not s.get("seconds"):
            errs.append(f"{tag}: нет ни line, ни seconds — сколько держать кадр")
        seen.add(i)
    return errs


def render(p: Path, heroes: Path, out: Path) -> str:
    import numpy as np, soundfile as sf
    pr = json.loads((p / "project.json").read_text(encoding="utf-8"))
    errs = check_project(pr, heroes)
    if errs:
        raise ValueError("; ".join(errs))
    shots = pr["shots"]; style = pr.get("style") or STYLE
    (p / "panels").mkdir(exist_ok=True); (p / "lines").mkdir(exist_ok=True); (p / "render").mkdir(exist_ok=True)
    st = Status(p / "status.json", 2 * len(shots) + 1)
    hero_of = lambda h: json.loads((heroes / h / "hero.json").read_text(encoding="utf-8"))

    # 1. реплики — голосом эталона героя: 4 дубля, лучший по похожести на эталон и темпу
    v = Voices(); lines = {}
    for i, s in enumerate(shots):
        ln = s.get("line")
        if ln:
            ref = heroes / ln["who"] / "voice.wav"; hj = hero_of(ln["who"])
            f = p / "lines" / f"{i + 1}-{digest(ln['text'], ref, hj['ref_line'])}.wav"
            if not f.exists():
                st.step(f"реплика {i + 1}: {ln['text'][:40]}")
                r, rsr = sf.read(ref, dtype="float32"); target = v.fingerprint(r, rsr); best = None
                for _ in range(4):
                    a, sr = v.cloned(ln["text"], ref, hj["ref_line"])
                    score = 1.2 * (1 - float(v.fingerprint(a, sr) @ target)) + 0.6 * abs(np.log(tempo(a, sr, ln["text"]) / 5.0))
                    if best is None or score < best[0]:
                        best = (score, a, sr)
                sf.write(f, best[1], best[2])
            lines[i] = f
        st.tick()
    v.free()

    # 2. картинки — герои по их листам, без героев — по описанию
    panels = {}
    for i, s in enumerate(shots):
        who = list(s.get("who") or [])
        refs = [heroes / h / "look.png" for h in who]
        cast = " ".join(f"Image {k + 1} shows {hero_of(h)['look']} — draw exactly this character." for k, h in enumerate(who))
        prompt = (f"One single full-bleed vertical illustration of one scene, no panel borders, no comic page grid. "
                  f"{s['picture']} {cast} {style}")
        seed = int(s.get("seed", 7))
        f = p / "panels" / f"{i + 1}-{digest(prompt, seed, *refs)}.png"
        if not f.exists():
            st.step(f"картинка {i + 1}")
            picture(prompt, f, refs, seed)
        panels[i] = f
        st.tick()

    # 3. сборка: кадр держится, пока звучит реплика (+паузы), наезд/отъезд, плашка с репликой, название в конце
    st.step("сборка")
    ins, fl, amix, t = [], [], [], 0.0
    n = len(shots)
    for i, s in enumerate(shots):
        ln = s.get("line")
        ld = (len(sf.read(lines[i])[0]) / sf.info(lines[i]).samplerate) if ln else 0.0
        d = (LEAD + ld + TAIL) if ln else float(s["seconds"])
        d += END if i == n - 1 else 0
        fr = round(d * FPS)
        cap = p / "render" / f"cap{i + 1}.png"
        caption(cap, ln["text"] if ln else s.get("caption"), hero_of(ln["who"])["name"] if ln else None)
        for src in (panels[i], cap):
            ins += ["-loop", "1", "-framerate", str(FPS), "-t", f"{fr / FPS:.4f}", "-i", str(src)]
        z = f"1+0.07*on/{fr}" if i % 2 == 0 else f"1.07-0.07*on/{fr}"
        fl.append(f"[{2 * i}]scale={OW * 2}:{OH * 2},zoompan=z='{z}':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:"
                  f"s={OW}x{OH}:fps={FPS}[p{i}];[p{i}][{2 * i + 1}]overlay,trim=end_frame={fr},setpts=PTS-STARTPTS,"
                  f"format=yuv420p[v{i}]")
        if ln:
            amix.append((lines[i], t + LEAD))
        t += fr / FPS
    title = p / "render" / "title.png"
    caption(title, None, None, (pr.get("title") or "", pr.get("subtitle") or ""))
    na = 2 * n
    for f, _ in amix:
        ins += ["-i", str(f)]
    ins += ["-loop", "1", "-framerate", str(FPS), "-t", f"{t:.3f}", "-i", str(title)]
    fl.append("".join(f"[v{i}]" for i in range(n)) + f"concat=n={n}:v=1:a=0[vc]")
    fl.append(f"[vc][{na + len(amix)}]overlay=enable='gte(t,{t - END + 0.2:.2f})'[v]")
    if amix:
        for j, (_, at) in enumerate(amix):
            fl.append(f"[{na + j}]aresample=48000,adelay={int(at * 1000)}:all=1[a{j}]")
        fl.append("".join(f"[a{j}]" for j in range(len(amix))) + f"amix=inputs={len(amix)}:normalize=0,"
                  "loudnorm=I=-16:TP=-1.5,apad[a]")
    else:
        fl.append("anullsrc=r=48000:cl=stereo[a]")
    out.parent.mkdir(parents=True, exist_ok=True)
    run_ff([*ins, "-filter_complex", ";".join(fl), "-map", "[v]", "-map", "[a]", "-t", f"{t:.3f}",
            "-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p", "-c:a", "aac", "-b:a", "192k",
            str(out)])
    st.tick()
    mb = out.stat().st_size / 1048576
    text = f"готово: {out.name} · {t:.1f} с · {mb:.1f} МБ · планов {n}"
    st.write("done", text, out=out.name, seconds=round(t, 1))
    return text


# MARK: картинки серией — без голоса и сборки

def pictures(job: Path, heroes: Path) -> str:
    """Каждая картинка — своим файлом, по очереди; status.json называет готовые, руки Мака отправляют их сразу."""
    spec = json.loads((job / "job.json").read_text(encoding="utf-8"))
    items = spec.get("items") or []
    if not items or len(items) > MAX_PICTURES:
        raise ValueError(f"картинок от 1 до {MAX_PICTURES}")
    st = Status(job / "status.json", len(items)); files = st.files
    for i, it in enumerate(items):
        who = [h for h in it.get("who") or []]
        refs = [heroes / h / "look.png" for h in who]
        for r in refs:
            if not r.exists():
                raise ValueError(f"картинка {i + 1}: героя «{r.parent.name}» нет — сначала hero")
        cast = " ".join(f"Image {k + 1} shows {json.loads((heroes / h / 'hero.json').read_text(encoding='utf-8'))['look']} "
                        f"— draw exactly this character." for k, h in enumerate(who))
        style = str(it.get("style") or "").strip() or STYLE
        w, h = SIZES.get(str(it.get("size") or "vertical"), SIZES["vertical"])
        painter = str(it.get("painter") or "flux")
        # FLUX на «comic» рисует страницу сеткой — ему одна иллюстрация явно; Google рисует то, что просят, и страницу
        # комикса тоже, если она в picture.
        lead = "One single illustration of one scene, no panel borders, no comic page grid. " if painter == "flux" else ""
        prompt = f"{lead}{it['picture']} {cast} {style}"
        seed = int(it.get("seed", 7))
        f = job / f"{i + 1:02d}.png"
        st.step(f"картинка {i + 1}/{len(items)}")
        t0 = time.time()
        picture(prompt, f, refs, seed, w, h, painter)
        st.tick()
        files.append({"file": f.name, "n": i + 1, "seconds": round(time.time() - t0),
                      "caption": str(it.get("caption") or "").strip()[:200]})
        st.write("running", f"картинка {i + 1}/{len(items)} готова")
    text = f"готово картинок: {len(files)} за {round(time.time() - st.started)} с"
    st.write("done", text)
    return text


# MARK: пробы кадра — лента владельца

def subtitle(path: Path, text: str) -> None:
    """Субтитр как в шортсах: крупно, белым с чёрной обводкой, по центру в нижней трети — ниже лиц и главного предмета
    (промпт картинки держит их в верхних двух третях) и выше подписей и кнопок ленты на телефоне."""
    from PIL import Image, ImageDraw, ImageFont
    img = Image.new("RGBA", (OW, OH), (0, 0, 0, 0)); d = ImageDraw.Draw(img)
    f = ImageFont.truetype(FONT, 64); lh = 80
    lines = textwrap.wrap(text, 22)[:4]
    y0 = int(OH * 0.75) - len(lines) * lh // 2
    for i, l in enumerate(lines):
        w = d.textlength(l, font=f)
        d.text(((OW - w) / 2, y0 + i * lh), l, font=f, fill="white", stroke_width=7, stroke_fill="black")
    img.save(path)


MOTION = {"in": "1+0.10*on/{fr}", "out": "1.10-0.10*on/{fr}"}
DEPTH = {"depth": "push", "pull": "pull", "drift": "drift"}       # объём по глубине — motion.py в venv
MOTIONS = ("depth", "pull", "drift", "two", "in", "out")
SOUNDS = ("night", "rain", "wind", "room", "city", "pad", "none")
BED_DB = -30.0          # фон под голосом, RMS в dBFS


def moving(pic: Path, seconds: float, out: Path, move: str, seed: int) -> None:
    """Объём: камера сквозь сцену по карте глубины (hands/motion.py, питон venv — там torch и opencv)."""
    r = subprocess.run([str(HOME / "venv/bin/python"), "-I", str(Path(__file__).with_name("motion.py")), str(pic),
                        f"{seconds:.3f}", str(out), "--move", move, "--seed", str(seed)],
                       env={"HOME": os.environ.get("HOME", ""), "PATH": "/usr/bin:/bin", "STUDIO_HOME": str(HOME),
                            "STUDIO_FFMPEG": FF, "HF_HOME": str(HOME / "hf"), "HF_HUB_OFFLINE": "1",
                            "HF_HUB_DISABLE_TELEMETRY": "1"},
                       capture_output=True, text=True)
    if r.returncode != 0 or not out.exists():
        raise RuntimeError("движение не вышло: " + (r.stderr.strip().splitlines() or ["motion.py молчит"])[-1][:300])


def bed(kind: str, seconds: float, out: Path, seed: int = 7, sr: int = 48000) -> None:
    """Звуковой фон без сэмплов — синтез из шума и тонов: ночь, дождь, ветер, комната, город, тёплый аккорд."""
    import numpy as np, soundfile as sf
    from scipy.signal import butter, sosfilt
    rng = np.random.default_rng(seed)
    n = int(seconds * sr); t = np.arange(n) / sr

    def band(x, lo=None, hi=None):
        if lo and hi:
            return sosfilt(butter(2, [lo, hi], "bandpass", fs=sr, output="sos"), x)
        return sosfilt(butter(2, hi or lo, "lowpass" if hi else "highpass", fs=sr, output="sos"), x)

    def brown(k):
        x = np.cumsum(rng.standard_normal(k)); return band(x - np.convolve(x, np.ones(4800) / 4800, "same"), 20)

    def ch():
        if kind == "night":
            return band(brown(n), hi=300) + 0.15 * band(rng.standard_normal(n), 3000, 7000) * (0.6 + 0.4 * np.sin(2 * np.pi * 0.13 * t))
        if kind == "rain":
            x = band(rng.standard_normal(n), 600, 9000)
            drops = np.zeros(n); idx = rng.integers(0, n, int(seconds * 40)); drops[idx] = rng.uniform(0.5, 3, len(idx))
            return x + band(np.convolve(drops, np.exp(-np.arange(400) / 60), "same"), 1500, 6000)
        if kind == "wind":
            x = rng.standard_normal(n); out_ = np.zeros(n); blk = 2400
            for i in range(0, n, blk):
                c = 300 + 250 * np.sin(2 * np.pi * 0.11 * i / sr + seed)
                out_[i:i + blk] = band(x[max(0, i - blk):i + blk], c * 0.6, c * 1.8)[-len(x[i:i + blk]):]
            return out_ * (0.55 + 0.45 * np.sin(2 * np.pi * 0.17 * t + seed) ** 2)
        if kind == "room":
            return 0.5 * band(brown(n), hi=200)
        if kind == "city":
            return band(brown(n), hi=900) * (0.7 + 0.3 * np.sin(2 * np.pi * 0.07 * t + seed))
        if kind == "pad":
            f0 = 110.0 * 2 ** (rng.integers(-3, 4) / 12)
            notes = [f0, f0 * 1.5, f0 * 2, f0 * 2.378]          # тоника, квинта, октава, малая терция сверху
            x = sum(np.sin(2 * np.pi * f * (1 + d) * t + rng.uniform(0, 6)) for f in notes for d in (-0.002, 0.002))
            return band(x, hi=1800) * (0.75 + 0.25 * np.sin(2 * np.pi * 0.2 * t))
        return np.zeros(n)

    a = np.stack([ch(), ch()], axis=1) if kind != "pad" else np.repeat(ch()[:, None], 2, axis=1)
    rms = float(np.sqrt((a ** 2).mean())) or 1.0
    a = a / rms * 10 ** (BED_DB / 20)
    f = min(n // 4, int(0.5 * sr)); env = np.ones(n); env[:f] = np.linspace(0, 1, f); env[n - f:] = np.linspace(1, 0, f)
    sf.write(out, (a * env[:, None]).astype(np.float32), sr)


def duration(path: Path) -> float:
    r = subprocess.run([FF, "-i", str(path)], capture_output=True, text=True)
    m = re.search(r"Duration: (\d+):(\d+):([\d.]+)", r.stderr)
    if not m:
        raise RuntimeError(f"не прочитать длину {path.name}")
    return int(m[1]) * 3600 + int(m[2]) * 60 + float(m[3])


CUT_FADE = 0.4
# Переходы между кадрами сцены (xfade ffmpeg) и их длина; «cut» — склейка встык (два кадра растворения: xfade короче
# кадра, 0,033 с при 30 к/с, роняет весь следующий ролик).
TRANSITIONS = {"cut": ("fade", 2 / FPS), "fade": ("fade", 0.6), "soft": ("fade", CUT_FADE), "black": ("fadeblack", 0.8),
               "slide": ("slideleft", 0.5), "zoom": ("zoomin", 0.6), "wipe": ("wipeleft", 0.5)}
MAX_SHOTS = 10


def frames_long(path: Path) -> float:
    """Длина картинки ролика (по числу кадров, без декодирования): контейнер длиннее на хвост звука AAC, а xfade
    со смещением за концом картинки молча обрывает склейку на первом ролике."""
    r = subprocess.run([FF, "-i", str(path), "-map", "0:v:0", "-c", "copy", "-f", "null", "-"],
                       capture_output=True, text=True)
    m = re.findall(r"frame=\s*(\d+)", r.stderr)
    if not m:
        raise RuntimeError(f"не прочитать длину {path.name}")
    return int(m[-1]) / FPS


def join(clips: list[Path], into: list[str], out: Path) -> float:
    """Ролики со звуком — один ролик: между соседями переход into[k] (имя из TRANSITIONS) на картинке и звуке."""
    if len(clips) == 1:
        run_ff(["-i", str(clips[0]), "-c", "copy", str(out)]); return duration(out)
    ds = [frames_long(c) for c in clips]
    ins = [a for c in clips for a in ("-i", str(c))]
    fl, v, a, off, total = [], "[0:v]", "[0:a]", 0.0, ds[0]
    for k in range(1, len(clips)):
        kind, x = TRANSITIONS.get(into[k - 1], TRANSITIONS["fade"])
        off += ds[k - 1] - x
        fl.append(f"{v}[{k}:v]xfade=transition={kind}:duration={x:.4f}:offset={off:.4f}[v{k}]")
        fl.append(f"{a}[{k}:a]acrossfade=d={x:.4f}[a{k}]")
        v, a = f"[v{k}]", f"[a{k}]"; total += ds[k] - x
    fl.append(f"{a}aresample=48000[ao]")
    run_ff([*ins, "-filter_complex", ";".join(fl), "-map", v, "-map", "[ao]", "-c:v", "libx264", "-crf", "20",
            "-preset", "medium", "-pix_fmt", "yuv420p", "-movflags", "+faststart", "-c:a", "aac", "-b:a", "160k", str(out)])
    return total


def cut(ids: list[str], studio: Path, out: Path) -> float:
    """Сцена из готовых кадров ленты: их ролики встык с мягким растворением (картинка и звук), без рисования."""
    clips = []
    for x in ids:
        b, n = x.split("/")
        c = studio / b / f"{n}.mp4"
        if not c.exists():
            raise ValueError(f"нет ролика {x} на Маке")
        clips.append(c)
    return join(clips, ["soft"] * (len(clips) - 1), out)


def shots_of(it: dict) -> list[dict]:
    """Кадры пробы: `shots` (сцена из 1–10 кадров) или сама проба — один кадр."""
    return [dict(x) for x in it["shots"]] if it.get("shots") else [it]


def probes(job: Path, heroes: Path) -> str:
    """Пробы ленты: проба — сцена из 1–10 кадров (`shots`) или один кадр. У кадра своя картинка (следующий кадр
    рисуется правкой предыдущего — та же сцена), движение, фраза голосом с субтитром; между кадрами — переход,
    под всей пробой — звуковой фон. Сначала все голоса (модели голоса в памяти), потом картинки и сборка; каждая
    готовая проба — в status.json сразу."""
    import soundfile as sf
    spec = json.loads((job / "job.json").read_text(encoding="utf-8"))
    items = spec.get("items") or []
    if not items or len(items) > MAX_PROBES:
        raise ValueError(f"проб от 1 до {MAX_PROBES}")
    for i, it in enumerate(items):
        if it.get("cut"):
            continue
        if not 1 <= len(shots_of(it)) <= MAX_SHOTS:
            raise ValueError(f"проба {i + 1}: кадров от 1 до {MAX_SHOTS}")
        for sh in shots_of(it):
            h = str(sh.get("hero") or it.get("hero") or "")
            if h and not (heroes / h / "look.png").exists():
                raise ValueError(f"проба {i + 1}: героя «{h}» нет — сначала hero")
            sp = str(sh.get("speaker") or it.get("speaker") or "")
            if sh.get("line") and (sp or h) and not (heroes / (sp or h) / "voice.wav").exists():
                raise ValueError(f"проба {i + 1}: у «{sp or h}» нет голоса")
    st = Status(job / "status.json", 2 * len(items)); files = st.files
    hero_of = lambda h: json.loads((heroes / h / "hero.json").read_text(encoding="utf-8"))

    v = Voices(); voices = {}
    for i, it in enumerate(items):
        for k, sh in enumerate(shots_of(it) if not it.get("cut") else []):
            text = str(sh.get("line") or "").strip()
            if not text:
                continue
            st.step(f"голос {i + 1}/{len(items)}")
            h = str(sh.get("speaker") or it.get("speaker") or sh.get("hero") or it.get("hero") or "")
            if h:
                a, sr = v.cloned(text, heroes / h / "voice.wav", hero_of(h)["ref_line"])
            else:
                a, sr = v.designed(text, str(sh.get("voice") or it.get("voice")
                                             or "A calm young woman's voice, warm, unhurried."))
            f = job / f"{i + 1:02d}-{k + 1:02d}.wav"
            sf.write(f, a, sr)
            voices[(i, k)] = f
        st.tick()
    v.free()

    for i, it in enumerate(items):
        n = i + 1
        t0 = time.time(); out = job / f"{n:02d}.mp4"
        if it.get("cut"):
            # Сцена из готовых кадров — склейка, без рисования.
            st.step(f"сцена {n}/{len(items)}")
            d = cut([str(x) for x in it["cut"]], job.parent, out)
            st.tick()
            files.append({"file": out.name, "n": n, "of": len(items), "seconds": round(time.time() - t0),
                          "length": round(d, 1), "caption": str(it.get("note") or "").strip()[:200],
                          "line": "", "picture": "сцена: " + " → ".join(map(str, it["cut"]))[:580],
                          "motion": "cut", "sound": "", "scene": str(it.get("scene") or "")[:60],
                          "cut": " ".join(map(str, it["cut"]))[:600]})
            st.write("running", f"сцена {n}/{len(items)} готова")
            continue
        seed = int(it.get("seed", 7))
        shots = shots_of(it); clips, into, motions = [], [], []
        for k, sh in enumerate(shots):
            st.step(f"проба {n}/{len(items)}: кадр {k + 1}/{len(shots)}" if len(shots) > 1 else f"кадр {n}/{len(items)}")
            h = str(sh.get("hero") or it.get("hero") or "")
            refs = [heroes / h / "look.png"] if h else []
            cast = f"Image 1 shows {hero_of(h)['look']} — draw exactly this character." if h else ""
            prev = None
            if k == 0:
                # Сосед готового кадра (after / before: «<пачка>/NN»): его картинка — образец, сцена продолжается.
                near = str(it.get("after") or it.get("before") or "")
                if "/" in near and (job.parent / near.split("/")[0] / f"{near.split('/')[1]}.png").exists():
                    prev = job.parent / near.split("/")[0] / f"{near.split('/')[1]}.png"
                    side = "previous" if it.get("after") else "next"
                    moment = "next" if it.get("after") else "previous"
            elif sh.get("keep"):
                # Тот же план, что-то изменилось — правкой предыдущего кадра. Новый ракурс правкой не выходит: FLUX edit
                # держит кадровку образца (проба 2026-12-03 — «крупный план» повторил общий), поэтому он рисуется
                # заново по описанию, с тем же стилем и сидом сцены.
                prev, side, moment = job / f"{n:02d}-{k:02d}.png", "previous", "next"
            if prev is not None:
                refs.append(prev)
                cast += (f" Image {len(refs)} is the {side} moment of this shot: keep the same place, characters, "
                         f"light, style and framing — this is the {moment} moment.")
            style = str(sh.get("style") or it.get("style") or "").strip() or STYLE
            text = str(sh.get("line") or "").strip()
            # Субтитр ляжет на нижнюю треть кадра (subtitle) — лица и главный предмет держим выше.
            room = (" Keep faces and the main subject in the upper two thirds; the bottom third is calm background "
                    "(floor, table, water, shadow) with nothing important.") if text else ""
            prompt = (f"One single full-bleed vertical illustration of one scene, no panel borders, no comic page grid. "
                      f"{sh['picture']} {cast}{room} {style}")
            pic = job / (f"{n:02d}.png" if len(shots) == 1 else f"{n:02d}-{k + 1:02d}.png")
            sseed = int(sh.get("seed", seed))      # один сид на сцену — ближе манера и палитра кадров
            picture(prompt, pic, refs, sseed)
            vk = voices.get((i, k))
            speech = (len(sf.read(vk)[0]) / sf.info(vk).samplerate) if vk else 0.0
            d = max(float(sh.get("seconds") or 0), LEAD + speech + TAIL if speech else PROBE_MIN)
            d = min(max(d, PROBE_MIN), PROBE_MAX)
            motion = str(sh.get("motion") or "depth")
            motion = "depth" if motion not in MOTIONS else motion
            clip = job / f"{n:02d}-{k + 1:02d}-shot.mp4"
            shot(job, pic, d, motion, sh, style, sseed, text if sh.get("subtitle", it.get("subtitle", True)) is not False
                 else "", vk, clip)
            clips.append(clip); motions.append(motion + (f" → {str(sh.get('then'))[:120]}" if motion == "two" else ""))
            if k:
                into.append(str(sh.get("into") or "fade"))
        if len(shots) > 1:
            # Картинка пробы «NN.png» — образец для соседей готового кадра (after / before): последний кадр сцены.
            shutil.copyfile(job / f"{n:02d}-{len(shots):02d}.png", job / f"{n:02d}.png")
        joined = job / f"{n:02d}-joined.mp4"
        d = join(clips, into, joined)
        sound = str(it.get("sound") or "none")
        if sound in SOUNDS and sound != "none":
            b = job / f"{n:02d}-bed.wav"
            bed(sound, d, b, seed)
            run_ff(["-i", str(joined), "-i", str(b), "-filter_complex",
                    "[1]aresample=48000,apad[b];[0:a][b]amix=inputs=2:normalize=0:duration=first[a]",
                    "-map", "0:v", "-map", "[a]", "-c:v", "copy", "-c:a", "aac", "-b:a", "160k",
                    "-movflags", "+faststart", str(out)])
        else:
            run_ff(["-i", str(joined), "-c", "copy", "-movflags", "+faststart", str(out)])
        for c in (*clips, joined):
            c.unlink(missing_ok=True)
        st.tick()
        lines = [str(sh.get("line") or "").strip() for sh in shots]
        many = len(shots) > 1
        files.append({"file": out.name, "n": n, "of": len(items), "seconds": round(time.time() - t0), "length": round(d, 1),
                      "caption": str(it.get("note") or "").strip()[:200],
                      "line": " / ".join(x for x in lines if x)[:600],
                      "picture": (" | ".join(f"{k + 1}: {sh['picture']}" for k, sh in enumerate(shots)) if many
                                  else str(it.get("picture") or ""))[:1500],
                      "style": str(it.get("style") or "")[:300],
                      "voice": str(it.get("speaker") or it.get("voice") or it.get("hero") or "")[:300],
                      "motion": (" | ".join(f"{m}" + (f" ⟶{x}" if x else "") for m, x in zip(motions, ["", *into]))
                                 if many else motions[0]),
                      "sound": sound if sound in SOUNDS else "none",
                      **({"shots": len(shots)} if many else {}),
                      **{k: str(it[k]) for k in ("redo_of", "after", "before", "scene") if it.get(k)}})
        st.write("running", f"проба {n}/{len(items)} готова")
    text = f"готово проб: {len(files)} за {round(time.time() - st.started)} с"
    st.write("done", text)
    return text


def shot(job: Path, pic: Path, d: float, motion: str, sh: dict, style: str, seed: int, text: str, voice: Path | None,
         out: Path) -> None:
    """Один кадр пробы: картинка в движении, субтитр, фраза голосом (или тишина) — ролик длиной d."""
    fr = round(d * FPS)
    if motion in MOTION:
        z = MOTION[motion].format(fr=fr)
        ins = ["-loop", "1", "-framerate", str(FPS), "-t", f"{d:.3f}", "-i", str(pic)]
        fl = [f"[0]scale={OW * 2}:{OH * 2},zoompan=z='{z}':x='iw/2-iw/zoom/2':y='ih/2-ih/zoom/2':d=1:s={OW}x{OH}:fps={FPS}[p]"]
    else:
        mv = pic.with_name(pic.stem + "-move.mp4")
        if motion == "two":
            # Второй кадр — правка первого (та же сцена, что-то изменилось), между ними растворение.
            pic2 = pic.with_name(pic.stem + "b.png")
            picture(f"Image 1 is the previous moment of this scene. Draw the next moment: the same scene, the same "
                    f"characters, the same style and framing. {sh.get('then') or 'A moment later.'} {style}",
                    pic2, [pic], seed + 1)
            x = 0.8; half = (d + x) / 2
            a1, a2 = pic.with_name(pic.stem + "-a.mp4"), pic.with_name(pic.stem + "-b.mp4")
            moving(pic, half, a1, "push", seed); moving(pic2, half, a2, "push", seed + 1)
            run_ff(["-i", str(a1), "-i", str(a2), "-filter_complex",
                    f"[0][1]xfade=transition=fade:duration={x}:offset={half - x:.3f},format=yuv420p",
                    "-c:v", "libx264", "-crf", "18", str(mv)])
            a1.unlink(missing_ok=True); a2.unlink(missing_ok=True)
        else:
            moving(pic, d, mv, DEPTH[motion], seed)
        ins = ["-i", str(mv)]
        fl = ["[0]setpts=PTS-STARTPTS[p]"]
    k = 1
    if text:
        cap = pic.with_name(pic.stem + "-sub.png")
        subtitle(cap, text)
        ins += ["-loop", "1", "-framerate", str(FPS), "-t", f"{d:.3f}", "-i", str(cap)]
        fl.append("[p][1]overlay,format=yuv420p[v]"); k = 2
    else:
        fl.append("[p]format=yuv420p[v]")
    if voice:
        ins += ["-i", str(voice)]
        fl.append(f"[{k}]aresample=48000,adelay={int(LEAD * 1000)}:all=1,loudnorm=I=-16:TP=-1.5,"
                  f"aformat=channel_layouts=stereo,apad[a]")
    else:
        fl.append("anullsrc=r=48000:cl=stereo[a]")
    run_ff([*ins, "-filter_complex", ";".join(fl), "-map", "[v]", "-map", "[a]", "-t", f"{d:.3f}",
            "-c:v", "libx264", "-crf", "20", "-preset", "medium", "-pix_fmt", "yuv420p",
            "-c:a", "aac", "-b:a", "160k", str(out)])


def line_anim(p: Path, heroes: Path, out: Path) -> str:
    """Анимация «Линия» — соседний anim.py (питон запущен с -I: папки скрипта в путях нет)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("studio_anim", Path(__file__).with_name("anim.py"))
    mod = importlib.util.module_from_spec(spec); spec.loader.exec_module(mod)
    return mod.render(sys.modules[__name__], p, heroes, out)


def main(argv: list[str]) -> int:
    try:
        if len(argv) == 2 and argv[0] == "hero":
            print(hero(Path(argv[1])))
        elif len(argv) == 3 and argv[0] == "pictures":
            p = Path(argv[1])
            try:
                print(pictures(p, Path(argv[2])))
            except Exception as e:
                prev = json.loads((p / "status.json").read_text(encoding="utf-8")) if (p / "status.json").exists() else {}
                Status(p / "status.json", 0).write("failed", str(e), files=prev.get("files", []))
                raise
        elif len(argv) == 3 and argv[0] == "probes":
            p = Path(argv[1])
            try:
                print(probes(p, Path(argv[2])))
            except Exception as e:
                prev = json.loads((p / "status.json").read_text(encoding="utf-8")) if (p / "status.json").exists() else {}
                Status(p / "status.json", 0).write("failed", str(e), files=prev.get("files", []))
                raise
        elif len(argv) == 4 and argv[0] in ("render", "anim"):
            p = Path(argv[1])
            try:
                make = render if argv[0] == "render" else line_anim
                print(make(p, Path(argv[2]), Path(argv[3])))
            except Exception as e:
                Status(p / "status.json", 0).write("failed", str(e))
                raise
        else:
            print(__doc__, file=sys.stderr); return 2
        return 0
    except Exception as e:  # одна строка для Hermes, без трассы
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
