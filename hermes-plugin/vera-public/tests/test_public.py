"""Offline: the private check, a draft into the case, the owner's press → published once, ideas to the summary at most
weekly. No network: Telegram is a stub. Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
POST = ("Привет! Вчера я разобрала сорок вакансий и нашла три, где ждут именно таких, как мой человек.\n\n"
        "В свободное время я училась резать короткие ролики: склеила первый черновик за семь минут.")


def load():
    spec = importlib.util.spec_from_file_location("vera_public", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class PublicTest(unittest.TestCase):
    def setUp(self):
        self.m = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)
        pub = self.root / "public"
        pub.mkdir()
        (pub / "config.json").write_text(json.dumps({"telegram_chat": "@vera_test", "site_url": "https://vera-ai.example.space"}))
        (pub / "never.txt").write_text("# личное\nСамара\nПетров\n")
        self.sent = []

    def tearDown(self):
        self.tmp.cleanup()

    def tg(self, chat, text):
        self.sent.append((chat, text))
        return "ok"

    def state(self):
        return json.loads((self.root / "cases" / "public" / "state.json").read_text())

    def draft(self, now=1000.0, text=POST):
        return json.loads(self.m.tool_draft({"text": text, "covers": ["2026-12-02"], "say": "Хочу опубликовать про вчера"},
                                            root=self.root, now=now))

    def press(self, ask, choice, t):
        with (self.root / "cases" / "public" / "answers.jsonl").open("a") as fh:
            fh.write(json.dumps({"t": t, "ask": ask, "choice": choice}, ensure_ascii=False) + "\n")

    def test_private_is_caught(self):
        self.assertTrue(self.m.private_hits("Вчера в Самаре было жарко", self.root))   # the word in another case
        self.assertTrue(self.m.private_hits("Спросила Петрова", self.root))
        hits = self.m.private_hits("Живу в самара, пиши на a@b.ru или +7 912 345 67 89, код в /home/vera, сайт foo.com", self.root)
        kinds = " ".join(hits)
        for k in ("Самара", "почта", "телефон", "путь", "foo.com"):
            self.assertIn(k, kinds)
        self.assertEqual(self.m.private_hits("Подробнее на https://vera-ai.example.space/p/1.html", self.root), [])
        r = self.draft(text=POST + " Привет из Самара!")
        self.assertFalse(r["ok"])
        self.assertTrue(r["hits"])

    def test_draft_waits_and_publishes_once_on_press(self):
        r = self.draft()
        self.assertTrue(r["ok"])
        st = self.state()
        ask = st["asks"][0]
        self.assertEqual(ask["choices"], ["публикуй", "поправь", "не надо"])
        self.assertEqual(ask["why"], POST)          # the owner reads the whole post before the button
        self.assertIn("Хочу опубликовать", st["report"]["say"])
        self.assertEqual(self.m.process(self.root, telegram=self.tg, now=1100), 0)
        self.assertEqual(self.sent, [])             # nothing goes out without his press
        self.press(ask["id"], "публикуй", 1200)
        self.m.process(self.root, telegram=self.tg, now=1300)
        self.m.process(self.root, telegram=self.tg, now=1400)
        self.assertEqual(self.sent, [("@vera_test", POST)])
        site = self.root / "public" / "site"
        self.assertIn("сорок вакансий", (site / "index.html").read_text())
        self.assertIn("сорок вакансий", (site / "diary" / "index.html").read_text())
        page = next((site / "p").glob("*.html")).read_text()
        self.assertIn("сорок вакансий", page)
        self.assertIn("https://t.me/vera_test", page)          # the channel from config, on every page
        self.assertTrue((site / "assets" / "style.css").is_file())
        self.assertIn("<pubDate>", (site / "feed.xml").read_text())
        st = self.state()
        self.assertEqual(st["asks"], [])
        self.assertNotIn("report", st)
        self.assertIn("в канале", st["results"][ask["id"]])

    def test_site_before_the_first_post(self):
        self.m.build_site(self.root)
        home = (self.root / "public" / "site" / "index.html").read_text()
        self.assertIn("Привет, я Вера.", home)
        self.assertIn("Первую запись", home)
        self.assertNotIn("draft", home)

    def test_fix_and_drop_and_expiry(self):
        self.draft(now=1000)
        pid = self.state()["asks"][0]["id"]
        self.press(pid, "поправь", 1100)
        self.m.process(self.root, telegram=self.tg, now=1200)
        status = json.loads(self.m.tool_status({}, root=self.root))
        self.assertEqual(status["posts"][-1]["status"], "fix")
        self.draft(now=5000)
        self.m.process(self.root, telegram=self.tg, now=5000 + 21 * 3600)
        posts = json.loads(self.m.tool_status({}, root=self.root))["posts"]
        # The new draft replaced the one sent back for a fix; unanswered for 20 h, it went stale.
        self.assertEqual(sorted(p["status"] for p in posts), ["expired", "replaced"])
        self.assertEqual(self.sent, [])

    def test_own_words_on_a_draft_are_the_fix(self):
        self.draft(now=1000)
        ask = self.state()["asks"][0]
        self.assertTrue(ask["reply"])
        with (self.root / "cases" / "public" / "answers.jsonl").open("a") as fh:
            fh.write(json.dumps({"t": 1100, "ask": ask["id"], "choice": "свой ответ", "reply": "без холодных писем"}, ensure_ascii=False) + "\n")
        self.m.process(self.root, telegram=self.tg, now=1200)
        post = json.loads(self.m.tool_status({}, root=self.root))["posts"][-1]
        self.assertEqual((post["status"], post["fix"]), ("fix", "без холодных писем"))
        self.assertEqual(self.sent, [])

    def test_idea_reaches_summary_at_most_weekly(self):
        r1 = json.loads(self.m.tool_idea({"text": "Завести сайт-дневник", "why": "у меня будет свой дом", "say": "А ещё я думаю…", "tell": True},
                                         root=self.root, now=1000))
        r2 = json.loads(self.m.tool_idea({"text": "Шортсы без участия владельца", "why": "сама", "say": "А ещё…", "tell": True},
                                         root=self.root, now=2000))
        self.assertTrue(r1["told"])
        self.assertFalse(r2["told"])
        st = self.state()
        self.assertEqual(len(st["asks"]), 2)
        self.assertEqual(st["asks"][0]["choices"], ["делаем", "позже", "нет"])
        self.assertIn("А ещё я думаю", st["report"]["say"])
        self.press(st["asks"][0]["id"], "делаем", 2100)
        self.m.process(self.root, telegram=self.tg, now=2200)
        ideas = json.loads(self.m.tool_status({}, root=self.root))["ideas"]
        self.assertEqual(ideas[0]["answer"], "делаем")
        r3 = json.loads(self.m.tool_idea({"text": "Третья", "why": "w", "say": "А ещё", "tell": True}, root=self.root, now=1000 + 8 * 86400))
        self.assertTrue(r3["told"])


if __name__ == "__main__":
    unittest.main()
