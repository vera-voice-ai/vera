"""A voice message → text with GigaAM, where Vera's core runs without the Mac app (docs/core-on-server.md).

The same mechanics as `Vera --transcribe` on the Mac (app/Sources/VeraEars/VoiceNote.swift): the recording is cut into
phrases by Silero VAD (0.5 s of silence ends one, 0.6 s kept before each — Listener.prerollSamples, at most 20 s), every phrase is decoded whole
by GigaAM v4 (RNN-T with punctuation), the phrases are joined. Models and sherpa-onnx are the versions in ears.lock.json; the audio is decoded by
ffmpeg to 16 kHz mono. Run with the ears' own Python: `python transcribe.py <file>` → the text on stdout.

Environment: VERA_EARS_MODELS — the folder with `gigaam/encoder.int8.onnx`, `decoder.onnx`,
`joiner.onnx`, `tokens.txt`, `vad/silero_vad.onnx`;
VERA_FFMPEG — ffmpeg (default: the one on PATH).
"""
from __future__ import annotations

import os
import subprocess
import sys

RATE = 16_000
WINDOW = 512
PREROLL = RATE * 6 // 10
MAX_PHRASE = 20 * RATE


def read_audio(path: str, ffmpeg: str) -> "list[float]":
    import numpy as np
    raw = subprocess.run([ffmpeg, "-v", "error", "-nostdin", "-i", path, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"],
                         capture_output=True, check=True, timeout=120).stdout
    return np.frombuffer(raw, dtype=np.float32)


def phrases(samples, vad) -> list:
    """The pieces with voice in them — the same loop as VoiceNote.phrases."""
    import numpy as np
    audio = np.concatenate([samples, np.zeros(RATE, dtype=np.float32)])
    out, phrase, preroll, in_phrase = [], [], np.zeros(0, dtype=np.float32), False
    for i in range(0, len(audio) - WINDOW + 1, WINDOW):
        win = audio[i:i + WINDOW]
        vad.accept_waveform(win)
        ended = False
        while not vad.empty():
            vad.pop()
            ended = True
        speaking = vad.is_speech_detected()
        if in_phrase:
            phrase.append(win)
            if ended or not speaking or sum(len(p) for p in phrase) >= MAX_PHRASE:
                out.append(np.concatenate(phrase)); phrase, in_phrase = [], False
        else:
            preroll = np.concatenate([preroll, win])[-PREROLL:]
            if speaking:
                in_phrase, phrase, preroll = True, [preroll], np.zeros(0, dtype=np.float32)
    if in_phrase and phrase:
        out.append(np.concatenate(phrase))
    return out


def transcribe(path: str, models: str, ffmpeg: str = "ffmpeg") -> str:
    import sherpa_onnx
    config = sherpa_onnx.VadModelConfig()
    config.silero_vad.model = os.path.join(models, "vad", "silero_vad.onnx")
    config.silero_vad.threshold = 0.5
    config.silero_vad.min_silence_duration = 0.5
    config.silero_vad.min_speech_duration = 0.25
    config.silero_vad.max_speech_duration = 30
    config.silero_vad.window_size = WINDOW
    config.sample_rate = RATE
    vad = sherpa_onnx.VoiceActivityDetector(config, buffer_size_in_seconds=60)
    g = os.path.join(models, "gigaam")
    giga = sherpa_onnx.OfflineRecognizer.from_transducer(
        encoder=os.path.join(g, "encoder.int8.onnx"), decoder=os.path.join(g, "decoder.onnx"),
        joiner=os.path.join(g, "joiner.onnx"), tokens=os.path.join(g, "tokens.txt"),
        model_type="nemo_transducer", num_threads=2, sample_rate=RATE)
    texts = []
    for piece in phrases(read_audio(path, ffmpeg), vad):
        stream = giga.create_stream()
        stream.accept_waveform(RATE, piece)
        giga.decode_stream(stream)
        text = stream.result.text.strip()
        if text:
            texts.append(text)
    return " ".join(texts)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit("usage: transcribe.py <file>")
    models = os.environ.get("VERA_EARS_MODELS", "")
    if not models:
        sys.exit("VERA_EARS_MODELS is not set")
    try:
        print(transcribe(sys.argv[1], models, os.environ.get("VERA_FFMPEG", "ffmpeg")))
    except subprocess.CalledProcessError:
        sys.exit("ffmpeg не прочитал файл")
    except Exception as exc:  # noqa: BLE001 — one line for Hermes, never the audio
        sys.exit(f"{type(exc).__name__}: {exc}")
