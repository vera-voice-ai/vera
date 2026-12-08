"""GigaAM v4 streaming → ONNX for Vera's ears (ears.lock.json → stream). Run by scripts/build-ears-stream.sh.

Out (one folder, Vera reads `stream.json` first):
  <prefix>_stream_frontend.onnx, <prefix>_stream_step.int8.onnx  — the official streaming encoder (frontend + step,
      their caches described in `<prefix>.streaming.json`), the step's MatMuls quantized to int8
  <prefix>_e2e_decoder.onnx, <prefix>_e2e_joint.onnx             — the head with punctuation (RNN-T)
  mel.onnx      — the model's own feature extractor (log-mel, torchaudio) as a graph: Vera's features match bit for bit
  tokens.json   — the e2e head's SentencePiece pieces by id, the blank id
  stream.json   — what Vera needs: files, chunk, caches, head sizes
  golden.json   — the official ONNX streamer on the model's sample, 100 ms packets: each packet's new text, the final

Usage: export.py <ears.lock.json> <download dir> <sample.wav> <out dir>"""
import json
import shutil
import sys
from pathlib import Path

import numpy as np
import soundfile as sf
import torch

lock_path, download, sample, out = sys.argv[1:5]
lock = json.load(open(lock_path))["stream"]
out = Path(out)
raw = out / "raw"

import gigaam  # noqa: E402  (installed by the build script at the pinned commit)
from gigaam.onnx_utils import OnnxGigaAMStreaming, load_onnx  # noqa: E402

stream = gigaam.load_model(lock["model"], fp16_encoder=False, device="cpu", download_root=download,
                           streaming=True, future_context_ms=lock["future_context_ms"])
model = stream.model
prefix = stream.to_onnx(str(raw))
manifest = json.loads((raw / f"{prefix}.streaming.json").read_text())
cfg_name = f"{prefix}.yaml"
print("→ выгружено:", ", ".join(sorted(p.name for p in raw.iterdir())))

# The golden run first, on the float graphs as exported: the reference for both the int8 step and Vera's Swift.
audio, rate = sf.read(sample, dtype="float32")
assert rate == 16000 and audio.ndim == 1, (rate, audio.shape)
sessions, cfg = load_onnx(str(raw), prefix)
runner = OnnxGigaAMStreaming(cfg, sessions)
packets = []
for i in range(0, len(audio), 1600):
    part = runner.transcribe_partial(torch.from_numpy(audio[i:i + 1600]))
    packets.append(part["e2e"].text)
tail = runner.flush()["e2e"].text
packets.append(tail)
golden = {"sample": Path(sample).name, "packet_samples": 1600, "packets": packets, "text": "".join(packets)}
print("→ эталон:", golden["text"])

# Keep what the Mac streams with: frontend, step, the e2e head; drop the whole-utterance graphs and the raw head.
heads = list(manifest.get("packet_heads") or cfg.heads.keys())
assert "e2e" in cfg.heads, list(cfg.heads)
e2e = cfg.heads["e2e"]
keep = {manifest["frontend"]["file"], manifest["step"]["file"],
        f"{prefix}_e2e_decoder.onnx", f"{prefix}_e2e_joint.onnx", f"{prefix}.streaming.json", cfg_name}
for name in keep:
    src = raw / name
    assert src.exists(), f"нет {name}"
    data = sorted(raw.glob(name + "*"))           # a graph may keep its weights in a side file
    for f in data:
        shutil.copy2(f, out / f.name)

# The step holds nearly all the weights: its MatMuls to int8 (dynamic quantization), as the offline encoder is.
from onnxruntime.quantization import QuantType, quantize_dynamic  # noqa: E402

step = manifest["step"]["file"]
step_q = step.replace(".onnx", ".int8.onnx")
quantize_dynamic(str(raw / step), str(out / step_q), weight_type=QuantType.QInt8, op_types_to_quantize=["MatMul"])
(out / step).unlink(missing_ok=True)
for f in out.glob(step + ".data"):
    f.unlink()

# The same official streamer on the int8 step: the reference for Vera's Swift (it runs the int8 graph). How far
# int8 moves the text from the float run is printed, not hidden.
shutil.copy2(out / step_q, raw / step)
for f in raw.glob(step + ".data"):
    f.unlink()
sessions, cfg = load_onnx(str(raw), prefix)
runner = OnnxGigaAMStreaming(cfg, sessions)
packets_q = []
for i in range(0, len(audio), 1600):
    packets_q.append(runner.transcribe_partial(torch.from_numpy(audio[i:i + 1600]))["e2e"].text)
packets_q.append(runner.flush()["e2e"].text)
golden.update(float_text=golden["text"], packets=packets_q, text="".join(packets_q))
print("→ эталон int8:", golden["text"])
print("→ int8 против float:", "совпало" if golden["text"] == golden["float_text"] else "расходится")

