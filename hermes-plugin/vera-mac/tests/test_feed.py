"""Offline: the owner's feed — probes from the Mac in chunks, listed and fetched by the phone, his answers read once by
Hermes; the tool checks probes before the Mac. Run: python3 -m unittest discover -s tests"""
import base64
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load(file, name):
    sys.modules.pop(name, None)
    spec = importlib.util.spec_from_file_location(name, ROOT / file)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class FeedTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        os.environ["VERA_DATA"] = self.tmp.name
        self.feed = load("feed.py", "vera_mac_feed_test")

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def send(self, batch, n, blob, t, **meta):
        half = len(blob) // 2
        for off, part, last in ((0, blob[:half], False), (half, blob[half:], True)):
            r = self.feed.put({"id": f"x{batch}{n}".replace("-", ""), "batch": batch, "file": f"{n:02d}.mp4", "n": n,
                               "total": 2, "offset": off, "data": base64.b64encode(part).decode(), "last": last,
                               **meta}, now=t)
            self.assertTrue(r["ok"], r)

    def test_round(self):
        self.send("лента-1", 1, b"A" * 1000, 100, line="Пока ты спал", caption="ночной свет", picture="city", length=3.5)
        self.send("лента-1", 2, b"B" * 10, 101, caption="тёплый свет")
        self.send("лента-2", 1, b"C" * 10, 200, caption="новая ночь")
        items = self.feed.list_()["items"]
        self.assertEqual([i["id"] for i in items], ["лента-2/01", "лента-1/01", "лента-1/02"])
        self.assertEqual(items[1]["note"], "ночной свет")
        got, off = b"", 0
        while True:
            r = self.feed.get({"id": "лента-1/01", "offset": off})
            got += base64.b64decode(r["data"]); off = len(got)
            if r["last"]:
                break
        self.assertEqual(got, b"A" * 1000)
        self.assertFalse(self.feed.answer({"id": "лента-1/01", "choice": "maybe"})["ok"])
        self.assertTrue(self.feed.answer({"id": "лента-1/01", "choice": "like"}, now=300)["ok"])
        self.assertTrue(self.feed.answer({"id": "лента-1/02", "choice": "", "text": "голос медленный"}, now=301)["ok"])
        self.assertEqual(self.feed.list_()["items"][1]["choice"], "like")
        d = self.feed.digest()
        self.assertIn("нравится", d); self.assertIn("«голос медленный»", d); self.assertIn("Пока ты спал", d)
        self.assertNotIn("(новое)", self.feed.digest())          # answered ones stay to handle, no longer new
        self.assertIn("Обработай", self.feed.digest())

    def test_working_set(self):
        for n in (1, 2, 3):
            self.send("л-1", n, b"A" * 10, 100 + n, line=f"фраза {n}")
        self.feed.answer({"id": "л-1/01", "choice": "like", "text": "свет теплее"}, now=200)
        self.feed.answer({"id": "л-1/02", "choice": "dislike"}, now=201)
        self.feed.answer({"id": "л-1/03", "choice": "ok"}, now=202)
        d = self.feed.digest()
        self.assertIn("л-1/01", d.split("Готовые")[0]); self.assertIn("«свет теплее»", d)
        self.assertIn("Готовые кадры", d); self.assertIn("Новых проб нужно: 8", d)
        # a redo replaces its original in front of him, a drop removes one; a finished frame stays
        self.send("л-2", 1, b"B" * 10, 300, redo_of="л-1/01")
        self.assertEqual(self.feed.drop([{"id": "л-1/02", "why": "тёмно"}, {"id": "нет/09"}]), "убрано из ленты: 1; таких нет: нет/09")
        ids = [i["id"] for i in self.feed.list_()["items"]]
        self.assertEqual(sorted(ids), ["л-1/03", "л-2/01"])
        redo = next(i for i in self.feed.list_()["items"] if i["id"] == "л-2/01")
        self.assertTrue(redo["redo"]); self.assertEqual(redo["said"], "нравилось · свет теплее")
        self.assertIn("Отвеченных без обработки нет", self.feed.digest())
        # two finished frames of one scene — the digest asks to join them
        self.send("л-3", 1, b"C" * 10, 400, scene="ночь", after="л-1/03")
        self.feed.answer({"id": "л-3/01", "choice": "ok"}, now=401)
        items = json.loads((pathlib.Path(self.tmp.name) / "feed" / "items.json").read_text())
        items["л-1/03"]["scene"] = "ночь"
        (pathlib.Path(self.tmp.name) / "feed" / "items.json").write_text(json.dumps(items))
        self.assertIn("- ночь: л-1/03 л-3/01", self.feed.digest())
        self.feed._clean(100 * 86400)                              # weeks later: the finished frame keeps its clip
        self.assertEqual(sorted(i["id"] for i in self.feed.list_()["items"]), ["л-1/03", "л-3/01"])

    def test_make(self):
        calls = []
        r = self.feed.make(trigger=lambda name: calls.append(name) or {"id": "j"}, now=1000)
        self.assertTrue(r["ok"]); self.assertEqual(calls, ["Лента: пробы кадра"])
        self.assertIn("уже", self.feed.make(trigger=lambda n: calls.append(n), now=1100)["text"])
        self.assertEqual(len(calls), 1)
        self.assertFalse(self.feed.make(trigger=lambda n: None, now=5000)["ok"])

    def test_out_of_order(self):
        r = self.feed.put({"id": "y1", "batch": "b", "file": "01.mp4", "offset": 5, "data": "", "last": True})
        self.assertFalse(r["ok"])
        self.assertFalse(self.feed.put({"id": "y1", "batch": "../x", "file": "01.mp4", "data": ""})["ok"])

    def test_old_clips_go(self):
        self.send("old", 1, b"A" * 10, 1)
        self.send("new", 1, b"B" * 10, 20 * 86400)
        self.assertEqual([i["id"] for i in self.feed.list_()["items"]], ["new/01"])


