"""Offline: the «Линия» animation — the project's check, the order of phrases and scenes, word times, and the tool's way to
the Mac. No voice, no frames. Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import os
import pathlib
import re
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, ROOT / path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


anim = load("anim_test", "hands/anim.py")
SKILL = (ROOT / "skills/anim/SKILL.md").read_text(encoding="utf-8")
SAMPLE = json.loads(re.search(r"```json\n(.*?)```", SKILL, re.S).group(1))


class AnimTest(unittest.TestCase):
    def test_skill_sample_is_valid_and_names_everything(self):
        self.assertEqual(anim.check(SAMPLE, {"infected": {}}), [])
        for word in (*anim.KINDS, *anim.SHAPES):
            self.assertIn(word, SKILL)
        lock = json.loads((ROOT.parents[1] / "studio.lock.json").read_text(encoding="utf-8"))
        for m in lock["music"]:
            self.assertIn(m["id"], SKILL)
            self.assertEqual(len(m["sha256"]), 64)

    def test_wrong_projects_are_explained(self):
        bad = {"scenes": [{"kind": "logo"}, {"kind": "draw", "line": "а", "paths": ["m1 1l2 2"]}, {"kind": "word", "line": "б"},
                          {"kind": "devices", "parts": ["одно"]}, {"kind": "fire"}], "music": "x"}
        text = "; ".join(anim.check(bad, {}))
        for part in ("сцена 1", "shape", "big", "parts", "kind", "music"):
            self.assertIn(part, text)

    def test_new_scenes(self):
        ok = {"scenes": [
            {"kind": "chat", "line": "Сначала был чат", "bubbles": ["Как?", "Вот так"], "copy": True},
            {"kind": "split", "line": "Агентов стало пять", "n": 5, "icons": ["", "mail"]},
            {"kind": "split", "line": "Собрал в одну", "n": 5, "mode": "merge"},
            {"kind": "world", "line": "Твой мир", "labels": ["почта", "музыка", "встречи"]},
            {"kind": "face", "line": "Так появилась я", "reveal": .3},
            {"kind": "wave", "line": "Пока"}, {"kind": "logo", "text": ["Vera"]}]}
        self.assertEqual(anim.check(ok), [])
        ph, blocks = anim.phrases(ok)
        self.assertEqual([b["kind"] for b in blocks], ["chat", "split", "split", "world", "face", "wave", "logo"])
        self.assertEqual((blocks[2]["mode"], blocks[3]["link"], blocks[4]["reveal"]), ("merge", True, .3))
        bad = {"scenes": [{"kind": "chat", "line": "а", "bubbles": []}, {"kind": "split", "line": "б", "n": 9, "mode": "x"},
                          {"kind": "world", "line": "в", "labels": ["одна"]}, {"kind": "face", "line": "г", "reveal": 2}]}
        text = "; ".join(anim.check(bad))
        for part in ("bubbles", "n —", "mode", "labels", "reveal"):
            self.assertIn(part, text)

    def test_timeline(self):
        ph, blocks = anim.phrases(SAMPLE)
        self.assertEqual([b["kind"] for b in blocks], ["word", "chat", "draw", "split", "devices", "face", "logo"])
        self.assertEqual(len(ph), 7)                                  # фраза устройств с break — две фразы
        J = anim.timeline(ph, blocks, [1.0] * len(ph), [[] for _ in ph])
        S = [b["S"] for b in J["scenes"]]
        self.assertEqual(S, sorted(S))
        self.assertEqual(len(J["st"]), len(J["lines"]))
        for line, words, (a, b) in zip(J["lines"], J["words"], J["st"]):
            self.assertEqual(len(words), len(line.replace("|", " ").split()))
            self.assertTrue(a - .01 <= words[0][0] and words[-1][1] <= b + .01)
        dev = J["scenes"][4]
        phone, laptop = dev["at"]                                     # laptop_first: ноутбук назван раньше телефона
        self.assertTrue(J["st"][4][0] <= laptop < phone <= J["st"][5][1])
        for b in J["scenes"]:                                        # после события на слове сцена держится, следующая фраза ждёт
            if "cue" in b and b["i1"] + 1 < len(ph):
                self.assertGreaterEqual(J["st"][b["i1"] + 1][0], J["words"][b["i0"]][b["cue"]][0] + 1.1)
        self.assertGreaterEqual(J["scenes"][6]["S"], J["scenes"][5]["S"] + 4.2)   # лицо держится перед логотипом
        self.assertEqual(J["scenes"][0]["cue"], 2)

    def test_cyber_fields(self):
        self.assertEqual(anim.check({"look": "cyber", "speed": 1.15, "lux": 1.3, "scenes": [{"kind": "wave", "line": "Привет"},
                                                                                           {"kind": "logo"}]}), [])
        bad = {"look": "neo", "speed": 2, "lux": 3, "scenes": [
            {"kind": "devices", "parts": ["а", "б", "в"], "break": 3, "says": ["а"]},
            {"kind": "chat", "line": "г", "bubbles": ["д"], "who": "GPT"},
            {"kind": "split", "line": "е", "colors": ["red"]},
            {"kind": "draw", "line": "ж", "shape": "cup", "lines": ["1", "2", "3", "4"], "cue": " "}]}
        text = "; ".join(anim.check(bad))
        for part in ("look", "speed", "lux", "break", "says", "who", "colors", "lines", "cue"):
            self.assertIn(part, text)
        ph, _ = anim.phrases({"speed": 1.25, "scenes": [{"kind": "wave", "line": "раз", "pause": 2.5}]})
        self.assertEqual(ph[0]["gap"], 2.0)                           # паузы сжимаются вместе с голосом

    def test_page_draws_only_line_and_cyber(self):
        js = (ROOT / "hands/line.js").read_text(encoding="utf-8")
        self.assertIn("TIME.look==='cyber'", js)
        for gone in ("'neo'", "'holo'", "pixel("):
            self.assertNotIn(gone, js)

    def test_words_follow_what_was_heard(self):
        same = anim.spread("Привет Вера", [("Привет", 0, .4), ("Вера.", .5, 1)], 10, 11)
        self.assertEqual(same, [[10, 10.4], [10.5, 11]])
        other = anim.spread("с ИИ", [("с", 0, .1), ("искусственным", .1, .9), ("интеллектом", .9, 1.6)], 0, 1.6)
        self.assertEqual(len(other), 2)

    def test_tool_sends_project_to_the_mac(self):
        with tempfile.TemporaryDirectory() as d:
            os.environ["VERA_DATA"] = d
            try:
                studio = load("studio_anim_test", "studio.py"); seen = {}
                studio._video().request = lambda action, extra: seen.update(action=action, **extra) or {"ok": True, "text": "начал"}
                self.assertTrue(json.loads(studio.handle({"action": "anim", "name": "о-себе", "project": SAMPLE}))["ok"])
                self.assertEqual((seen["action"], seen["payload"]), ("studio_anim", SAMPLE))
                self.assertFalse(json.loads(studio.handle({"action": "anim", "name": "о-себе", "project": {}}))["ok"])
            finally:
                os.environ.pop("VERA_DATA", None)


if __name__ == "__main__":
    unittest.main()
