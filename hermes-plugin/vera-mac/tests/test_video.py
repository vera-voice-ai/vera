"""Offline: the video hands' request files, with a fake Mac answering. Run: python3 -m unittest discover -s tests"""
import base64
import importlib.util
import json
import os
import pathlib
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_mac_video_test", ROOT / "video.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class VideoTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        os.environ["VERA_DATA"] = self.tmp.name
        self.mod = load()

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def fake_mac(self, answer=lambda r: (True, "ok"), file=None):
        def run():
            for _ in range(100):
                for r in self.mod.take()["requests"]:
                    if file:
                        data = base64.b64encode(file).decode()
                        self.mod.put({"id": r["id"], "offset": 0, "data": data, "last": True})
                    ok, text = answer(r)
                    self.mod.done({"id": r["id"], "ok": ok, "text": text})
                    return
                time.sleep(0.05)
        self.mod.take()          # the Mac is alive
        t = threading.Thread(target=run); t.start()
        return t

    def test_mac_away(self):
        r = json.loads(self.mod.handle({"action": "inbox"}))
        self.assertFalse(r["ok"]); self.assertIn("Мака нет", r["text"])

    def test_render_passes_plan(self):
        seen = {}
        t = self.fake_mac(lambda r: (seen.update(r), (True, "готово"))[1])
        r = json.loads(self.mod.handle({"action": "render", "name": "../проба.mov", "keep": "0-3,5", "frame": "crop", "captions": False}))
        t.join()
        self.assertTrue(r["ok"])
        self.assertEqual((seen["name"], seen["keep"], seen["frame"], seen["captions"]), ("проба.mov", "0-3,5", "crop", False))

    def test_send_brings_file(self):
        t = self.fake_mac(file=b"MP4DATA")
        r = json.loads(self.mod.handle({"action": "send", "name": "проба-short.mp4"}))
        t.join()
        self.assertTrue(r["ok"], r)
        self.assertEqual((pathlib.Path(self.tmp.name) / "video-files" / "проба-short.mp4").read_bytes(), b"MP4DATA")
        self.assertIn("MEDIA:", r["text"])

    def test_busy_beat_keeps_requests(self):
        d = pathlib.Path(self.tmp.name) / "mac-video" / "requests"
        d.mkdir(parents=True)
        (d / "x.json").write_text(json.dumps({"id": "x", "action": "inbox", "at": time.time()}), encoding="utf-8")
        self.assertEqual(self.mod.take({"busy": True})["requests"], [])
        self.assertTrue(self.mod.mac_alive())
        self.assertEqual([r["id"] for r in self.mod.take()["requests"]], ["x"])

    def test_put_outside_transfer_refused(self):
        self.assertFalse(self.mod.put({"id": "nope", "offset": 0, "data": "", "last": True})["ok"])


if __name__ == "__main__":
    unittest.main()
