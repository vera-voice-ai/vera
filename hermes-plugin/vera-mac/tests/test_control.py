"""Offline: mac_control's requests go to the Mac and back; its actions are the Mac's table (MacCommands.swift)."""
import importlib.util
import json
import os
import pathlib
import re
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_mac_control_test", ROOT / "control.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class ControlTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        os.environ["VERA_DATA"] = self.tmp.name

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def test_actions_match_the_macs_table(self):
        swift = (ROOT.parents[1] / "app/Sources/HermesBridge/MacCommands.swift").read_text(encoding="utf-8")
        cases = swift.split("public enum MacAction", 1)[1].split("public static let table", 1)[0]
        names = []
        for line in cases.splitlines():
            line = line.strip()
            if not line.startswith("case "):
                continue
            for part in line[5:].split(","):
                part = part.strip()
                m = re.match(r'(\w+)\s*=\s*"(\w+)"', part)
                names.append(m.group(2) if m else part)
        self.assertEqual(sorted(names), sorted(self.mod.ACTIONS))

    def test_no_mac_says_so(self):
        out = json.loads(self.mod.handle({"action": "mute"}))
        self.assertFalse(out["ok"])
        self.assertIn("Мака нет", out["text"])

    def test_unknown_action_and_open_without_app(self):
        self.assertIn("action", json.loads(self.mod.handle({"action": "reboot"}))["text"])
        self.mod.take()   # the Mac is alive
        self.assertIn("app", json.loads(self.mod.handle({"action": "open"}))["text"])

    def test_round_trip(self):
        self.mod.take()
        result = {}

        def ask():
            result.update(json.loads(self.mod.handle({"action": "volume_down", "value": 500})))

        t = threading.Thread(target=ask)
        t.start()
        got = []
        for _ in range(40):
            got = self.mod.take()["requests"]
            if got:
                break
            time.sleep(0.05)
        self.assertEqual(got[0]["action"], "volume_down")
        self.assertEqual(got[0]["value"], 100.0)            # clamped
        self.mod.done({"id": got[0]["id"], "ok": True, "text": "громкость 30%"})
        t.join(5)
        self.assertEqual(result, {"ok": True, "text": "громкость 30%"})


if __name__ == "__main__":
    unittest.main()
