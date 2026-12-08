"""Offline: the request/answer files and the state file, with a fake Vera answering. Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import pathlib
import tempfile
import threading
import time
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_phone", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class PhoneTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.bridge = pathlib.Path(self.tmp.name) / "phone-bridge"

    def tearDown(self):
        self.tmp.cleanup()

    def fake_vera(self, ok=True, text="маршрут до «Лес» готов"):
        """Answers the first request the way the phone does: RPC take (a long poll), then done."""
        self.mod.take({"wait": 0}, bridge=self.bridge)   # on the line
        def run():
            for _ in range(20):
                got = self.mod.take({"wait": 1}, bridge=self.bridge)["commands"]
                if got:
                    self.seen = got[0]
                    self.mod.done({"id": got[0]["id"], "ok": ok, "text": text}, bridge=self.bridge)
                    return
        t = threading.Thread(target=run)
        t.start()
        return t

    def test_route_round_trip(self):
        t = self.fake_vera()
        r = self.mod.request("route", destination="Лес", start=True, bridge=self.bridge, wait=5)
        t.join()
        self.assertEqual(r, {"ok": True, "text": "маршрут до «Лес» готов"})
        self.assertEqual(self.seen["action"], "route")
        self.assertEqual(self.seen["destination"], "Лес")
        self.assertTrue(self.seen["start"])
        self.assertEqual(list((self.bridge / "results").iterdir()), [])

    def test_music_play_carries_the_query(self):
        t = self.fake_vera(text="Miyagi, 12 треков")
        r = self.mod.request("music.play", query="Miyagi", bridge=self.bridge, wait=5)
        t.join()
        self.assertTrue(r["ok"])
        self.assertEqual(self.seen["action"], "music.play")
        self.assertEqual(self.seen["query"], "Miyagi")

    def test_music_control_checks_the_action(self):
        self.assertFalse(json.loads(self.mod.handle_music_control({"action": "louder"}))["ok"])

    def test_without_the_phone_at_once(self):
        t0 = time.monotonic()
        r = self.mod.request("stop", bridge=self.bridge, wait=5)
        self.assertFalse(r["ok"]); self.assertIn("нет на связи", r["text"])
        self.assertLess(time.monotonic() - t0, 0.5)

    def test_take_hands_out_once_and_waits(self):
        (self.bridge / "commands").mkdir(parents=True)
        (self.bridge / "commands" / "a.json").write_text(json.dumps({"id": "a", "action": "stop"}))
        self.assertEqual([c["id"] for c in self.mod.take({"wait": 0}, bridge=self.bridge)["commands"]], ["a"])
        t0 = time.monotonic()
        self.assertEqual(self.mod.take({"wait": 0.3}, bridge=self.bridge)["commands"], [])
        self.assertGreaterEqual(time.monotonic() - t0, 0.25)
        self.assertTrue(self.mod.phone_alive(self.bridge))
        self.assertFalse(self.mod.phone_alive(self.bridge, now=time.time() + 60))

    def test_done_refuses_bad_ids(self):
        self.assertFalse(self.mod.done({"id": "../x", "ok": True}, bridge=self.bridge)["ok"])

    def test_no_answer_cleans_up(self):
        self.mod.take({"wait": 0}, bridge=self.bridge)
        r = self.mod.request("stop", bridge=self.bridge, wait=0.3)
        self.assertFalse(r["ok"])
        self.assertEqual(list((self.bridge / "commands").glob("*.json")), [])

    def test_without_vera_data(self):
        self.assertFalse(self.mod.request("stop", wait=0.1)["ok"] if not self.mod.available() else False)

    def test_empty_destination(self):
        self.assertFalse(json.loads(self.mod.handle_route({"destination": "  "}))["ok"])

    def test_status_reads_state_and_arrival(self):
        self.bridge.mkdir(parents=True)
        (self.bridge / "nav.json").write_text(json.dumps({
            "phase": "guiding", "destination": "Лес", "remainingSeconds": 600, "remainingMeters": 8000,
            "address": None, "at": 1000.0}))
        s = self.mod.status(bridge=self.bridge, now=1030.0)
        self.assertTrue(s["ok"])
        self.assertEqual(s["phase"], "guiding")
        self.assertEqual(s["updated_seconds_ago"], 30)
        self.assertIn("arrival_local_time", s)
        self.assertNotIn("address", s)

    def test_status_without_state(self):
        self.assertFalse(self.mod.status(bridge=self.bridge)["ok"])


if __name__ == "__main__":
    unittest.main()


class JournalTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def send(self, start, text, day="2026-11-30", stream="activity"):
        return self.mod.journal({"day": day, "stream": stream, "from": start, "text": text}, root=self.root)

    def test_append_skip_and_gap(self):
        a, b = '{"t":1}\n', '{"t":2}\n'
        self.assertEqual(self.send(0, a), {"ok": True, "size": len(a)})
        # a resend of what is there already doubles nothing, and only the new part is added
        self.assertEqual(self.send(0, a + b), {"ok": True, "size": len(a + b)})
        self.assertEqual((self.root / "sensors/2026-11-30/activity.jsonl").read_text(), a + b)
        # a gap is refused with the size to resend from
        r = self.send(100, b)
        self.assertFalse(r["ok"]); self.assertEqual(r["size"], len(a + b))

    def test_bad_names_refused(self):
        self.assertFalse(self.send(0, "x\n", day="../x")["ok"])
        self.assertFalse(self.send(0, "x\n", stream="../../x")["ok"])

    def test_state_and_board(self):
        self.send(0, '{"t":1,"kind":"walking"}\n')
        self.send(0, '{"t":2,"battery":0.5,"power":"заряжается"}\n{"t":3,"network":"wifi"}\n{"t":4,"storage":{"app":1,"music":2,"free":3}}\n', stream="device")
        nav = {"phase": "guiding", "destination": "Дом", "at": 5}
        self.assertTrue(self.mod.state({"talk": {"stage": "listening", "paused": False}, "nav": nav}, root=self.root, now=100)["ok"])
        self.assertEqual(json.loads((self.root / "phone-bridge/nav.json").read_text())["phase"], "guiding")
        b = self.mod.board(root=self.root, now=120)
        self.assertTrue(b["online"]); self.assertEqual(b["talk"]["stage"], "listening")
        self.assertEqual(b["diary"]["today"], {"activity": 1, "device": 3})
        self.assertEqual((b["diary"]["activity"], b["diary"]["battery"], b["diary"]["network"]), ("walking", 0.5, "wifi"))
        self.assertEqual(b["storage"]["free"], 3)
        self.assertFalse(self.mod.board(root=self.root, now=1000)["online"])
        self.send(0, '{"ev":"quick","command":"pause"}\n{"ev":"quick"}\n{"ev":"heard"}\n', stream="ears")
        self.assertEqual(self.mod.board(root=self.root, now=120)["diary"]["quick"], {"pause": 1, "": 1})


class TodayTest(unittest.TestCase):
    def test_steps_by_local_hour_and_track(self):
        mod = load()
        with tempfile.TemporaryDirectory() as d:
            root = pathlib.Path(d)
            day = "2026-11-30"
            mod.journal({"day": day, "stream": "steps", "from": 0,
                         "text": '{"from":0,"steps":100,"meters":70.4}\n{"from":3600,"steps":50,"meters":30}\n'}, root=root)
            pts = "".join('{"t":%d,"lat":%f,"lon":%f}\n' % (i, 12.9 + i / 1e4, 100.8) for i in range(400))
            mod.journal({"day": day, "stream": "location", "from": 0, "text": pts}, root=root)
            mod.journal({"day": day, "stream": "visits", "from": 0, "text": '{"lat":12.9,"lon":100.8}\n'}, root=root)
            b = mod.board({"tz_offset": 7 * 3600}, root=root, now=10)["diary"]
            self.assertEqual((b["steps"], b["metres"]), (150, 100))
            self.assertEqual((b["hours"][7], b["hours"][8]), (100, 50))
            self.assertEqual(len(b["track"]), mod.TRACK_POINTS)
            self.assertEqual(b["track"][-1], [round(12.9 + 399 / 1e4, 5), 100.8])
            self.assertEqual(b["visits"], [[12.9, 100.8]])

    def test_week_by_day_places_once(self):
        mod = load()
        with tempfile.TemporaryDirectory() as d:
            root = pathlib.Path(d)
            days = ["2026-11-%02d" % n for n in range(20, 31)]
            for day in days:
                pts = "".join('{"t":%d,"lat":12.9,"lon":%f}\n' % (i, 100.8 + i / 1e4) for i in range(200))
                mod.journal({"day": day, "stream": "location", "from": 0, "text": pts}, root=root)
                mod.journal({"day": day, "stream": "visits", "from": 0, "text": '{"lat":12.90001,"lon":100.8}\n'}, root=root)
            b = mod.board({}, root=root, now=10)["diary"]
            self.assertEqual([w["day"] for w in b["week"]], days[-mod.WEEK_DAYS:])
            self.assertTrue(all(len(w["track"]) == mod.WEEK_POINTS for w in b["week"]))
            self.assertEqual(len(b["week_visits"]), 1)
