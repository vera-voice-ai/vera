"""Offline: actions are checked, Vera's binary is called the right way, failures come back as sentences."""
import importlib.util
import os
import pathlib
import stat
import tempfile
import socket
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_mac", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class BrowserTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.bin = pathlib.Path(self.tmp.name) / "Vera"
        # A stand-in for Vera: prints its arguments and the data root it was given.
        self.bin.write_text('#!/bin/sh\necho "$1 $2 $VERA_DATA_ROOT"\n')
        self.bin.chmod(self.bin.stat().st_mode | stat.S_IEXEC)

    def tearDown(self):
        self.tmp.cleanup()

    def test_calls_vera_with_the_action_and_data(self):
        r = self.mod.run("hide", binary=str(self.bin), data="/D/Vera03")
        self.assertEqual(r, {"ok": True, "text": "--browser hide /D/Vera03"})

    def test_unknown_action(self):
        self.assertFalse(self.mod.run("explode", binary=str(self.bin))["ok"])

    def test_without_vera(self):
        os.environ.pop("VERA_EARS_BIN", None)
        self.assertFalse(self.mod.run("open")["ok"])

    def _hook(self, tool, port_open):
        calls = []
        self.mod.port_open = lambda *a, **k: port_open
        self.mod.run = lambda action, **k: calls.append(action) or {"ok": True, "text": ""}
        os.environ["VERA_EARS_BIN"] = str(self.bin)
        try:
            self.assertIsNone(self.mod.pre_tool_call(tool_name=tool, args={"code": "x"}))
        finally:
            os.environ.pop("VERA_EARS_BIN", None)
        return calls

    def test_page_tool_opens_the_closed_browser(self):
        self.assertEqual(self._hook("browser_exec", port_open=False), ["open"])

    def test_open_browser_is_left_alone(self):
        self.assertEqual(self._hook("browser_exec", port_open=True), [])

    def test_other_tools_do_not_open_it(self):
        self.assertEqual(self._hook("terminal", port_open=False), [])
        self.assertEqual(self._hook("browser_vault", port_open=False), [])


class BridgeTest(unittest.TestCase):
    """Hermes on the server: the browser is on the Mac, reached through request files and the Mac's RPC."""

    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        os.environ.pop("VERA_EARS_BIN", None)
        os.environ["VERA_DATA"] = self.tmp.name
        self.bridge = pathlib.Path(self.tmp.name) / "browser-bridge"

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def test_no_mac_answers_at_once(self):
        r = self.mod.bridge_request("show", wait=5)
        self.assertFalse(r["ok"])
        self.assertIn("Мака нет", r["text"])
        self.assertFalse((self.bridge / "requests").exists())

    def test_round_trip_through_the_mac(self):
        import threading, time
        self.mod.take()                      # the Mac said hello
        def mac():
            for _ in range(40):
                got = self.mod.take()["requests"]
                if got:
                    self.mod.done({"id": got[0]["id"], "ok": True, "text": "свернула " + got[0]["action"]})
                    return
                time.sleep(0.1)
        t = threading.Thread(target=mac); t.start()
        r = self.mod.bridge_request("hide", wait=5)
        t.join()
        self.assertEqual(r, {"ok": True, "text": "свернула hide"})
        self.assertEqual(list((self.bridge / "requests").glob("*.json")), [])

    def test_tool_goes_through_the_bridge(self):
        self.assertTrue(self.mod.available())
        out = self.mod.handle({"action": "status"})
        self.assertIn("Мака нет", out)

    def test_page_tool_is_stopped_without_the_mac(self):
        self.mod.browser_answers = lambda *a, **k: False
        r = self.mod.pre_tool_call(tool_name="browser_exec")
        self.assertEqual(r["action"], "block")
        self.assertIn("Другие браузеры не запускай", r["message"])

    def test_open_browser_on_the_mac_is_left_alone(self):
        self.mod.browser_answers = lambda *a, **k: True
        self.assertIsNone(self.mod.pre_tool_call(tool_name="browser_exec"))


