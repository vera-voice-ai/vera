"""Offline: what may be shown and how it goes (Telegram faked). Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import os
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_show", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class ShowTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        base = pathlib.Path(self.tmp.name).resolve()
        self.data, self.hh, self.out = base / "vera-data", base / "hermes", base / "elsewhere"
        for d in (self.data, self.hh / "workspace", self.out):
            d.mkdir(parents=True)
        os.environ.update(VERA_DATA=str(self.data), HERMES_HOME=str(self.hh))
        self.m = load()
        self.sent = []
        self.m.send = lambda p, caption: self.sent.append((p.name, caption, self.m.method_for(p)[0])) or "ok"

    def tearDown(self):
        for k in ("VERA_DATA", "HERMES_HOME"):
            os.environ.pop(k, None)
        self.tmp.cleanup()

    def show(self, path, caption=""):
        return json.loads(self.m.handle({"path": str(path), "caption": caption}))

    def test_working_files_go_with_the_right_method(self):
        pic = self.data / "frame.png"; pic.write_bytes(b"x" * 10)
        doc = self.hh / "workspace" / "draft.md"; doc.write_text("черновик")
        self.assertTrue(self.show(pic, "первый кадр")["ok"])
        self.assertTrue(self.show(doc)["ok"])
        self.assertEqual(self.sent, [("frame.png", "первый кадр", "sendPhoto"), ("draft.md", "", "sendDocument")])

    def test_never_secrets_or_outside(self):
        (self.hh / ".env").write_text("TELEGRAM_BOT_TOKEN=1:x")
        tok = self.data / "google_token.json"; tok.write_text("{}")
        out = self.out / "a.png"; out.write_bytes(b"x")
        link = self.data / "link.png"; link.symlink_to(out)
        for p in (self.hh / ".env", tok, out, link, self.data / "nope.png", "relative.png"):
            self.assertFalse(self.show(p)["ok"], p)
        self.assertEqual(self.sent, [])


if __name__ == "__main__":
    unittest.main()
