"""Offline: case folders, the inbox of open asks, answers. Run: python3 -m unittest discover -s tests"""
import importlib.util
import json
import pathlib
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("vera_cases", ROOT / "__init__.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class CasesTest(unittest.TestCase):
    def setUp(self):
        self.mod = load()
        self.tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def write(self, case, state):
        d = self.root / "cases" / case
        d.mkdir(parents=True, exist_ok=True)
        (d / "state.json").write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")

    def test_list_and_answer_closes_ask(self):
        self.write("scout", {"title": "Скаут", "updated": 2, "numbers": [{"label": "собрано", "value": 248}],
                             "asks": [{"id": "a1", "text": "2 заказа", "choices": ["смотреть", "мимо"]}]})
        self.write("vera-dev", {"title": "Развитие Веры", "updated": 5, "asks": []})
        r = self.mod.list_cases(root=self.root)
        self.assertEqual([c["id"] for c in r["cases"]], ["vera-dev", "scout"])
        self.assertEqual(r["cases"][1]["asks"][0]["choices"], ["смотреть", "мимо"])
        self.assertFalse(self.mod.answer({"case": "scout", "ask": "a1", "choice": "удалить"}, root=self.root)["ok"])
        self.assertTrue(self.mod.answer({"case": "scout", "ask": "a1", "choice": "мимо"}, root=self.root, now=10)["ok"])
        self.assertEqual(self.mod.list_cases(root=self.root)["cases"][1]["asks"], [])
        self.assertFalse(self.mod.answer({"case": "scout", "ask": "a1", "choice": "мимо"}, root=self.root)["ok"])
        line = json.loads((self.root / "cases/scout/answers.jsonl").read_text(encoding="utf-8"))
        self.assertEqual(line, {"t": 10, "ask": "a1", "choice": "мимо", "text": "2 заказа"})
        recent = self.mod.list_cases(root=self.root)["cases"][1]["answers"]
        self.assertEqual((recent[0]["choice"], recent[0]["text"], recent[0]["result"]), ("мимо", "2 заказа", None))

    def test_ask_fields_and_results(self):
        self.write("scout", {"title": "Скаут", "results": {"a0": "отмечено «мимо» в базе"},
                             "asks": [{"id": "a1", "text": "Bitrix24", "why": "твой стек", "url": "https://fl.ru/x",
                                       "choices": ["интересно", "мимо"], "next": {"мимо": "уберу из выдачи"}},
                                      {"id": "a2", "text": "x", "url": "javascript:alert(1)"}]})
        d = self.root / "cases" / "scout"
        (d / "answers.jsonl").write_text('{"t": 1, "ask": "a0", "choice": "мимо", "text": "старое"}\n', encoding="utf-8")
        c = self.mod.list_cases(root=self.root)["cases"][0]
        self.assertEqual((c["asks"][0]["why"], c["asks"][0]["url"], c["asks"][0]["next"]), ("твой стек", "https://fl.ru/x", {"мимо": "уберу из выдачи"}))
        self.assertIsNone(c["asks"][1]["url"])
        self.assertEqual(c["answers"][0]["result"], "отмечено «мимо» в базе")

    def test_bad_names_and_broken_state(self):
        self.write("ok", {"title": "Дело"})
        (self.root / "cases" / "broken").mkdir()
        (self.root / "cases" / "broken" / "state.json").write_text("{", encoding="utf-8")
        self.assertEqual([c["id"] for c in self.mod.list_cases(root=self.root)["cases"]], ["ok"])
        self.assertFalse(self.mod.answer({"case": "../x", "ask": "a", "choice": ""}, root=self.root)["ok"])

    def test_report_and_heard(self):
        self.write("utro", {"title": "Утро", "report": {"id": "2026-12-01", "t": 100, "say": "Встреч нет.",
                                                         "text": "📅 встреч нет\n📬 писем нет", "important": True}})
        r = self.mod.list_cases(root=self.root)["cases"][0]["report"]
        self.assertEqual((r["id"], r["say"], r["important"], r["heard"]), ("2026-12-01", "Встреч нет.", True, False))
        self.assertFalse(self.mod.heard({"case": "utro", "report": "2026-11-30"}, root=self.root)["ok"])
        self.assertTrue(self.mod.heard({"case": "utro", "report": "2026-12-01", "how": "voice"}, root=self.root, now=5)["ok"])
        self.assertTrue(self.mod.heard({"case": "utro", "report": "2026-12-01"}, root=self.root)["ok"])   # once
        lines = (self.root / "cases/utro/heard.jsonl").read_text(encoding="utf-8").splitlines()
        self.assertEqual([json.loads(l) for l in lines], [{"t": 5, "report": "2026-12-01", "how": "voice"}])
        self.assertTrue(self.mod.list_cases(root=self.root)["cases"][0]["report"]["heard"])
        # The next run's report is new again.
        self.write("utro", {"title": "Утро", "report": {"id": "2026-12-02", "say": "Одна встреча."}})
        r = self.mod.list_cases(root=self.root)["cases"][0]["report"]
        self.assertEqual((r["heard"], r["text"], r["t"], r["important"]), (False, None, None, False))

    def test_today_meetings(self):
        self.write("utro", {"title": "Утро", "today": [
            {"start": "2026-12-03T16:00:00+07:00", "end": "2026-12-03T16:30:00+07:00", "title": "Интро-созвон с компанией",
             "where": "Google Meet", "url": "https://meet.google.com/abc"},
            {"start": 1796200000, "title": "Раньше", "url": "javascript:alert(1)"},
            {"start": "2026-12-03T10:00:00", "title": "без пояса — неизвестно когда"},
            {"title": "без времени"}, "мусор"]})
        today = self.mod.list_cases(root=self.root)["cases"][0]["today"]
        self.assertEqual([e["title"] for e in today], ["Раньше", "Интро-созвон с компанией"])
        self.assertIsNone(today[0]["url"])
        self.assertEqual(today[1]["end"] - today[1]["start"], 1800)
        self.assertEqual(today[1]["url"], "https://meet.google.com/abc")

    def test_report_without_phrase_is_none(self):
        self.write("hh", {"title": "hh", "report": {"id": "x", "say": "  ", "text": "ничего не нашла"}})
        self.write("dn", {"title": "Дневник", "report": "строка"})
        cases = self.mod.list_cases(root=self.root)["cases"]
        self.assertEqual([c["report"] for c in cases], [None, None])
        self.assertFalse(self.mod.heard({"case": "hh", "report": "x"}, root=self.root)["ok"])


    def test_own_reply_only_where_asked(self):
        self.write("c", {"title": "C", "asks": [{"id": "a1", "text": "q", "choices": ["да"], "reply": "что поправить"},
                                               {"id": "a2", "text": "q2", "choices": ["да"]}]})
        listed = self.mod.list_cases(root=self.root)["cases"][0]["asks"]
        self.assertEqual(listed[0]["reply"], "что поправить")
        self.assertIsNone(listed[1]["reply"])
        self.assertFalse(self.mod.answer({"case": "c", "ask": "a2", "reply": "моё"}, root=self.root)["ok"])
        self.assertTrue(self.mod.answer({"case": "c", "ask": "a1", "reply": "  короче, без цифр  "}, root=self.root)["ok"])
        line = json.loads((self.root / "cases" / "c" / "answers.jsonl").read_text().splitlines()[0])
        self.assertEqual((line["choice"], line["reply"]), ("свой ответ", "короче, без цифр"))


    def press(self, case, ask, choice, t, reply=None):
        e = {"t": t, "ask": ask, "choice": choice, "text": "вопрос " + ask}
        if reply:
            e["reply"] = reply
        with (self.root / "cases" / case / "answers.jsonl").open("a", encoding="utf-8") as fh:
            fh.write(json.dumps(e, ensure_ascii=False) + "\n")

    def test_reminder_only_for_veras_own_cases_without_result(self):
        self.write("microaudit", {"title": "Микроаудит", "executor": "Вера · пилот", "results": {"done": "сделала"},
                                  "asks": [{"id": "price", "text": "Цена?", "choices": ["250 $", "200 $"],
                                            "next": {"200 $": "зафиксирую 200 $"}}]})
        self.write("scout", {"title": "Скаут", "executor": "крон Hermes · 9:00", "asks": []})
        self.press("microaudit", "price", "200 $", 1000)
        self.press("microaudit", "done", "да", 1000)
        self.press("scout", "s1", "отклик", 1000)
        note = self.mod.reminder(self.root, 2000)
        self.assertIn("cases/microaudit", note)
        self.assertIn("обещано: зафиксирую 200 $", note)
        self.assertNotIn("scout", note)
        self.assertNotIn("done", note)
        # Once an hour per press, then again; a result ends it.
        self.assertIsNone(self.mod.reminder(self.root, 2100))
        self.assertIsNotNone(self.mod.reminder(self.root, 2000 + 3600))
        self.write("microaudit", {"title": "Микроаудит", "executor": "Вера · пилот", "results": {"price": "200 $", "done": "да"}})
        self.assertIsNone(self.mod.reminder(self.root, 2000 + 7200))

    def test_reminder_skips_old_presses_crons_and_subagents(self):
        self.write("video", {"title": "Видео", "executor": "Вера · по разговору"})
        self.press("video", "v1", "свой ответ", 0, reply="переделай сцену 3")
        self.assertIsNone(self.mod.reminder(self.root, 8 * 86400))
        import os
        import time
        self.press("video", "v2", "свой ответ", time.time() - 60, reply="переделай сцену 3")
        os.environ["VERA_DATA"] = str(self.root)
        try:
            self.assertIsNone(self.mod.pre_llm_call(session_id="c", platform="cron"))
            self.assertIsNone(self.mod.pre_llm_call(session_id="s", platform="telegram", parent_session_id="p"))
            r = self.mod.pre_llm_call(session_id="t", platform="telegram")
            self.assertIn("«переделай сцену 3»", r["context"])
        finally:
            del os.environ["VERA_DATA"]


if __name__ == "__main__":
    unittest.main()
