"""The browser's DevTools port on the core, carried to the Mac through Hermes' own gateway connection.

Hermes on the server drives Vera's browser through `browser.cdp_url` = http://127.0.0.1:9333. Nothing of the browser
is on the server: this relay listens there and passes every TCP connection, byte for byte, to the Mac — over the
same WebSocket (or SSH-carried WebSocket) the Mac already keeps to the gateway. No SSH port of its own.

  Hermes tool ─TCP→ 127.0.0.1:9333 (this relay, in the gateway process the Mac is connected to)
                       │  items {s: stream, op: open|data|close, d: base64}
                       ▼
  Mac ── RPC plugin.vera-mac.pull (long poll: returns as soon as there is something) ──
     └─ RPC plugin.vera-mac.push (what the browser answered) ──→ written back to the stream

The relay starts in the process where the Mac's first `pull` arrives (its RPCs run there), so other Hermes processes
(a CLI run, cron children) never take the port. With the Mac silent for a while a new connection is closed at once:
the tools see a closed browser instead of waiting.
"""
from __future__ import annotations

import base64
import socket
import threading
import time
from typing import Any, Callable, Optional

PORT = 9333
CHUNK = 256 * 1024
BATCH_BYTES = 4 * 1024 * 1024     # one pull answer at most (base64 ×1.34)
PULL_WAIT_MAX = 20.0
MAC_SILENT = 12.0                 # no pull for this long — the Mac is away


class Relay:
    def __init__(self, port: int = PORT, host: str = "127.0.0.1"):
        self.port, self.host = port, host
        self.cond = threading.Condition()
        self.queue: list[dict] = []
        self.queued_bytes = 0
        self.streams: dict[int, socket.socket] = {}
        self.next_id = 1
        self.server: Optional[socket.socket] = None
        self.listen_error = ""
        self.last_pull = 0.0
        self.opened = 0
        # Whether the Mac is here: the plugin's heartbeat (its `take` every 2 s). A pull still waiting on the core says
        # nothing — its connection may be gone. Without one set, the last pull's time.
        self.alive: Optional[Callable[[], bool]] = None

    # MARK: The port on the core

    def ensure_listening(self) -> None:
        with self.cond:
            if self.server is not None:
                return
            try:
                s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
                s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
                s.bind((self.host, self.port))
                s.listen(32)
            except OSError as e:
                self.listen_error = f"порт {self.port} на ядре занят или недоступен: {e}"
                return
            self.server, self.listen_error = s, ""
        threading.Thread(target=self._accept, name="vera-mac-relay", daemon=True).start()

    def close(self) -> None:
        with self.cond:
            server, self.server = self.server, None
            streams, self.streams = dict(self.streams), {}
            self.queue.clear(); self.queued_bytes = 0
        for c in [server, *streams.values()]:
            try:
                c and c.close()
            except OSError:
                pass

    def mac_here(self, now: Optional[float] = None) -> bool:
        if self.alive is not None:
            try:
                return bool(self.alive())
            except Exception:
                return False
        return (now or time.time()) - self.last_pull < MAC_SILENT

    def _accept(self) -> None:
        while True:
            server = self.server
            if server is None:
                return
            try:
                conn, _ = server.accept()
            except OSError:
                return
            if not self.mac_here():
                conn.close()
                self._drop_all()      # what was open went with the Mac
                continue
            with self.cond:
                sid = self.next_id; self.next_id += 1
                self.streams[sid] = conn
                self.opened += 1
                self._enqueue({"s": sid, "op": "open"})
            threading.Thread(target=self._read, args=(sid, conn), daemon=True).start()

    def _read(self, sid: int, conn: socket.socket) -> None:
        while True:
            try:
                data = conn.recv(CHUNK)
            except OSError:
                data = b""
            with self.cond:
                if sid not in self.streams:
                    return
                if not data:
                    self.streams.pop(sid, None)
                    self._enqueue({"s": sid, "op": "close"})
                    break
                self._enqueue({"s": sid, "op": "data", "d": base64.b64encode(data).decode()})
            # Back-pressure: the Mac takes at most BATCH_BYTES a pull; do not let a stream run far ahead of it.
            while True:
                with self.cond:
                    if self.queued_bytes < 4 * BATCH_BYTES or sid not in self.streams:
                        break
                    self.cond.wait(0.5)
        try:
            conn.close()
        except OSError:
            pass

    def _drop_all(self) -> None:
        with self.cond:
            streams, self.streams = dict(self.streams), {}
            self.queue.clear(); self.queued_bytes = 0
            self.cond.notify_all()
        for c in streams.values():
            try:
                c.close()
            except OSError:
                pass

    def _enqueue(self, item: dict) -> None:      # under self.cond
        self.queue.append(item)
        self.queued_bytes += len(item.get("d", ""))
        self.cond.notify_all()

    # MARK: The Mac's side (RPC)

    def pull(self, wait: float = 15.0) -> dict[str, Any]:
        self.last_pull = time.time()
        self.ensure_listening()
        deadline = time.time() + max(0.0, min(float(wait or 0), PULL_WAIT_MAX))
        with self.cond:
            while not self.queue and time.time() < deadline:
                self.cond.wait(min(1.0, deadline - time.time()))
            out, size = [], 0
            while self.queue and (not out or size + len(self.queue[0].get("d", "")) <= BATCH_BYTES):
                item = self.queue.pop(0)
                size += len(item.get("d", ""))
                out.append(item)
            self.queued_bytes -= size
            self.cond.notify_all()
        self.last_pull = time.time()
        return {"items": out, "listening": self.server is not None, "error": self.listen_error}

    def push(self, items: Any) -> dict[str, Any]:
        """What the browser answered, in order: data written to the stream, close closes it."""
        for item in items if isinstance(items, list) else []:
            if not isinstance(item, dict):
                continue
            try:
                sid = int(item.get("s"))
            except (TypeError, ValueError):
                continue
            with self.cond:
                conn = self.streams.get(sid)
                if conn is not None and item.get("op") == "close":
                    self.streams.pop(sid, None)
            if conn is None:
                continue
            try:
                if item.get("op") == "data":
                    conn.sendall(base64.b64decode(str(item.get("d") or "")))
                elif item.get("op") == "close":
                    conn.shutdown(socket.SHUT_RDWR)
                    conn.close()
            except (OSError, ValueError):
                with self.cond:
                    if self.streams.pop(sid, None) is not None:
                        self._enqueue({"s": sid, "op": "close"})
        return {"ok": True}


RELAY = Relay()
