"""Silero v5_6 (ru) for Vera's phone: four ONNX networks and the text side's data, checked against the original.

    export.py <v5_6_ru.pt> <out> [<golden-text.txt> <golden.json>]

out/silero-duration.onnx, silero-pitch.onnx   predictors: symbols, sentence types, focus -> log durations / pitch
out/silero-encoder.onnx, silero-decoder.onnx  symbols with pitch -> rows; rows repeated -> 48 kHz audio
out/silero-homo.onnx                          the homograph BERT                    (networks: silero_eager.py, opset 18)
out/silero-text.json   symbols, speakers, accentor (MLP, exceptions), homographs (dict with variants pre-sorted as Python
                       sorts them, phrase patterns, BERT vocab and special ids), prosody (sentence types, the
                       classifier's word lists and tag pattern, focus intensity, whether pitch hears the emphasis)
out/silero-ngrams.txt  accentor n-grams, one per line (line = row); out/silero-ngrams.bin  their int8 table [rows, 16]
out/reference.json, reference-<n>.f32   a few texts and the original's audio for them (the Swift test speaks them too)
golden.json            text -> prepared -> after homographs -> accented -> ids, and what the original feeds its
                       networks: sentence types, focus, the predictor calls made outside the model (Swift tests)

The check runs the original apply_tts twice: as is, and with its TorchScript model replaced by the ONNX networks
(`OnnxModel`) — the package's own text, marks and sentence windows drive both. Fails if the audio differs by more than
1e-3 on the check texts.
"""
import json, os, re, sys, warnings

import numpy as np
import onnx
import onnxruntime as ort
import torch

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from silero_eager import Decoder, Duration, Encoder, Homo, Pitch, durations  # noqa: E402

warnings.filterwarnings("ignore")
torch.set_grad_enabled(False)
model_path, out = sys.argv[1], sys.argv[2]
os.makedirs(out, exist_ok=True)
imp = torch.package.PackageImporter(model_path)
model = imp.load_pickle("tts_models", "model")
pkg = imp.import_module("tts_package.multi_acc_v3_package")
p = model.packages[0]
tts = p.models[0]
OPSET = 18
SPEAKER = "baya"
assert not p.phons and not p.ext_alph and p.sos_token and p.eos_token

# ---- networks ----

def save(net, args, name, inputs, outputs, dyn):
    path = f"{out}/{name}"
    prog = torch.onnx.export(net, args, dynamo=True, opset_version=OPSET, input_names=inputs, output_names=outputs,
                             dynamic_shapes=dyn, verbose=False)
    prog.optimize()
    prog.save(path, external_data=False)
    mp = onnx.load(path)
    print(f"  {name}: {os.path.getsize(path) / 1e6:.0f} МБ, ir {mp.ir_version}, opset {mp.opset_import[0].version}")

T, F_ = torch.export.Dim("T", min=4, max=4000), torch.export.Dim("F", min=8, max=60000)
N, L = torch.export.Dim("N", min=1, max=64), torch.export.Dim("L", min=4, max=2048)
seq50, spk = torch.randint(3, 46, (1, 50)), torch.tensor([1])
types50, focus50 = torch.randint(0, 6, (1, 50)), torch.randint(0, 4, (1, 50))
# The homograph BERT reads the original quantized word table, so it is taken before apply_tts dequantizes it.
homo_net = Homo(p.accentor.homosolver.model).eval()
for net, name, outname in ((Duration(tts), "silero-duration.onnx", "log_dur"), (Pitch(tts), "silero-pitch.onnx", "pitch")):
    save(net.eval(), (seq50, spk, types50, focus50), name, ["seq", "speaker", "types", "focus"], [outname],
         ({1: T}, None, {1: T}, {1: T}))
save(Encoder(tts).eval(), (seq50, spk, torch.randn(1, 50)), "silero-encoder.onnx", ["seq", "speaker", "pitch"], ["cond"],
     ({1: T}, None, {1: T}))
save(Decoder(tts).eval(), (torch.randn(1, 301, 128),), "silero-decoder.onnx", ["frames"], ["audio"], ({1: F_},))
save(homo_net, (torch.randint(5, 1000, (3, 40)), torch.tensor([3, 5, 7]), torch.tensor([6, 9, 9])),
     "silero-homo.onnx", ["input_ids", "start", "end"], ["logit"], ({0: N, 1: L}, {0: N}, {0: N}))