# The feature extractor as a graph: waveform [1, n] → log-mel [1, 64, frames] (center=False, as streaming needs).
class Mel(torch.nn.Module):
    """The same log-mel as the model's torchaudio extractor, written without complex numbers (the ONNX exporter does
    not take torchaudio's complex STFT): window × DFT as a strided convolution, power, the extractor's own mel
    filters, clamp, log. Checked against the original below."""

    def __init__(self, pre):
        super().__init__()
        spec = pre.featurizer[0].spectrogram
        n_fft, hop = spec.n_fft, spec.hop_length
        assert spec.win_length == n_fft and not spec.center and spec.power == 2.0 and not spec.normalized
        window = spec.window.double()
        k = torch.arange(n_fft // 2 + 1, dtype=torch.float64)[:, None]
        n = torch.arange(n_fft, dtype=torch.float64)[None, :]
        angle = 2 * torch.pi * k * n / n_fft
        basis = torch.cat([torch.cos(angle) * window, -torch.sin(angle) * window])      # [2·bins, n_fft]
        self.register_buffer("basis", basis.float()[:, None, :])
        self.register_buffer("fb", pre.featurizer[0].mel_scale.fb.float())               # [bins, mels]
        self.hop, self.bins = hop, n_fft // 2 + 1

    def forward(self, wave):                                                           # [1, samples]
        x = torch.nn.functional.conv1d(wave[:, None, :], self.basis, stride=self.hop)  # [1, 2·bins, frames]
        re, im = x[:, : self.bins], x[:, self.bins:]
        power = re * re + im * im                                                      # [1, bins, frames]
        mel = torch.matmul(power.transpose(1, 2), self.fb).transpose(1, 2)            # [1, mels, frames]
        return torch.log(mel.clamp(1e-9, 1e9))


mel = Mel(model.preprocessor).eval()
example = torch.from_numpy(audio[:16000])[None]
torch.onnx.export(mel, (example,), str(out / "mel.onnx"), input_names=["wave"], output_names=["mel"],
                  dynamic_axes={"wave": {1: "samples"}, "mel": {2: "frames"}}, opset_version=18, dynamo=False)
import onnxruntime as ort  # noqa: E402

got = ort.InferenceSession(str(out / "mel.onnx")).run(None, {"wave": example.numpy()})[0]
want = model.preprocessor.featurizer(example).detach().numpy()   # the original torchaudio extractor
diff = float(np.abs(got - want).max())
print(f"→ mel: расхождение с torch {diff:.2e}")
assert diff < 1e-3, diff

# Tokens of the e2e head, by id; blank is the vocabulary's size.
tok = model.decodings["e2e"].tokenizer
pieces = [tok.id_to_str(i) for i in range(len(tok))]
json.dump({"pieces": pieces, "blank": len(pieces)}, open(out / "tokens.json", "w"), ensure_ascii=False)

spec = {
    "model": lock["model"], "gigaam_commit": lock["gigaam"]["commit"],
    "future_context_ms": lock["future_context_ms"],
    "sample_rate": int(cfg.preprocessor.sample_rate),
    "n_fft": int(stream._nfft), "hop": int(stream._hop),
    "features": int(cfg.preprocessor.features),
    "chunk_frames": int(manifest["future_context_ms"] / manifest["frame_shift_ms"]),
    "subsampling_factor": manifest["subsampling_factor"], "frame_shift_ms": manifest["frame_shift_ms"],
    "encoder_dim": manifest["encoder_dim"],
    "frontend": manifest["frontend"], "step": {**manifest["step"], "file": step_q}, "states": manifest["states"],
    "decoder": f"{prefix}_e2e_decoder.onnx", "joint": f"{prefix}_e2e_joint.onnx",
    "pred_rnn_layers": int(e2e.decoder.pred_rnn_layers), "pred_hidden": int(e2e.decoder.pred_hidden),
    "max_symbols": int(model.decodings["e2e"].max_symbols), "blank": len(pieces),
    "heads_exported": heads,
}
# Every graph's input and output names, in order: Vera feeds them by name, nothing is guessed.
spec["io"] = {}
for name in (spec["frontend"]["file"], spec["step"]["file"], spec["decoder"], spec["joint"], "mel.onnx"):
    s = ort.InferenceSession(str(out / name))
    spec["io"][name] = {"inputs": [i.name for i in s.get_inputs()], "outputs": [o.name for o in s.get_outputs()],
                        "input_shapes": [list(map(str, i.shape)) for i in s.get_inputs()],
                        "output_shapes": [list(map(str, o.shape)) for o in s.get_outputs()]}
json.dump(spec, open(out / "stream.json", "w"), indent=2, ensure_ascii=False)
json.dump(golden, open(out / "golden.json", "w"), indent=2, ensure_ascii=False)
shutil.rmtree(raw)
print("→ готово:", ", ".join(sorted(p.name for p in out.iterdir())))
