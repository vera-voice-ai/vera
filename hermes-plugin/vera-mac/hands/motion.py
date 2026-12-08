"""Движение кадра для проб студии: камера сквозь сцену по карте глубины (Depth Anything V2 Small). Механика без смысла:
картинка → немой ролик 1080×1920, где ближнее движется быстрее дальнего (объём, «2.5D»).

  motion.py <картинка.png> <секунды> <выход.mp4> [--move push|pull|drift] [--seed N]

Запускается питоном окружения venv студии (torch, transformers, opencv); ffmpeg — STUDIO_FFMPEG, модель —
STUDIO_HOME/models/depth-anything-v2-small. Глубина кэшируется рядом с картинкой (<имя>-depth.png).
"""
from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

OW, OH, FPS = 1080, 1920, 30
MARGIN = 1.18          # запас картинки вокруг кадра: камера ходит, края не видны


def depth_map(pic: Path):
    import cv2
    import numpy as np
    cached = pic.with_name(pic.stem + "-depth.png")
    if cached.exists() and cached.stat().st_mtime >= pic.stat().st_mtime:
        return cv2.imread(str(cached), cv2.IMREAD_GRAYSCALE).astype(np.float32) / 255.0
    import torch
    from PIL import Image
    from transformers import pipeline
    model = Path(os.environ.get("STUDIO_HOME", "")) / "models" / "depth-anything-v2-small"
    device = "mps" if torch.backends.mps.is_available() else "cpu"
    pipe = pipeline("depth-estimation", model=str(model), device=device)
    d = np.array(pipe(Image.open(pic).convert("RGB"))["depth"], dtype=np.float32)
    d = (d - d.min()) / max(1e-6, d.max() - d.min())          # 1 — ближе всего
    d = cv2.GaussianBlur(d, (0, 0), 3)                          # мягкие края — меньше разрывов на границах
    cv2.imwrite(str(cached), (d * 255).astype(np.uint8))
    return d


def ease(t: float) -> float:
    return t * t * (3 - 2 * t)


def render(pic: Path, seconds: float, out: Path, move: str = "push", seed: int = 7) -> None:
    import cv2
    import numpy as np
    img = cv2.imread(str(pic), cv2.IMREAD_COLOR)
    bw, bh = round(OW * MARGIN), round(OH * MARGIN)
    # Картинку — под кадр с запасом (cover), глубину — так же.
    s = max(bw / img.shape[1], bh / img.shape[0])
    size = (round(img.shape[1] * s), round(img.shape[0] * s))
    base = cv2.resize(img, size, interpolation=cv2.INTER_LANCZOS4)
    dep = cv2.resize(depth_map(pic), size, interpolation=cv2.INTER_LINEAR)
    x0, y0 = (size[0] - bw) // 2, (size[1] - bh) // 2
    base, dep = base[y0:y0 + bh, x0:x0 + bw], dep[y0:y0 + bh, x0:x0 + bw]
    cx, cy = bw / 2, bh / 2
    u, v = np.meshgrid(np.arange(OW, dtype=np.float32) - OW / 2, np.arange(OH, dtype=np.float32) - OH / 2)
    side = 1 if seed % 2 else -1
    frames = max(2, round(seconds * FPS))
    ff = os.environ.get("STUDIO_FFMPEG", "ffmpeg")
    p = subprocess.Popen([ff, "-v", "error", "-y", "-f", "rawvideo", "-pix_fmt", "bgr24", "-s", f"{OW}x{OH}",
                          "-r", str(FPS), "-i", "-", "-c:v", "libx264", "-crf", "18", "-preset", "medium",
                          "-pix_fmt", "yuv420p", str(out)], stdin=subprocess.PIPE)
    try:
        for i in range(frames):
            t = ease(i / (frames - 1))
            if move == "pull":
                t = 1 - t
            # Наезд: ближнее растёт быстрее дальнего; дрейф: ближнее уходит вбок сильнее дальнего.
            push = 0.0 if move == "drift" else 0.09 * t
            slide = side * (0.045 if move == "drift" else 0.018) * (t - 0.5) * OW
            lift = -0.012 * (t - 0.5) * OH
            # Глубину берём в точке, куда смотрела бы камера без объёма (обратное отображение, приближение).
            sx = cx + u / (1 + push * 0.4)
            sy = cy + v / (1 + push * 0.4)
            d = cv2.remap(dep, sx, sy, cv2.INTER_LINEAR, borderMode=cv2.BORDER_REFLECT)
            z = 1 + push * (0.4 + 0.9 * d)
            mx = cx + u / z - slide * d
            my = cy + v / z - lift * d
            frame = cv2.remap(base, mx, my, cv2.INTER_CUBIC, borderMode=cv2.BORDER_REFLECT)
            p.stdin.write(frame.tobytes())
    finally:
        p.stdin.close()
        if p.wait() != 0 or not out.exists():
            raise RuntimeError("ffmpeg не собрал движение")


def main(argv: list[str]) -> int:
    try:
        args, move, seed = [], "push", 7
        it = iter(argv)
        for a in it:
            if a == "--move":
                move = next(it)
            elif a == "--seed":
                seed = int(next(it))
            else:
                args.append(a)
        if len(args) != 3 or move not in ("push", "pull", "drift"):
            print(__doc__, file=sys.stderr); return 2
        render(Path(args[0]), float(args[1]), Path(args[2]), move, seed)
        return 0
    except Exception as e:  # одна строка, без трассы
        print(f"{type(e).__name__}: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