# ---- text side ----

acc, homo = p.accentor.accentor, p.accentor.homosolver
am, tok = acc.model, homo.tokenizer
# The accentor table ships as integers, dequantized at load (AccentorNgram._loadmodel: scale * (q - zero_point)).
# Recover them and prove the Swift side's float32 formula gives back exactly the table the model uses.
loaded = am.embedding.weight.detach()
q = torch.round(loaded / am.scale + am.zero_point)
assert q.min() >= -128 and q.max() <= 127, "accentor table is not int8"
assert torch.equal(am.scale * (q - am.zero_point), loaded), "dequantization does not round-trip"
ngrams = sorted(am.embedding.ngram_dict.items(), key=lambda kv: kv[1])
assert [i for _, i in ngrams] == list(range(len(ngrams))) == list(range(q.shape[0]))
assert all("\n" not in g and g == g.strip() and g for g, _ in ngrams)
with open(f"{out}/silero-ngrams.txt", "w", encoding="utf-8") as f:
    f.write("\n".join(g for g, _ in ngrams) + "\n")
q.to(torch.int8).numpy().tofile(f"{out}/silero-ngrams.bin")


def mlp(seq):
    mods = list(seq._modules.values())
    layers = [m for m in mods if m.original_name == "Linear"]
    assert [m.original_name for m in mods] == ["Linear", "ReLU"] * (len(layers) - 1) + ["Linear"]
    return [{"w": l.weight.detach().flatten().tolist(), "b": l.bias.detach().tolist(),
             "out": l.weight.shape[0], "in": l.weight.shape[1]} for l in layers]


def phrase_patterns():
    """The homograph phrase dict (HomoSolver._load_phrases_dict) as the compiled pattern with plain groups in place of
    the named ones, and the variant each group stands for (decapitalize_stress of its name), in group order."""
    dec = imp.import_module("models.homosolver").decapitalize_stress
    res = {}
    for word, pat in homo.compiled_phrases.items():
        assert pat.flags & re.IGNORECASE
        plain = re.sub(r"\(\?P<[^>]+>", "(", pat.pattern)
        groups = sorted(pat.groupindex.items(), key=lambda kv: kv[1])
        assert [i for _, i in groups] == list(range(1, len(groups) + 1)) == list(range(1, re.compile(plain).groups + 1))
        res[word] = {"pattern": plain, "variants": [dec(name) for name, _ in groups]}
    return res


