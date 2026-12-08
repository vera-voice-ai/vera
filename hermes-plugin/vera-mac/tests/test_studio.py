"""Offline: the studio tool checks heroes and projects and passes them to the Mac through the video queue (a fake Mac
answers). Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import os
import pathlib
import sys
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]

MIRA = {"id": "mira", "name": "Мира", "look": "a girl in a yellow raincoat", "voice": "A bright young voice.",
        "ref_line": "Смотри, что я нашла."}
PROJECT = {"title": "Проба", "shots": [{"who": ["mira"], "picture": "The girl on a hill.",
                                        "line": {"who": "mira", "text": "Привет."}},
                                       {"who": [], "picture": "Stars.", "seconds": 2}]}


def load():
    for name in ("vera_mac_video", "vera_mac_studio_test"):
        sys.modules.pop(name, None)
    spec = importlib.util.spec_from_file_location("vera_mac_studio_test", ROOT / "studio.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class StudioTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        os.environ["VERA_DATA"] = self.tmp.name
        self.mod = load()
        self.video = self.mod._video()

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def fake_mac(self, seen):
        def run():
            for _ in range(100):
                for r in self.video.take()["requests"]:
                    seen.update(r)
                    self.video.done({"id": r["id"], "ok": True, "text": "принято"})
                    return
                time.sleep(0.05)
        self.video.take()
        t = threading.Thread(target=run); t.start()
        return t

    def call(self, args):
        return json.loads(self.mod.handle(args))

    def test_render_carries_project(self):
        seen = {}
        t = self.fake_mac(seen)
        r = self.call({"action": "render", "name": "проба-1", "project": PROJECT})
        t.join()
        self.assertTrue(r["ok"], r)
        self.assertEqual((seen["action"], seen["name"], seen["payload"]), ("studio_render", "проба-1", PROJECT))

    def test_hero_carries_spec(self):
        seen = {}
        t = self.fake_mac(seen)
        r = self.call({"action": "hero", "hero": MIRA})
        t.join()
        self.assertTrue(r["ok"], r)
        self.assertEqual((seen["action"], seen["payload"]["id"]), ("studio_hero", "mira"))

    def test_bad_input_never_reaches_mac(self):
        for args, word in (({"action": "render", "name": "../x", "project": PROJECT}, "name"),
                           ({"action": "render", "name": "x", "project": {"shots": []}}, "shots"),
                           ({"action": "render", "name": "x", "project": {"shots": [{"who": [], "picture": "a"}]}}, "seconds"),
                           ({"action": "render", "name": "x", "project": {"shots": [{"who": "mira", "picture": "a", "seconds": 1}]}}, "who"),
                           ({"action": "hero", "hero": {**MIRA, "voice": ""}}, "voice"),
                           ({"action": "hero", "hero": {**MIRA, "id": "a/b"}}, "id"),
                           ({"action": "paint"}, "action")):
            r = self.call(args)
            self.assertFalse(r["ok"]); self.assertIn(word, r["text"])
        self.assertFalse((pathlib.Path(self.tmp.name) / "mac-video" / "requests").exists())

    def test_mac_away(self):
        r = self.call({"action": "status", "name": "проба"})
        self.assertFalse(r["ok"]); self.assertIn("Мака нет", r["text"])


    def test_hero_without_voice_and_pictures_checked(self):
        self.assertEqual(self.mod.check_hero({"id": "geck", "name": "Геккон", "look": "a gecko", "style": "neon poster"}), [])
        self.assertTrue(self.mod.check_hero({"id": "geck", "name": "Геккон", "look": "a gecko", "voice": "A voice."}))
        self.assertTrue(self.mod.check_pictures([]))
        self.assertTrue(self.mod.check_pictures([{"picture": "x"}] * 13))
        self.assertTrue(self.mod.check_pictures([{"picture": "a cat", "size": "huge"}]))
        self.assertEqual(self.mod.check_pictures([{"picture": "a cat", "size": "wide", "style": "ink", "who": []}]), [])

    def test_picture_reaches_the_owner_once_whole(self):
        import base64
        sent = []
        self.mod._telegram = lambda method, fields, photo=None: sent.append((method, fields, photo.read_bytes() if photo else None)) or "ok"
        data = bytes(range(256)) * 10
        a, b = data[:1000], data[1000:]
        r1 = self.mod.pic({"id": "x1", "name": "probe", "file": "01.png", "n": 1, "total": 3, "caption": "неон",
                           "offset": 0, "data": base64.b64encode(a).decode(), "last": False})
        self.assertTrue(r1["ok"]); self.assertEqual(sent, [])
        bad = self.mod.pic({"id": "x1", "name": "probe", "file": "01.png", "offset": 5, "data": "", "last": True})
        self.assertFalse(bad["ok"])
        self.mod.pic({"id": "x2", "name": "probe", "file": "01.png", "n": 1, "total": 3, "caption": "неон",
                      "offset": 0, "data": base64.b64encode(a).decode(), "last": False})
        r2 = self.mod.pic({"id": "x2", "name": "probe", "file": "01.png", "n": 1, "total": 3, "caption": "неон",
                           "offset": 1000, "data": base64.b64encode(b).decode(), "last": True})
        self.assertTrue(r2["ok"])
        self.assertEqual(sent[0][0], "sendPhoto"); self.assertEqual(sent[0][1]["caption"], "1/3 · неон")
        self.assertEqual(sent[0][2], data)
        self.assertFalse(self.mod.pic({"id": "x3", "name": "../x", "file": "01.png", "data": ""})["ok"])
        self.assertFalse(self.mod.pic({"id": "x3", "name": "probe", "file": "evil.sh", "data": ""})["ok"])


    def test_engine_names_each_picture_while_drawing_the_next(self):
        # The Mac sends what status.json names: a finished picture must stay named while the next one is drawn,
        # or the whole series reaches the owner at the end (03.12).
        spec = importlib.util.spec_from_file_location("studio_engine_test", ROOT / "hands" / "studio.py")
        eng = importlib.util.module_from_spec(spec); spec.loader.exec_module(eng)
        job = pathlib.Path(self.tmp.name) / "job"; job.mkdir()
        (job / "job.json").write_text(json.dumps({"items": [{"picture": "a"}, {"picture": "b"}, {"picture": "c"}]}))
        seen = []

        def fake(prompt, out, refs, seed, w=0, h=0, painter="flux"):
            st = json.loads((job / "status.json").read_text())
            seen.append(len(st.get("files", []))); out.write_bytes(b"png")
        eng.picture = fake
        eng.pictures(job, pathlib.Path(self.tmp.name))
        self.assertEqual(seen, [0, 1, 2])
        self.assertEqual(len(json.loads((job / "status.json").read_text())["files"]), 3)

    def test_painter_is_checked_before_the_mac(self):
        self.assertEqual(self.mod.check_pictures([{"picture": "a", "painter": "google"}, {"picture": "b"}]), [])
        self.assertTrue(self.mod.check_pictures([{"picture": "a", "painter": "dalle"}]))
        self.assertTrue(self.mod.check_hero({**MIRA, "painter": "midjourney"}))

    def test_google_painter_runs_agy_in_its_own_folder_with_the_references(self):
        # The painter `google`: one headless turn of the Antigravity CLI; the engine hands it numbered references and
        # takes out.png back — JPEG under that name is converted, nothing else is left beside the picture.
        spec = importlib.util.spec_from_file_location("studio_engine_g", ROOT / "hands" / "studio.py")
        eng = importlib.util.module_from_spec(spec); spec.loader.exec_module(eng)
        d = pathlib.Path(self.tmp.name)
        agy = d / "agy"
        agy.write_text("#!/bin/sh\nls > seen.txt; cp seen.txt \"$OLDPWD/seen.txt\" 2>/dev/null; cp ref-1.png out.png; "
                       "pwd > \"" + str(d) + "/cwd.txt\"; ls > \"" + str(d) + "/ls.txt\"; echo '{\"status\":\"SUCCESS\"}'\n")
        agy.chmod(0o755)
        eng.AGY = str(agy)
        ref = d / "look.png"
        png = b"\x89PNG\r\n\x1a\n" + b"x" * 10
        ref.write_bytes(png)
        out = d / "pics" / "01.png"; out.parent.mkdir()
        eng.picture("a cat", out, [ref], 7, 768, 1344, "google")
        self.assertEqual(out.read_bytes(), png)
        self.assertIn("ref-1.png", (d / "ls.txt").read_text())
        self.assertEqual(sorted(p.name for p in out.parent.iterdir()), ["01.png"])     # временная папка убрана

    def test_google_painter_says_why_when_no_picture(self):
        spec = importlib.util.spec_from_file_location("studio_engine_g2", ROOT / "hands" / "studio.py")
        eng = importlib.util.module_from_spec(spec); spec.loader.exec_module(eng)
        d = pathlib.Path(self.tmp.name)
        agy = d / "agy"
        agy.write_text("#!/bin/sh\necho '{\"status\":\"SUCCESS\",\"response\":\"ERROR: quota exhausted\"}'\n")
        agy.chmod(0o755)
        eng.AGY = str(agy)
        with self.assertRaisesRegex(RuntimeError, "quota exhausted"):
            eng.picture("a cat", d / "01.png", [], 7, 1024, 1024, "google")
        eng.AGY = ""
        with self.assertRaisesRegex(RuntimeError, "antigravity-setup"):
            eng.picture("a cat", d / "01.png", [], 7, 1024, 1024, "google")


if __name__ == "__main__":
    unittest.main()
