"""look_run.py without a game: how it packs the runs, what it takes for a person's input, what a stopped run still sends."""
import os
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import look_run  # noqa: E402


class Fake:
    def __init__(self):
        self.calls = []

    def keybd_event(self, vk, scan, flags, extra):
        self.calls.append((vk, flags))

    def mouse_event(self, flags, *rest):
        self.calls.append(("mouse", flags))

    def SetCursorPos(self, x, y):  # noqa: N802
        self.calls.append((x, y))


class Runs(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.state = look_run.State(pathlib.Path(self.dir.name))

    def test_fit(self):
        left = look_run.runs_left(self.state)
        steps = [(r["kind"], s) for r in left for s in r["steps"]]
        self.assertEqual(len(steps), len(set(steps)))
        self.assertEqual(set(steps), set(look_run.CHECK_OF))
        for r in left:
            self.assertLessEqual(r["seconds"] + self.state.start_s(r["mods"]) + look_run.END_S, look_run.MOST_S, r["steps"])
        kinds = [r["kind"] for r in left]
        self.assertEqual(kinds, sorted(kinds, reverse=True))  # pictures before mouse
        self.assertEqual(left[-1]["steps"], ["acc_windows_a_victory"])

    def test_seconds_known(self):
        self.assertEqual({s for _k, s in look_run.CHECK_OF} - set(look_run.load(look_run.SECONDS, {})), set())

    def test_goes_on(self):
        first = look_run.runs_left(self.state)[0]["steps"]
        for s in first:
            self.state.done[s] = {}
        self.state.save()
        again = look_run.State(self.state.path.parent)
        self.assertFalse(set(first) & {s for r in look_run.runs_left(again) for s in r["steps"]})

    def test_groups_stay_whole(self):
        self.state.done["acc_trains_stop_lights_night"] = {}  # "blink" needs the train "night" waited for
        run = next(r for r in look_run.runs_left(self.state) if "acc_trains_stop_lights_blink" in r["steps"])
        self.assertIn("acc_trains_stop_lights_night", run["steps"])

    def test_gives_up(self):
        self.state.tries["acc_windows_a_victory"] = look_run.TRIES
        self.assertNotIn("acc_windows_a_victory", look_run.runs_left(self.state)[-1]["steps"])


@unittest.skipUnless(os.name == "nt", "Windows' clock")
class Input(unittest.TestCase):
    def setUp(self):
        self.user = Fake()
        self.hands = look_run.Hands(self.user)

    def test_whose(self):
        self.assertFalse(self.hands.ours(look_run.now_tick()))
        self.hands.SetCursorPos(1, 2)
        self.assertTrue(self.hands.ours(look_run.now_tick()))
        self.assertFalse(self.hands.ours(look_run.now_tick() + 500))

    def test_stopped(self):
        self.hands.keybd_event(0x11, 0, 0, 0)
        self.hands.stopped.set()
        for press in (lambda: self.hands.keybd_event(0x41, 0, 0, 0), lambda: self.hands.mouse_event(0x0002, 0, 0, 0, 0),
                      lambda: self.hands.SetCursorPos(1, 1)):
            self.assertRaises(look_run.Stopped, press)
        self.hands.mouse_event(0x0004, 0, 0, 0, 0)
        self.hands.let_go()
        self.assertEqual(self.user.calls, [(0x11, 0), ("mouse", 0x0004), (0x11, 2)])


if __name__ == "__main__":
    unittest.main()