class ProbesToolTest(unittest.TestCase):
    def test_checks(self):
        os.environ["VERA_DATA"] = tempfile.mkdtemp()
        studio = load("studio.py", "vera_mac_studio_probe_test")
        bad = json.loads(studio.handle({"action": "probes", "name": "лента-1", "items": [{"picture": "x", "motion": "zoom",
                                                                                     "line": "я" * 200}]}))
        self.assertFalse(bad["ok"])
        for word in ("note", "line", "motion"):
            self.assertIn(word, bad["text"])
        two = json.loads(studio.handle({"action": "probes", "name": "лента-1", "items": [
            {"picture": "x", "note": "n", "motion": "two", "sound": "jazz", "speaker": "../x"}]}))
        self.assertFalse(two["ok"])
        for word in ("then", "sound", "speaker"):
            self.assertIn(word, two["text"])
        self.assertEqual(studio.check_probes([{"cut": ["л-1/01", "л-2/03"], "scene": "ночь", "note": "сцена"}]), [])
        self.assertTrue(studio.check_probes([{"cut": ["../x"], "note": "n"}]))
        self.assertEqual(studio.check_probes([{"picture": "x", "note": "n", "motion": "two", "then": "she turns",
                                               "sound": "rain", "speaker": "vera"}]), [])
        self.assertIn("Лента", json.loads(studio.handle({"action": "feed"}))["text"])
        scene = {"note": "n", "sound": "rain", "shots": [{"picture": "wide"}, {"picture": "close", "into": "cut",
                                                                                 "line": "Город спит.", "speaker": "vera"}]}
        self.assertEqual(studio.check_probes([scene]), [])
        bad = studio.check_probes([{"note": "n", "shots": [{"picture": "a", "into": "fade"}, {"picture": "b", "into": "spin"},
                                                            {"line": "x"}]}])
        self.assertEqual(len(bad), 3, bad)                         # into on the first, unknown into, no picture
        self.assertTrue(studio.check_probes([{"note": "n", "shots": [{"picture": "a"}] * 11}]))
        many = [{"note": "n", "shots": [{"picture": "a"}] * 10}] * 5
        self.assertIn("40", " ".join(studio.check_probes(many)))

    def test_later_when_mac_sleeps(self):
        os.environ["VERA_DATA"] = tempfile.mkdtemp()
        studio = load("studio.py", "vera_mac_studio_later_test")
        r = json.loads(studio.handle({"action": "probes", "name": "лента-1", "items": [{"picture": "x", "note": "n"}]}))
        self.assertTrue(r["ok"]); self.assertIn("проснётся", r["text"])
        video = sys.modules["vera_mac_video"]
        got = video.take()["requests"]
        self.assertEqual([(q["action"], q["name"]) for q in got], [("studio_probes", "лента-1")])
        self.assertEqual(video.take()["requests"], [])


if __name__ == "__main__":
    unittest.main()
