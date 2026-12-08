"""vera-otkliki.py: the case «Отклики» — modes «Вера может сама» / «только ты», her filing and its failure."""
import importlib.util
import json
import os
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent


def load(data: Path):
    os.environ["VERA_DATA"] = str(data)
    os.environ["SCOUT_DIR"] = str(data / "scout")
    spec = importlib.util.spec_from_file_location("otkliki", HERE / "vera-otkliki.py")
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


class Otkliki(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.data = Path(self.tmp.name)
        q = self.data / "cases" / "scout" / "к-отклику.jsonl"
        q.parent.mkdir(parents=True)
        rows = [{"id": 1, "title": "Python на hh", "url": "https://hh.ru/vacancy/1", "source": "hh.ru",
                 "cost": "бесплатно (своё резюме)", "company": "А"},
                {"id": 2, "title": "Бот в канале", "url": "https://t.me/example_jobs/9", "source": "TG: freelance.tg"},
                {"id": 3, "title": "Платный на FL", "url": "https://www.fl.ru/projects/3", "source": "FL.ru",
                 "cost": "платно (~150 ₽)"}]
        q.write_text("\n".join(json.dumps(r, ensure_ascii=False) for r in rows), encoding="utf-8")
        self.m = load(self.data)
        for i in ("1", "2", "3"):
            self.m.put(i, "Сделаю вам это под вашу задачу, вот мой опыт и вопрос, когда удобно созвониться?", now=100)

    def tearDown(self):
        self.tmp.cleanup()

    def state(self):
        return json.loads((self.data / "cases" / "otkliki" / "state.json").read_text(encoding="utf-8"))

    def press(self, oid, choice, ask=None, t=None, reply=None):
        e = {"t": t or 200 + int(oid), "ask": ask or f"otklik-{oid}", "choice": choice}
        if reply:
            e["reply"] = reply
        with open(self.data / "cases" / "otkliki" / "answers.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(e, ensure_ascii=False) + "\n")

    def asks(self):
        return {a["id"]: a for a in self.state()["asks"]}

    def test_modes(self):
        asks = {a["id"]: a for a in self.state()["asks"]}
        self.assertEqual(asks["otklik-1"]["choices"][0], "отправь сама")
        self.assertTrue(asks["otklik-1"]["text"].startswith("Вера может сама"))
        for i in ("2", "3"):
            self.assertEqual(asks[f"otklik-{i}"]["choices"][0], "отправил")
            self.assertIn("только ты", asks[f"otklik-{i}"]["detail"])
        self.assertIn("Telegram", asks["otklik-2"]["detail"])
        self.assertIn("платный", asks["otklik-3"]["detail"])

    def test_she_files(self):
        applied = []
        self.press("1", "отправь сама")
        self.m.sync(now=300)
        self.assertEqual([w["id"] for w in self.m.due() if w["do"] == "send"], ["1"])
        self.m.mark("1", "sent", now=400, applied=applied.append)
        self.assertEqual(len(applied), 1)
        self.assertEqual(self.m.due(), [])
        self.assertIn("подала Вера", self.state()["items"][0]["note"])

    def test_she_cannot(self):
        self.press("1", "отправь сама")
        self.m.sync(now=300)
        self.m.mark("1", "failed", "нужна капча", now=400)
        # Back to him under a new ask id: «Дела» hide the answered «otklik-1» for good.
        ask = next(a for a in self.state()["asks"] if a["id"] == "otklik-1-r2")
        self.assertEqual(ask["choices"][0], "отправил")
        self.assertIn("капча", ask["detail"])
        with self.assertRaises(SystemExit):
            self.m.mark("2", "sent")      # not hers to file

    def test_fix_wakes(self):
        self.press("2", "поправь")
        self.m.sync(now=300)
        self.assertEqual([w["do"] for w in self.m.due()], ["fix"])


    def test_rewritten_card_comes_back_under_new_id(self):
        self.press("2", "поправь", reply="короче")
        self.m.sync(now=300)
        self.assertNotIn("otklik-2", self.asks())
        self.m.put("2", "Короче: сделаю бота за два дня, вот похожий, когда удобно обсудить задачу подробнее?", now=400)
        self.assertIn("otklik-2-r2", self.asks())
        self.assertEqual(self.state()["results"]["otklik-2"], "перепишу: короче")
        self.press("2", "отправил", ask="otklik-2-r2", t=500)
        self.m.sync(now=600, applied=[].append)
        self.assertNotIn("otklik-2-r2", self.asks())
        self.assertIn("отправлен", self.state()["results"]["otklik-2-r2"])

    def test_her_doubt_is_his_call(self):
        self.m.skip("3", "не мой профиль: вёрстка", now=150)
        ask = self.asks()["otklik-3-r2"] if "otklik-3-r2" in self.asks() else self.asks()["otklik-3"]
        self.assertEqual(ask["choices"], ["всё равно пиши", "согласен"])
        self.assertIn("вёрстка", ask["why"])
        self.press("3", "всё равно пиши", ask=ask["id"], t=300)
        self.m.sync(now=310)
        fix = [w for w in self.m.due() if w["do"] == "fix"]
        self.assertEqual([w["id"] for w in fix], [3])
        self.assertIn("настаивает", fix[0]["fix"])
        # She doubts again; he agrees this time.
        self.m.skip("3", "заказ закрыт", now=320)
        again = next(a for a in self.state()["asks"] if a["text"].startswith("Вера не стала"))
        self.assertNotEqual(again["id"], ask["id"])
        self.press("3", "согласен", ask=again["id"], t=400)
        self.m.sync(now=410)
        self.assertFalse(any(a["text"].startswith("Вера не стала") for a in self.state()["asks"]))
        self.assertIn("согласен", self.state()["results"][again["id"]])


if __name__ == "__main__":
    unittest.main()