class FilesTest(unittest.TestCase):
    """Files between the core and the browser's Mac, through the same bridge."""

    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        os.environ.pop("VERA_EARS_BIN", None)
        os.environ["VERA_DATA"] = self.tmp.name
        self.mod.CHUNK_BYTES = 1000      # several chunks for a small file

    def tearDown(self):
        os.environ.pop("VERA_DATA", None)
        self.tmp.cleanup()

    def mac(self, answer):
        import threading, time
        self.mod.take()
        def run():
            for _ in range(100):
                got = self.mod.take()["requests"]
                if got:
                    ok, text = answer(got[0])
                    self.mod.done({"id": got[0]["id"], "ok": ok, "text": text})
                    return
                time.sleep(0.05)
        t = threading.Thread(target=run); t.start()
        return t

    def test_file_goes_to_the_mac_in_chunks(self):
        import base64, json as j
        src = pathlib.Path(self.tmp.name) / "резюме.pdf"
        body = os.urandom(3500); src.write_bytes(body)
        got = bytearray()
        def answer(r):
            self.assertEqual((r["action"], r["name"], r["size"]), ("to_mac", "резюме.pdf", 3500))
            while True:
                c = self.mod.fetch({"id": r["id"], "offset": len(got)})
                got.extend(base64.b64decode(c["data"]))
                if c["last"]:
                    return True, "/Users/x/uploads/резюме.pdf"
        t = self.mac(answer)
        out = j.loads(self.mod.handle({"action": "to_mac", "path": str(src)}))
        t.join()
        self.assertEqual(bytes(got), body)
        self.assertEqual(out, {"ok": True, "text": "/Users/x/uploads/резюме.pdf"})
        self.assertFalse(self.mod.fetch({"id": "nope"})["ok"])

    def test_download_comes_from_the_mac(self):
        import base64, json as j
        body = os.urandom(2500)
        def answer(r):
            self.assertEqual(r["name"], "отчёт.xlsx")
            for off in range(0, len(body), 1000):
                part = body[off:off + 1000]
                self.assertTrue(self.mod.put({"id": r["id"], "offset": off, "data": base64.b64encode(part).decode(),
                                              "last": off + 1000 >= len(body)})["ok"])
            return True, "готово"
        t = self.mac(answer)
        out = j.loads(self.mod.handle({"action": "from_mac", "name": "../отчёт.xlsx"}))
        t.join()
        self.assertTrue(out["ok"], out)
        target = pathlib.Path(self.tmp.name) / "browser-files" / "отчёт.xlsx"
        self.assertEqual(target.read_bytes(), body)
        self.assertIn(str(target), out["text"])

    def test_mac_cannot_write_without_a_transfer(self):
        self.assertFalse(self.mod.put({"id": "abc", "offset": 0, "data": "AAAA", "last": True})["ok"])
        self.assertFalse((pathlib.Path(self.tmp.name) / "browser-files").exists())

    def test_without_the_mac_files_wait_for_nothing(self):
        import json as j
        src = pathlib.Path(self.tmp.name) / "a.txt"; src.write_text("x")
        out = j.loads(self.mod.handle({"action": "to_mac", "path": str(src)}))
        self.assertIn("Мака нет", out["text"])
        out = j.loads(self.mod.handle({"action": "to_mac", "path": "a.txt"}))
        self.assertIn("абсолютный", out["text"])


class RelayTest(unittest.TestCase):
    """The DevTools port on the core, carried to a fake Mac: a TCP client here talks to an echo «browser» there."""

    def setUp(self):
        import importlib.util as u
        spec = u.spec_from_file_location("relay_t", ROOT / "relay.py")
        self.relay_mod = u.module_from_spec(spec); spec.loader.exec_module(self.relay_mod)
        self.relay_mod.MAC_SILENT = 2.0
        s = socket.socket(); s.bind(("127.0.0.1", 0)); self.port = s.getsockname()[1]; s.close()
        self.relay = self.relay_mod.Relay(port=self.port)

    def tearDown(self):
        self.relay.close()

    def mac(self, rounds=40):
        """The Mac: answers every data item with the same bytes upper-cased, closes when asked."""
        import base64, threading
        stop = threading.Event()
        def run():
            for _ in range(rounds):
                if stop.is_set():
                    return
                out = []
                for it in self.relay.pull(wait=0.3)["items"]:
                    if it["op"] == "data":
                        out.append({"s": it["s"], "op": "data", "d": base64.b64encode(base64.b64decode(it["d"]).upper()).decode()})
                if out:
                    self.relay.push(out)
        t = threading.Thread(target=run, daemon=True); t.start()
        return stop

    def test_bytes_go_to_the_mac_and_back(self):
        self.relay.pull(wait=0)                    # the Mac said hello: the port opens
        stop = self.mac()
        c = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        c.sendall(b"get /json/version")
        got = b""
        while len(got) < 17:
            got += c.recv(100)
        self.assertEqual(got, b"GET /JSON/VERSION")
        c.close(); stop.set()

    def test_without_the_mac_a_connection_closes_at_once(self):
        self.relay.pull(wait=0)
        self.relay.last_pull = 0                   # the Mac went quiet
        c = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        self.assertEqual(c.recv(10), b"")

    def test_heartbeat_decides_not_a_waiting_pull(self):
        self.relay.pull(wait=0)
        self.relay.alive = lambda: False            # the Mac's heartbeat stopped, a pull may still be waiting
        c = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        self.assertEqual(c.recv(10), b"")

    def test_mac_closing_closes_the_tool_side(self):
        self.relay.pull(wait=0)
        c = socket.create_connection(("127.0.0.1", self.port), timeout=5)
        import time
        for _ in range(20):
            items = self.relay.pull(wait=0.2)["items"]
            if items:
                break
        self.assertEqual(items[0]["op"], "open")
        self.relay.push([{"s": items[0]["s"], "op": "close"}])
        self.assertEqual(c.recv(10), b"")

    def test_busy_port_is_reported(self):
        busy = socket.socket(); busy.bind(("127.0.0.1", self.port)); busy.listen(1)
        try:
            r = self.relay.pull(wait=0)
            self.assertFalse(r["listening"]); self.assertIn("занят", r["error"])
        finally:
            busy.close()


class BoardTableTest(unittest.TestCase):
    """The Mac board's «руки Мака» (app/Sources/HermesBridge/MacTools.swift) lists exactly the plugin's actions."""

    def test_matches_actions(self):
        import re
        swift = (ROOT.parents[1] / "app/Sources/HermesBridge/MacTools.swift").read_text(encoding="utf-8")
        spec = importlib.util.spec_from_file_location("vera_mac_video_board", ROOT / "video.py")
        video = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(video)
        browser_part, video_part = swift.split("case .video: [", 1)
        video_part = video_part.split("case .control:", 1)[0]
        browser_part = browser_part.split("case .browser: [", 1)[1]
        names = lambda part: re.findall(r'\("([a-z_]+)", "', part)
        self.assertEqual(names(browser_part), list(load().ACTIONS))
        self.assertEqual(names(video_part), list(video.ACTIONS))


if __name__ == "__main__":
    unittest.main()
