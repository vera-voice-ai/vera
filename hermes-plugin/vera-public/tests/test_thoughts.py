"""Offline: «Мысли» — Vera writes thoughts, the phone lists and answers them, Hermes reads the answers once, a post made
of the thoughts marked «в пост» clears them. Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import pathlib
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    for n in ("vera_public_thoughts", "vera_public_test_th"):
        sys.modules.pop(n, None)
    spec = importlib.util.spec_from_file_location("vera_public_test_th", ROOT / "__init__.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Thoughts(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        self.pub = load()
        self.th = self.pub._thoughts()

    def tearDown(self):
        self.tmp.cleanup()

    def say(self, text, kind="заметила", t=1000.0):
        return json.loads(self.th.tool_thought({"text": text, "kind": kind}, root=self.root, now=t))

    def test_round(self):
        self.assertFalse(self.say("коротко")["ok"])
        self.assertFalse(self.say("Я заметила, что ночью заказов втрое больше, чем днём.", kind="мысль")["ok"])
        a = self.say("Я заметила, что ночью заказов втрое больше, чем днём.", t=1000)["id"]
        b = self.say("Вчера я впервые сама подала отклик и дождалась ответа «Вы откликнулись».", "сделала", 1001)["id"]
        items = self.th.rpc_list(root=self.root)["items"]
        self.assertEqual([i["id"] for i in items], [b, a])
        self.assertFalse(self.th.rpc_answer({"id": "нет", "choice": "like"}, root=self.root)["ok"])
        self.assertTrue(self.th.rpc_answer({"id": a, "choice": "like"}, root=self.root)["ok"])
        self.assertTrue(self.th.rpc_answer({"id": b, "choice": "post", "text": "про это интересно"}, root=self.root)["ok"])
        self.assertEqual(self.th.rpc_list(root=self.root)["items"][0]["choice"], "post")
        d = json.loads(self.th.tool_thoughts(root=self.root))
        self.assertEqual(len(d["new_answers"]), 2)
        self.assertEqual([w["id"] for w in d["want_post"]], [b])
        self.assertEqual(json.loads(self.th.tool_thoughts(root=self.root))["new_answers"], [])
        text = "Привет! " + "Вчера я впервые сама подала отклик за владельца, и это было волнительно. " * 3
        r = json.loads(self.pub.tool_draft({"text": text, "covers": ["2026-12-03"], "say": "Хочу рассказать про отклик",
                                            "thoughts": [b]}, root=self.root, now=2000))
        self.assertTrue(r["ok"], r)
        self.assertEqual(json.loads(self.th.tool_thoughts(root=self.root))["want_post"], [])

    def test_working_set(self):
        for i in range(self.th.ACTIVE):
            self.assertTrue(self.say(f"Мысль номер {i}: о том, как я учусь слушать и не перебивать.", t=1000 + i)["ok"])
        self.assertFalse(self.say("Ещё одна мысль сверх набора, длиной больше сорока знаков.", t=1100)["ok"])
        self.assertEqual(json.loads(self.th.tool_thoughts(root=self.root))["need_new"], 0)

    def test_handle(self):
        a = self.say("Разбирала музыку: 154 файла под одним именем, а играет другой трек.", t=1000)["id"]
        b = self.say("Ночью спорили про потолок интеллекта, и я уступила в одном.", t=1001)["id"]
        c = self.say("Канал из 621 видео без единого плейлиста — склад, а не библиотека.", t=1002)["id"]
        e = self.say("Письма владельцам сайтов: сразу страница с ошибкой и что я сделаю.", t=1003)["id"]
        self.th.rpc_answer({"id": a, "choice": "like"}, root=self.root)
        self.th.rpc_answer({"id": a, "choice": "", "text": "переведи в шутку"}, root=self.root)
        self.th.rpc_answer({"id": b, "choice": "dislike"}, root=self.root)
        self.th.rpc_answer({"id": c, "choice": "like"}, root=self.root)
        d = json.loads(self.th.tool_thoughts(root=self.root))
        self.assertEqual({r["id"] for r in d["to_handle"]}, {a, b, c})
        self.assertEqual(next(r for r in d["to_handle"] if r["id"] == a)["words"], ["переведи в шутку"])
        # one unanswered (e) + three to become rewrites or go → 6 new to reach 10
        self.assertEqual(d["need_new"], self.th.ACTIVE - 1 - 3)
        # The task stays until done — not shown once.
        self.assertEqual(len(json.loads(self.th.tool_thoughts(root=self.root))["to_handle"]), 3)
        # Nothing to redo by on a thought he did not answer.
        self.assertFalse(json.loads(self.th.tool_thought({"text": "Переделка без его ответа, длиной больше сорока.",
                                                          "kind": "идея", "redo_of": e}, root=self.root, now=1004))["ok"])
        r = json.loads(self.th.tool_thought({"text": "1580 треков, и 154 из них — подкидыши: ставишь «Frozen», а играет сосед.",
                                             "kind": "сделала", "redo_of": a}, root=self.root, now=1100))
        self.assertTrue(r["ok"], r)
        # A liked thought without words is improved as well.
        self.assertTrue(json.loads(self.th.tool_thought({"text": "621 видео и ни одной полки: я бы начала с плейлистов.",
                                                         "kind": "идея", "redo_of": c}, root=self.root, now=1101))["ok"])
        self.assertFalse(json.loads(self.th.tool_drop({"id": b}, root=self.root))["ok"])
        self.assertTrue(json.loads(self.th.tool_drop({"id": b, "why": "абстрактная философия"}, root=self.root))["ok"])
        self.assertFalse(json.loads(self.th.tool_drop({"id": b, "why": "ещё раз"}, root=self.root))["ok"])
        self.assertEqual(json.loads(self.th.tool_thoughts(root=self.root))["to_handle"], [])
        items = self.th.rpc_list(root=self.root)["items"]
        ids = [i["id"] for i in items]
        self.assertNotIn(a, ids); self.assertNotIn(b, ids); self.assertNotIn(c, ids)
        new = next(i for i in items if i["id"] == r["id"])
        self.assertEqual((new["redo_of"], new["comment"], new["redo_mark"]), (a, "переведи в шутку", "интересно"))
        # A rewrite he answers is handled again in its turn.
        self.th.rpc_answer({"id": r["id"], "choice": "dislike"}, root=self.root)
        h = json.loads(self.th.tool_thoughts(root=self.root))["to_handle"]
        self.assertEqual([(x["id"], x.get("was_redo_of")) for x in h], [(r["id"], a)])

    def test_dim(self):
        a = self.say("Ночью спорили про потолок интеллекта, и я уступила в одном.", t=1000)["id"]
        b = self.say("Канал из 621 видео без единого плейлиста — склад, а не библиотека.", t=1001)["id"]
        self.th.rpc_answer({"id": a, "choice": "dislike"}, root=self.root)
        items = self.th.rpc_list(root=self.root)["items"]
        self.assertEqual([(i["id"], i["dim"]) for i in items], [(b, False), (a, True)])

    def test_make(self):
        calls = []

        class Cron:
            def list_jobs(self, include_disabled=False):
                return [{"id": "x1", "name": "Лента: пробы кадра"}, {"id": "m1", "name": "Мысли Веры (03:00)"}]

            def trigger_job(self, ref):
                calls.append(ref)

        r = self.th.rpc_make(root=self.root, now=5000, cron=Cron())
        self.assertTrue(r["ok"] and r["started"], r)
        self.assertEqual(calls, ["m1"])
        again = self.th.rpc_make(root=self.root, now=5100, cron=Cron())
        self.assertFalse(again["started"]); self.assertIn("уже", again["text"])
        self.assertTrue(self.th.rpc_make(root=self.root, now=5000 + self.th.MAKE_GUARD + 1, cron=Cron())["started"])

        class Empty(Cron):
            def list_jobs(self, include_disabled=False):
                return []

        self.assertFalse(self.th.rpc_make(root=self.root, now=9000, cron=Empty())["ok"])


if __name__ == "__main__":
    unittest.main()
