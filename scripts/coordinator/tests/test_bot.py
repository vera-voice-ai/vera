import importlib.util
import os
import pathlib
import tempfile
import unittest

HERE = pathlib.Path(__file__).resolve().parents[1]


def load():
    spec = importlib.util.spec_from_file_location("coordinator_bot", HERE / "bot.py")
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


ME = {"id": 900, "username": "example_coordinator_bot"}
CFG = {"chat_id": -100, "owner_id": 7}


def msg(frm, text, chat=-100, bot=False, reply_from=None, mid=1):
    m = {"message_id": mid, "date": 0, "chat": {"id": chat}, "text": text,
         "from": {"id": frm, "is_bot": bot, "username": "u%d" % frm}}
    if reply_from:
        m["reply_to_message"] = {"message_id": 0, "from": {"id": reply_from}}
    return m


class WakeTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        os.environ["VERA_DATA_ROOT"] = self.tmp.name
        self.bot = load()

    def tearDown(self):
        os.environ.pop("VERA_DATA_ROOT", None)
        self.tmp.cleanup()

    def wakes(self, m, state):
        return self.bot.wakes(self.bot.entry(m), CFG, ME, state)

    def test_owner_wakes_only_by_mention_or_reply(self):
        st = {}
        self.assertFalse(self.wakes(msg(7, "Вера, нарисуй кота"), st))
        self.assertTrue(self.wakes(msg(7, "@Example_Coordinator_Bot проверь её"), st))
        self.assertTrue(self.wakes(msg(7, "да", reply_from=900), st))

    def test_owner_in_private_always_wakes_and_strangers_never(self):
        st = {}
        self.assertTrue(self.wakes(msg(7, "привет", chat=7), st))
        self.assertFalse(self.wakes(msg(8, "@example_coordinator_bot привет"), st))
        self.assertFalse(self.wakes(msg(8, "@example_coordinator_bot привет", chat=-5), st))

    def test_bot_talk_stops_after_hops_until_the_owner_speaks(self):
        st = {}
        for _ in range(self.bot.MAX_BOT_HOPS):
            self.assertTrue(self.wakes(msg(555, "готово", bot=True, reply_from=900), st))
        self.assertFalse(self.wakes(msg(555, "ещё", bot=True, reply_from=900), st))
        self.wakes(msg(7, "ну как?"), st)
        self.assertTrue(self.wakes(msg(555, "вот", bot=True, reply_from=900), st))

    def test_own_messages_never_wake(self):
        self.assertFalse(self.wakes(msg(900, "@example_coordinator_bot"), {}))

    def test_long_answer_splits_on_lines(self):
        text = ("строка\n" * 1000).strip()
        parts = self.bot.chunks(text, 100)
        self.assertTrue(all(len(p) <= 100 for p in parts))
        self.assertEqual("\n".join(parts).count("строка"), 1000)


if __name__ == "__main__":
    unittest.main()
