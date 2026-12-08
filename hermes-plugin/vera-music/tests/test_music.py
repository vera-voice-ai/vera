"""Offline: snapshot from the export, shared likes, queueing into the catalog, album and playlist requests.
Run: cd hermes-plugin/vera-music && python3 -m unittest discover -s tests
No network and no systemctl: the systemctl runner is replaced by a fake, Yandex calls by stubs."""
import importlib.util
import io
import json
import os
import pathlib
import subprocess
import tempfile
import unittest
from unittest import mock

ROOT = pathlib.Path(__file__).resolve().parents[1]
NOW = 1_764_500_000.0   # a fixed moment for backups and dates


def load():
    spec = importlib.util.spec_from_file_location("vera_music", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def write_json(path, obj, bom=False):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(obj, ensure_ascii=False), encoding="utf-8-sig" if bom else "utf-8")


def track(tid, n=None, status="скачано"):
    t = {"id": tid, "album_id": "9", "artist": "A", "title": f"T{tid}", "album": "Al", "year": 2001,
         "duration": "3:00", "added": "2017-01-01", "status": status}
    if n is not None:
        t["n"] = n
    return t


class MusicTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name) / "data"
        self.music = self.root / "music"
        self.music.mkdir(parents=True)
        self.calls = []
        self.active = True
        self.mod.RUN = self._fake_run

    def tearDown(self):
        self.tmp.cleanup()

    def _fake_run(self, argv, **_kw):
        self.calls.append(tuple(argv[2:]))
        rc = 0 if (argv[2] != "is-active" or self.active) else 3
        return subprocess.CompletedProcess(argv, rc, "", "")

    def write_catalog(self, tracks, target=None):
        write_json(target or self.music / "каталог.json", {"total": len(tracks), "updated": "2017-09-02",
                                                            "tracks": tracks})

    def read_catalog(self):
        return json.loads((self.music / "каталог.json").read_text(encoding="utf-8"))

    def export(self):
        d = pathlib.Path(self.tmp.name) / "export"
        write_json(d / "Мне-нравится.json", bom=True, obj={"uid": 1, "total": 3, "exported": 3, "tracks": [
            {"дата": "2026-01-03", "исполнитель": "B", "трек": "x", "альбом": "y", "год": 2000, "длительность": "3:00",
             "ссылка": "https://music.yandex.com/album/11/track/3"},
            {"дата": "2026-01-02", "исполнитель": "A", "трек": "z", "альбом": "w", "год": 2001, "длительность": "2:00",
             "ссылка": "https://music.yandex.com/album/10/track/1"},
            {"дата": "2026-01-01", "исполнитель": "A", "трек": "q", "альбом": "w", "год": 2001, "длительность": "2:00",
             "ссылка": "https://music.yandex.com/album/10/track/2"}]})
        write_json(d / "коллекция.json", bom=True, obj={
            "uid": 1,
            "albums": [{"дата": "2026-01-01", "исполнитель": "A", "альбом": "w", "год": 2001, "тип": "album",
                        "треков": 12, "длительность": "40:00", "ссылка": "https://music.yandex.com/album/10"}],
            "artists": [{"имя": "A", "жанры": "рок, поп", "треков": 3, "альбомов": 1,
                         "ссылка": "https://music.yandex.com/artist/77"}],
            "own_playlists": [{"название": "Утро", "треков": 2}, {"название": "Пусто", "треков": 0}],
            "own_playlist_tracks": [
                {"плейлист": "Утро", "исполнитель": "A", "трек": "p2", "альбом": "w", "длительность": "3:00",
                 "ссылка": "https://music.yandex.com/album/10/track/20"},
                {"плейлист": "Утро", "исполнитель": "B", "трек": "p1", "альбом": "x", "длительность": "4:00",
                 "ссылка": "https://music.yandex.com/album/12/track/5"}],
            "liked_playlists": []})
        return d

    def snapshot(self):
        return self.mod.build_snapshot(self.export(), self.music / "яндекс.json")

    # --- snapshot and collection ---

    def test_build_snapshot_parses_ids_and_keeps_order(self):
        snap = self.snapshot()
        self.assertEqual(snap["likes"], ["3", "1", "2"])
        self.assertEqual(snap["albums"][0]["id"], "10")
        self.assertEqual(snap["albums"][0]["count"], 12)
        self.assertEqual(snap["artists"], [{"id": "77", "name": "A", "genres": ["рок", "поп"]}])
        self.assertEqual([p["name"] for p in snap["playlists"]], ["Утро", "Пусто"])
        self.assertEqual([(t["id"], t["album_id"]) for t in snap["playlists"][0]["tracks"]], [("20", "10"), ("5", "12")])
        self.assertEqual(json.loads((self.music / "яндекс.json").read_text(encoding="utf-8"))["likes"], ["3", "1", "2"])

    def test_build_snapshot_missing_export_raises(self):
        with self.assertRaises(FileNotFoundError):
            self.mod.build_snapshot(pathlib.Path(self.tmp.name) / "nope", self.music / "яндекс.json")

    def test_collection_creates_likes_from_yandex(self):
        self.assertEqual(self.mod.collection(root=self.root)["error"], "коллекции Яндекса ещё нет")
        self.snapshot()
        r = self.mod.collection(root=self.root)
        self.assertTrue(r["ok"])
        self.assertEqual(r["likes"], ["3", "1", "2"])
        self.assertEqual(r["requested"], {})
        self.assertEqual(json.loads((self.music / "лайки.json").read_text(encoding="utf-8"))["ids"], ["3", "1", "2"])

    def test_like_on_off_and_validation(self):
        self.snapshot()
        self.assertEqual(self.mod.like({"id": "5", "on": True}, root=self.root)["count"], 4)
        self.assertEqual(self.mod.like({"id": "3", "on": True}, root=self.root)["count"], 4)   # moves, no duplicate
        ids = json.loads((self.music / "лайки.json").read_text(encoding="utf-8"))["ids"]
        self.assertEqual(ids, ["3", "5", "1", "2"])
        self.assertEqual(self.mod.like({"id": "5", "on": False}, root=self.root)["count"], 3)
        self.assertEqual(self.mod.like({"id": "1", "on": "yes"}, root=self.root)["count"], 2)   # only a real True likes
        self.assertFalse(self.mod.like({"id": "abc", "on": True}, root=self.root)["ok"])
        self.assertFalse(self.mod.like({"id": "1" * 21, "on": True}, root=self.root)["ok"])
        self.assertFalse(self.mod.like({"id": "-1", "on": True}, root=self.root)["ok"])

    # --- queueing ---

    def test_enqueue_adds_only_new_and_restarts_service(self):
        self.write_catalog([track("100", n=1), track("101", n=2, status="не найдено")])
        items = [track("100"), track("200"), track("300"), track("200")]
        added, already = self.mod.enqueue(items, "альбом Al", root=self.root, now=NOW)
        self.assertEqual((added, already), (2, 2))
        cat = self.read_catalog()
        self.assertEqual(cat["total"], 4)
        new = cat["tracks"][2:]
        self.assertEqual([(t["n"], t["id"], t["status"], t["note"]) for t in new],
                         [(3, "200", "ожидает", "альбом Al"), (4, "300", "ожидает", "альбом Al")])
        self.assertEqual(new[0]["added"], time_day(NOW))
        backups = [p for p in self.music.iterdir() if p.name.startswith("каталог-перед-")]
        self.assertEqual(len(backups), 1)
        self.assertEqual(len(json.loads(backups[0].read_text(encoding="utf-8"))["tracks"]), 2)
        self.assertEqual(self.calls, [("is-active", "vera-music"), ("stop", "vera-music"), ("start", "vera-music")])

    def test_enqueue_nothing_new_does_not_touch_service(self):
        self.write_catalog([track("100", n=1)])
        self.assertEqual(self.mod.enqueue([track("100")], "альбом", root=self.root, now=NOW), (0, 1))
        self.assertEqual(self.calls, [])
        self.assertEqual(len(self.read_catalog()["tracks"]), 1)

    def test_enqueue_inactive_service_is_started_only_after_additions(self):
        self.active = False
        self.write_catalog([])
        self.assertEqual(self.mod.enqueue([track("7")], "плейлисты", root=self.root, now=NOW), (1, 0))
        self.assertEqual(self.calls, [("is-active", "vera-music"), ("start", "vera-music")])

    def test_enqueue_item_note_overrides_default(self):
        self.write_catalog([])
        self.mod.enqueue([dict(track("8"), note="плейлист Утро")], "плейлисты", root=self.root, now=NOW)
        self.assertEqual(self.read_catalog()["tracks"][0]["note"], "плейлист Утро")

    def test_enqueue_writes_through_symlink(self):
        real_dir = pathlib.Path(self.tmp.name) / "elsewhere"
        real_dir.mkdir()
        self.write_catalog([track("1", n=1)], target=real_dir / "каталог.json")
        link = self.music / "каталог.json"
        os.symlink(real_dir / "каталог.json", link)
        self.mod.enqueue([track("2")], "альбом", root=self.root, now=NOW)
        self.assertTrue(link.is_symlink())
        self.assertEqual(len(json.loads((real_dir / "каталог.json").read_text(encoding="utf-8"))["tracks"]), 2)
        self.assertFalse((real_dir / "каталог.json.tmp").exists())

    def test_enqueue_broken_catalog_is_not_overwritten(self):
        (self.music / "каталог.json").write_text("{не json", encoding="utf-8")
        with self.assertRaises(ValueError):
            self.mod.enqueue([track("2")], "альбом", root=self.root, now=NOW)
        self.assertEqual((self.music / "каталог.json").read_text(encoding="utf-8"), "{не json")

    # --- album and playlists ---

    def test_album_request_queues_and_records(self):
        self.write_catalog([track("1", n=1)])
        calls = []

        def fake_fetch(album_id):
            calls.append(album_id)
            return [dict(track("1"), album="Новый"), dict(track("2"), album="Новый", album_id="55")]

        with mock.patch.object(self.mod, "fetch_album", fake_fetch):
            r = self.mod.album_request({"id": "55"}, root=self.root, now=NOW)
        self.assertEqual(r, {"ok": True, "added": 1, "already": 1})
        self.assertEqual(calls, ["55"])
        self.assertEqual(self.read_catalog()["tracks"][1]["note"], "альбом Новый")
        rec = json.loads((self.music / "альбомы-запрошены.json").read_text(encoding="utf-8"))
        self.assertEqual(rec, {"55": {"t": round(NOW, 3), "added": 1}})

    def test_album_request_invalid_id_and_failures(self):
        calls = []
        with mock.patch.object(self.mod, "fetch_album", lambda a: calls.append(a) or []):
            self.assertFalse(self.mod.album_request({"id": "12a"}, root=self.root)["ok"])
            self.assertFalse(self.mod.album_request({}, root=self.root)["ok"])
        self.assertEqual(calls, [])
        with mock.patch.object(self.mod, "fetch_album", side_effect=OSError("boom")):
            r = self.mod.album_request({"id": "55"}, root=self.root)
        self.assertFalse(r["ok"])
        self.assertIn("Яндекс", r["error"])
        with mock.patch.object(self.mod, "fetch_album", side_effect=RuntimeError("нет cookies")):
            self.assertEqual(self.mod.album_request({"id": "55"}, root=self.root)["error"], "нет cookies")
        self.assertEqual(self.calls, [])

    def test_fetch_album_parses_response_and_sends_cookies(self):
        home = pathlib.Path(self.tmp.name) / "hermes"
        write_json(home / "secrets" / "yandex_music_cookies.json",
                   [{"name": "Session_id", "value": "abc"}, {"name": "yandexuid", "value": "42"}])
        body = {"result": {"id": 55, "title": "Новый", "year": 2003, "artists": [{"name": "A"}], "volumes": [[
            {"id": 1001, "title": "Один", "durationMs": 201_000, "artists": [{"name": "A"}, {"name": "B"}]},
            {"id": "1002", "title": "Два", "durationMs": 59_000, "artists": []}], [
            {"title": "без id"}]]}}
        seen = {}

        class Resp(io.BytesIO):
            def __enter__(self):
                return self

            def __exit__(self, *a):
                return False

        def fake_urlopen(req, timeout):
            seen["cookie"] = req.get_header("Cookie")
            seen["url"] = req.full_url
            seen["timeout"] = timeout
            return Resp(json.dumps(body).encode("utf-8"))

        with mock.patch.dict(os.environ, {"HERMES_HOME": str(home)}), \
                mock.patch.object(self.mod.urllib.request, "urlopen", fake_urlopen):
            tracks = self.mod.fetch_album("55")
        self.assertEqual(seen["cookie"], "Session_id=abc; yandexuid=42")
        self.assertEqual(seen["url"], "https://api.music.yandex.com/albums/55/with-tracks")
        self.assertEqual(seen["timeout"], 20)
        self.assertEqual(tracks, [
            {"id": "1001", "album_id": "55", "artist": "A, B", "title": "Один", "album": "Новый", "year": 2003,
             "duration": "3:21"},
            {"id": "1002", "album_id": "55", "artist": "", "title": "Два", "album": "Новый", "year": 2003,
             "duration": "0:59"}])

    def test_fetch_album_without_cookies_raises_without_values(self):
        home = pathlib.Path(self.tmp.name) / "empty-hermes"
        home.mkdir()
        with mock.patch.dict(os.environ, {"HERMES_HOME": str(home)}):
            with self.assertRaises(RuntimeError) as cm:
                self.mod.fetch_album("55")
        self.assertIn("cookies", str(cm.exception))

    def test_playlists_sync_queues_once(self):
        self.snapshot()
        self.write_catalog([track("5", n=1)])
        r = self.mod.playlists_sync(root=self.root, now=NOW)
        self.assertEqual(r, {"ok": True, "added": 1, "already": 1})
        tracks = self.read_catalog()["tracks"]
        self.assertEqual((tracks[1]["id"], tracks[1]["note"]), ("20", "плейлист Утро"))
        self.assertEqual(self.mod.playlists_sync(root=self.root, now=NOW), {"ok": True, "added": 0, "already": 2})

    def test_rpcs_never_raise(self):
        self.assertFalse(self.mod.collection(root=pathlib.Path(self.tmp.name) / "none")["ok"])
        self.assertFalse(self.mod.playlists_sync(root=self.root)["ok"])

    def test_register_adds_four_rpcs(self):
        names = {}

        class Ctx:
            def register_rpc(self, name, fn):
                names[name] = fn

        self.mod.register(Ctx())
        self.assertEqual(sorted(names), ["album_request", "collection", "like", "playlists_sync"])


def time_day(t):
    import time
    return time.strftime("%Y-%m-%d", time.localtime(t))


if __name__ == "__main__":
    unittest.main()