assert not homo.compiled_user_phrases and not homo.compiled_user_patterns
pitch_types = tts.pitch_predictor.pitch_pred.type_embedding.weight.shape[0]
vocab = sorted(tok.vocab.items(), key=lambda kv: kv[1])
assert [i for _, i in vocab] == list(range(len(vocab)))
data = {
    "about": "Silero TTS v5_6_ru text side for Vera's phone (scripts/build-mouth-ios.sh)",
    "speakers": p.speaker_to_ids[0], "symbols": p.symbols, "symbol_to_id": p.symbol_to_id,
    "sos": p.sos_token, "eos": p.eos_token,
    "accentor": {"scale": float(am.scale), "zero_point": float(am.zero_point), "dim": int(q.shape[1]),
                 "stress": mlp(am.stress_clf), "yo": mlp(am.yo_clf),
                 "exceptions": {k: list(v) for k, v in acc.exceptions.items()}},
    "homo": {"dict": {k: sorted(v) for k, v in homo.homodict.items()}, "phrases": phrase_patterns(),
             "window": homo.window_size, "vocab": [t for t, _ in vocab],
             "cls": tok.cls_token_id, "sep": tok.sep_token_id, "unk": tok.unk_token_id, "pad": tok.pad_token_id,
             "start": tok.homo_start_id, "end": tok.homo_end_id, "never_split": sorted(tok.never_split),
             "max_chars": tok.wordpiece_tokenizer.max_input_chars_per_word},
    "prosody": {"types": pkg.TYPE2ID, "wh_forms": sorted(pkg.WH_FORMS), "leading_fillers": sorted(pkg.LEADING_FILLERS),
                "tag": pkg.TAG_RE.pattern, "quote_open": sorted(pkg.QUOTE_OPEN), "quote_close": sorted(pkg.QUOTE_CLOSE),
                "focus_skip": "".join(sorted(pkg.FOCUS_SKIP_CHARS)), "intensity": 3,
                "emph_pitch": bool(p.emph_pitch and pitch_types >= 2 * len(pkg.TYPE2ID))},
}
with open(f"{out}/silero-text.json", "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
print(f"  текст: {len(ngrams)} n-грамм, {len(acc.exceptions)} исключений, {len(homo.homodict)} омографов, "
      f"{len(homo.compiled_phrases)} с фразами, {len(vocab)} токенов")

# ---- check: the original's apply_tts on its model and on the ONNX networks ----

sess = {n: ort.InferenceSession(f"{out}/silero-{n}.onnx") for n in ("duration", "pitch", "encoder", "decoder", "homo")}
i64 = lambda t: t.cpu().numpy().astype(np.int64)


class OnnxPredictor:
    """dur_predictor / pitch_predictor of the TorchScript model, called by apply_tts's sentence windows."""
    def __init__(self, name, orig):
        self.name, self.orig = name, orig

    def __getattr__(self, attr):  # apply_tts reads pitch_pred.type_embedding to count the pitch types
        return getattr(self.orig, attr)

    def __call__(self, seq, speaker, mask, type_ids=None, focus_mask=None):
        assert not mask.any()
        (y,) = sess[self.name].run(None, {"seq": i64(seq), "speaker": i64(speaker), "types": i64(type_ids),
                                          "focus": i64(focus_mask)})
        return torch.from_numpy(y) if self.name == "duration" else torch.from_numpy(y).unsqueeze(1)


class OnnxModel:
    """MultiTTSModel.forward for plain text (no SSML breaks, rate and pitch 1) on the ONNX networks."""
    def __init__(self, orig):
        self.dur_predictor = OnnxPredictor("duration", orig.dur_predictor)
        self.pitch_predictor = OnnxPredictor("pitch", orig.pitch_predictor)

    def __call__(self, sequence, speaker_ids, sr, symb_durs, durs_rate, pitch_coefs, device, type_ids, focus_mask,
                 gt_durs=None, gt_pitch=None):
        assert sr == 48000 and not symb_durs and bool((durs_rate == 1).all()) and bool((pitch_coefs == 1).all())
        seq, spk = i64(sequence), i64(speaker_ids)
        mask = torch.zeros(1, seq.shape[1], dtype=torch.bool)
        raw = torch.exp(self.dur_predictor(sequence, speaker_ids, mask, type_ids, focus_mask)) - 1 if gt_durs is None else gt_durs
        d = durations(raw.clone(), emph=int(type_ids[0, 0]) >= 6).numpy().astype(np.int64)
        if gt_pitch is None:
            pitch = self.pitch_predictor(sequence, speaker_ids, mask, type_ids, focus_mask)[:, 0]
            pitch = torch.where(pitch.abs() < 0.001, torch.zeros_like(pitch), pitch)  # update_pitch_coef at coef 1
        else:
            pitch = gt_pitch[:, 0]
        (cond,) = sess["encoder"].run(None, {"seq": seq, "speaker": spk, "pitch": pitch.numpy().astype(np.float32)})
        (audio,) = sess["decoder"].run(None, {"frames": np.repeat(cond[0], d[0], axis=0)[None].astype(np.float32)})
        return torch.from_numpy(audio), None


def speak(text):
    return model.apply_tts(text=text, speaker=SPEAKER, sample_rate=48000, put_accent=True, put_yo=True,
                           put_stress_homo=True, put_yo_homo=True).numpy()


def on(stand_in, text):
    p.models[0] = stand_in
    try:
        return speak(text)
    finally:
        p.models[0] = tts


checks = ["Привет! Я Вера, твоя подруга. Сегодня в Казани тридцать градусов, и всё хорошо.",
          "Да.", "Ну что, поехали в магазин за хлебом?", "Мой замок на двери, а не замок короля.",
          "Я **завтра** уезжаю.", "Ты *отправил* письмо?",
          "Хорошо, записала. Я **точно** напомню в понедельник!", "**Сегодня** я свободна. Ты *видел* его?"]
refs = []
for i, text in enumerate(checks):
    ref = speak(text)
    audio = on(OnnxModel(tts), text)
    diff = float(np.abs(ref - audio).max()) if ref.shape == audio.shape else float("inf")
    print(f"  проверка {i + 1}: {len(ref) / 48000:.1f} с, расхождение {diff:.6f}")
    assert diff < 1e-3, f"ONNX differs from the original on: {text}"
    if i in (2, 4, 7):
        name = f"reference-{len(refs)}.f32"
        ref.astype("<f4").tofile(f"{out}/{name}")
        refs.append({"text": text, "audio": name})
with open(f"{out}/reference.json", "w", encoding="utf-8") as f:
    json.dump(refs, f, ensure_ascii=False, indent=1)
plain, marked = speak("Я завтра уезжаю."), speak("Я **завтра** уезжаю.")
print(f"  эмфаза: {len(plain) / 48000:.2f} с без неё, {len(marked) / 48000:.2f} с с ней")
assert len(plain) != len(marked) or np.abs(plain - marked).max() > 0.01, "emphasis changed nothing"
# the homograph BERT on a real batch (padding attended, as in the original)
sent = "мой замок на двери, а не замок короля. все пришли, но белки ели белки."
rows, st, en = [], [], []
for _, _, _, word_lower, raw, _ in homo._find_and_tag_homos(sent):
    if raw is None or word_lower not in homo.homodict:
        continue
    t = torch.tensor(tok(raw)); rows.append(t)
    st.append(int(torch.where(t == tok.homo_start_id)[0][0])); en.append(int(torch.where(t == tok.homo_end_id)[0][0]))
batch = torch.nn.utils.rnn.pad_sequence(rows, batch_first=True, padding_value=tok.pad_token_id)
ref_logits = homo.model(batch, torch.tensor(st), torch.tensor(en)).flatten().numpy()
(logits,) = sess["homo"].run(None, {"input_ids": batch.numpy(), "start": np.array(st), "end": np.array(en)})
assert np.abs(ref_logits - logits).max() < 1e-3, "homograph BERT differs from the original"
print(f"  омографы: {len(rows)} строк, расхождение {np.abs(ref_logits - logits).max():.6f}")

# ---- golden cases for the Swift tests ----


class Recorder:
    """The original model with its inputs written down: the predictor calls apply_tts makes itself (sentence windows,
    pitch without the emphasis types) and what the model call gets."""
    def __init__(self, orig):
        self.orig, self.calls, self.final = orig, [], None
        self.dur_predictor = self.Pred("duration", orig.dur_predictor, self.calls)
        self.pitch_predictor = self.Pred("pitch", orig.pitch_predictor, self.calls)

    class Pred:
        def __init__(self, name, orig, calls):
            self.name, self.orig, self.calls = name, orig, calls

        def __getattr__(self, attr):
            return getattr(self.orig, attr)

        def __call__(self, seq, speaker, mask, type_ids=None, focus_mask=None):
            self.calls.append({"net": self.name, "seq": seq[0].tolist(), "types": type_ids[0].tolist(),
                               "focus": focus_mask[0].tolist()})
            return self.orig(seq, speaker, mask, type_ids=type_ids, focus_mask=focus_mask)

    def __call__(self, **kw):
        self.final = kw
        return self.orig(**kw)


if len(sys.argv) > 4:
    cases = []
    for text in open(sys.argv[3], encoding="utf-8").read().splitlines():
        if not text.strip():
            continue
        sentence, _, _ = p.prepare_text_input(text, None)
        seq, *_ = p.merge_batch_model([sentence], [None], [1.0], [1.0])
        rec = Recorder(tts)
        on(rec, text)
        f = rec.final
        assert torch.equal(f["sequence"], seq), text
        cases.append({"text": text, "prepared": sentence, "homo": homo(sentence), "accented": p.accentor(sentence),
                      "ids": seq[0].tolist(), "types": f["type_ids"][0].tolist(), "focus": f["focus_mask"][0].tolist(),
                      "durations_given": f.get("gt_durs") is not None, "pitch_given": f.get("gt_pitch") is not None,
                      "calls": rec.calls})
    with open(sys.argv[4], "w", encoding="utf-8") as f:
        json.dump(cases, f, ensure_ascii=False, indent=1); f.write("\n")
    print(f"  эталон: {len(cases)} фраз → {sys.argv[4]}")
