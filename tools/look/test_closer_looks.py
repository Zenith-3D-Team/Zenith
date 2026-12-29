"""closer_looks.py without a game: the points name steps that exist, nothing is asked twice, the name is painted over, the measures
read what they should from made-up pictures."""
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import threading
import time
import types
import unittest
import unittest.mock

import numpy as np
from PIL import Image

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "ui_reference")]
import closer_looks  # noqa: E402
import closer_points  # noqa: E402
import look_measures  # noqa: E402
import look_run  # noqa: E402
import owner_game  # noqa: E402
import planet_nauvis  # noqa: E402


class Points(unittest.TestCase):
    def test_every_step_known_and_once(self):
        steps = [s for p in closer_looks.all_points() for s in p.steps]
        self.assertEqual(len(steps), len(set(steps)))
        self.assertEqual(set(steps), set(closer_looks.KIND))
        self.assertEqual(closer_points.FACTORIO_ONLY - set(closer_looks.KIND), set())

    def test_points_are_whole(self):
        ids = [p.id for p in closer_looks.all_points()]
        self.assertEqual(len(ids), len(set(ids)))
        for p in closer_points.POINTS:
            self.assertTrue(p.question.endswith((".", "?", ")")), p.id)
            self.assertTrue(p.steps or p.person, p.id)
            if p.measure:
                self.assertTrue(callable(getattr(look_measures, p.measure)), p.id)
            for _args, names in p.variants.values():
                self.assertEqual(set(names) - set(closer_looks.KIND), set(), p.id)

    def test_what_decides_comes_first(self):
        hangs = [bool(p.decides) for p in closer_points.POINTS]
        self.assertEqual(hangs, sorted(hangs, reverse=True))

    def test_runs_hold_every_step(self):
        points = closer_looks.all_points()
        runs = closer_looks.runs_for(points, look_run.State(pathlib.Path("no such folder")))
        self.assertEqual(sorted(s for r in runs for s in r["steps"]), sorted(closer_looks.FULL.values()))
        one = closer_looks.runs_for([p for p in points if p.id == "red-button"], look_run.State(pathlib.Path("no such folder")))
        self.assertEqual([r["steps"] for r in one], [["acc_windows_a_queue_hover", "acc_windows_a_queue_clicks"]])

    def test_switches_exist(self):
        text = (closer_looks.REPO / "client/scripts/switches.gd").read_text(encoding="utf-8")
        for p in closer_points.POINTS:
            for args, _names in p.variants.values():
                for a in args:
                    if a not in closer_points.PACKS:
                        self.assertIn(f'"{a.split("=")[0]}"', text)


class Name(unittest.TestCase):
    def test_painted_over(self):
        with tempfile.TemporaryDirectory() as d:
            path = pathlib.Path(d) / "a.png"
            Image.new("RGB", (1920, 1080), (255, 255, 255)).save(path)
            state = {"controller": "remote", "at": [100, 50], "character_at": [90, 50], "zoom": 0.5}
            spots = look_run.name_spots([{"before": {"controller": "character", "at": [0, 0]}}, {"now": state}])
            self.assertEqual(spots, [(800.0, 540.0)])
            look_run.hide_name(path, 1.0, spots)
            with Image.open(path) as im:
                self.assertEqual({im.getpixel(p) for p in ((1800, 260), (800, 540), (1700, 400))}, {(48, 48, 48)})
                self.assertEqual({im.getpixel(p) for p in ((960, 300), (1800, 60), (1500, 260))}, {(255, 255, 255)})


class Measures(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        self.addCleanup(self.dir.cleanup)
        self.root = pathlib.Path(self.dir.name)

    def steps(self, step, pictures=(), **more):
        (self.root / "X-1").mkdir(exist_ok=True)
        for name, a in pictures:
            Image.fromarray(a.astype(np.uint8)).save(self.root / "X-1" / f"{name}.png")
        return look_measures.Steps(self.root, [{"step": "acc_" + step, "check": "X-1", "result": "ok", **more}])

    def test_paste_drag(self):
        def at(n):
            return {"now": {"things": {"iron-chest": 4, "entity-ghost:iron-chest": n}}}
        s = self.steps("building_paste_drag", changes=[at(0), at(4), at(12), at(0)], after=at(0)["now"])
        said, numbers = look_measures.paste_drag(s)
        self.assertTrue(said.startswith("yes"), said)
        self.assertIn("one Ctrl+Z took all", said)
        self.assertEqual(numbers["copies"], 3)
        self.assertTrue(look_measures.paste_drag(self.steps("building_paste_drag", changes=[at(0), at(4)], after=at(0)["now"]))[0].startswith("no"))

    def test_red_button(self):
        idle = np.full((1080, 1920, 3), 60)
        on = idle.copy()
        on[100:120, 150:182] = (200, 40, 40)
        said, numbers = look_measures.red_button(self.steps("windows_a_queue_hover", [("acc_windows_a_queue", idle), ("acc_windows_a_queue_hover_2", on)]))
        self.assertLessEqual(abs(numbers["width"] - 32) + abs(numbers["height"] - 20) + abs(numbers["x"] - 150) + abs(numbers["y"] - 100), 4, said)

    def test_alert_grow(self):
        def map_with(size):
            a = np.full((1080, 1920, 3), 80)
            for dx, dy in ((45, 0), (-45, 6), (3, -28)):
                x, y = int(960 + dx * 6.4), int(540 + dy * 6.4)
                a[y - size // 2:y + size // 2, x - size // 2:x + size // 2] = (250, 200, 0)
            return a
        pictures = [("acc_windows_a_alert_map_idle", map_with(16)), *((f"acc_windows_a_alert_map_hover_{i}", map_with(32)) for i in (1, 2, 3))]
        self.assertIn("HOVER_GROW = 2.0", look_measures.alert_grow(self.steps("windows_a_alert_map", pictures))[0])

    def test_wagon_doors(self):
        rng, frames = np.random.default_rng(1), []
        for k in range(40):
            a = np.full((1080, 1920, 3), 90)
            if k < 6 or k > 30:
                a = rng.integers(0, 255, a.shape)  # driving in and out
            elif 8 <= k <= 12:  # only the first lane's roof moves
                y, x = int(540 - 12.7 * 35.2), int(960 - 35.2)
                a[y - 30:y + 30, x - 60:x + 60] = 90 + k * 10
            frames.append((f"acc_trains_doors_run_{k + 1:02d}", a))
        said, numbers = look_measures.wagon_doors(self.steps("trains_doors_run", frames))
        self.assertIn("only with inserters_one_side", said, numbers)

    def test_new_answers(self):
        head = "[acc_building] x @5 hand=empty opened=0 "
        said, _n = look_measures.boarding(self.steps("owed_board", game_log=[head, head + "car side: 2.5", head + "car side: 2.5; between: car; done"]))
        self.assertIn("car side: 2.5; between: car", said)
        self.assertNotIn("cut short", said)
        logs = [head + "near=0 far=0 charted=false", head + "near=1 far=0 charted=false"]
        self.assertTrue(look_measures.remote_unexplored(self.steps("owed_artillery_unexplored", game_log=logs))[0].startswith("no"))
        self.assertTrue(look_measures.remote_unexplored(self.steps("owed_artillery_unexplored", game_log=[*logs, head + "near=1 far=1 charted=false"]))[0].startswith("yes"))
        self.assertTrue(look_measures.platform_delete(self.steps("owed_platform_delete", game_log=[head + "doomed=0", head + "doomed=216000"]))[0].startswith("not clear: the platform was marked"))
        night = np.full((1080, 1920, 3), 20)
        night[480:490, 310:330] = (230, 30, 20)
        said, _n = look_measures.wall_light(self.steps("networks_wired_gate_night", [("acc_networks_wired_gate_night", night)]))
        self.assertIn("wired, gate shut: red; not wired, gate shut: none", said)

    def test_ground_switch_is_not_a_launch_one(self):
        """A Zenith that joins puts `launch` switches back, so the runners with a Zenith must not use that form."""
        import scratch_server
        sent = []
        server = object.__new__(scratch_server.ScratchServer)
        server.rcon = lambda c, timeout=0: sent.append(c) or "[Zenith] /f3d-perf: a on, chart_gate off (set), b on"
        self.assertEqual(server.all_ground(), "chart_gate off")
        self.assertEqual(sent, ["/f3d-perf chart_gate off"])

    def test_against_builds_on_known_ground(self):
        """planet_nauvis.py --against: the switch before the stations are built, or none of them reaches Zenith."""
        server = unittest.mock.MagicMock()
        a = types.SimpleNamespace(port=1, no_moving=True, part=None)
        with unittest.mock.patch.object(planet_nauvis, "ScratchServer", return_value=server), unittest.mock.patch.object(planet_nauvis, "Look"), \
                unittest.mock.patch.object(planet_nauvis, "build", side_effect=StopIteration):
            with self.assertRaises(StopIteration):
                planet_nauvis.against(a, self.root, None, set(), [], None)
        server.all_ground.assert_called_once_with()

    def test_nothing_there(self):
        s = look_measures.Steps(self.root, [])
        for p in closer_points.POINTS:
            if p.measure:
                s.wanted = p.steps
                said, _numbers = getattr(look_measures, p.measure)(s)
                self.assertTrue(said.startswith("not clear"), f"{p.measure}: {said}")


STAND_IN = "import subprocess, sys, time; p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)']); print(p.pid, flush=True); time.sleep(60)"


@unittest.skipUnless(os.name == "nt", "Windows' processes")
class Leftovers(unittest.TestCase):
    """With a stand-in for Godot's console program: a process that starts another one and waits."""

    def setUp(self):
        self.proc = subprocess.Popen([sys.executable, "-c", STAND_IN], stdout=subprocess.PIPE, text=True, creationflags=look_run.HIDDEN)
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(owner_game.end_tree, self.proc.pid)
        self.child = int(self.proc.stdout.readline())

    def gone(self, *pids):
        limit = time.time() + 15
        while time.time() < limit:
            if not {p for p, _q, _e in owner_game.processes()} & set(pids):
                return True
            time.sleep(0.1)
        return False

    def zenith(self, stop=None):
        z = object.__new__(planet_nauvis.Zenith)
        z.proc, z.stop, z.done, z.asked, z.out = self.proc, stop, 0, 0, pathlib.Path(".")
        return z

    def test_end_takes_the_real_one_along(self):
        self.zenith().end()
        self.assertTrue(self.gone(self.proc.pid, self.child))

    def test_no_world_leaves_nothing(self):
        stop = threading.Event()
        stop.set()  # (the same way out as 200 seconds without a world)
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(owner_game, "open_window", return_value=self.proc), \
                unittest.mock.patch.object(planet_nauvis.Zenith, "_listen"), \
                unittest.mock.patch.object(planet_nauvis.test_profile, "for_tool", return_value={"line": "", "args": []}):
            a = types.SimpleNamespace(profile="bare", headless=True, godot="godot", port=1)
            with self.assertRaises(RuntimeError):
                planet_nauvis.Zenith(a, pathlib.Path(d), types.SimpleNamespace(apply=lambda c: c), [], "", stop)
        self.assertTrue(self.gone(self.proc.pid, self.child))

    def test_a_person_ends_a_wait_and_the_window_at_once(self):
        stop = threading.Event()
        z = self.zenith(stop)
        threading.Timer(0.3, stop.set).start()
        began = time.time()
        with self.assertRaises(RuntimeError):
            z.answer(1, 30)
        z.close()
        self.assertLess(time.time() - began, 10)
        self.assertTrue(self.gone(self.proc.pid, self.child))

    def test_killed_parent_takes_its_children_along(self):
        code = f"import sys; sys.path.insert(0, {str(HERE.parent)!r}); import child_job; print(child_job.end_children_with_me(), flush=True); " + STAND_IN
        parent = subprocess.Popen([sys.executable, "-c", code], stdout=subprocess.PIPE, text=True, creationflags=look_run.HIDDEN)
        self.addCleanup(parent.stdout.close)
        self.assertEqual(parent.stdout.readline().strip(), "True")
        child = int(parent.stdout.readline())
        self.addCleanup(owner_game.end_tree, child)
        # (a venv's python.exe is a starter: the one that called end_children_with_me() is its child)
        me = next(q for p, q, _e in owner_game.processes() if p == child)
        os.kill(me, 9)
        self.assertTrue(self.gone(child))
        parent.wait(10)


@unittest.skipUnless(os.name == "nt", "Windows' clock")
class FirstInput(unittest.TestCase):
    """A person's input, made up through look_run.input_tick()."""

    class User:
        def __init__(self):
            self.calls = []

        def __getattr__(self, name):
            return lambda *args: self.calls.append((name, args)) or 1

    def test_zenith_part_stops(self):
        user, tick = self.User(), [1000]
        hands = look_run.Hands(user)
        with unittest.mock.patch.object(look_run, "input_tick", lambda: tick[0]):
            watch = look_run.Watch(hands, 1000)
            hands.keybd_event(0x11, 0, 0, 0)  # Ctrl goes down: ours
            tick[0] = look_run.now_tick()
            time.sleep(0.2)
            self.assertFalse(hands.stopped.is_set())
            tick[0] = look_run.now_tick() + 5000  # nothing of ours was then
            self.assertTrue(hands.stopped.wait(2))
            time.sleep(0.1)
        self.assertRaises(look_run.Stopped, hands.mouse_event, 0x0002, 0, 0, 0, 0)
        self.assertEqual(user.calls[-1], ("keybd_event", (0x11, 0, 2, 0)))  # let go
        watch.over.set()

    def test_factorio_part_is_not_started_again(self):
        points = [p for p in closer_looks.all_points() if p.id == "red-button"]
        for code, runs in ((look_run.PERSON, 1), (None, 0)):  # a run a person ended; a person before the first run
            with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(look_run, "input_tick", return_value=7 if code else 8), \
                    unittest.mock.patch.object(look_run, "screen_locked", return_value=False), \
                    unittest.mock.patch.object(closer_looks, "child", return_value=code) as child:
                person = closer_looks.Person()
                person.seen = 7
                said = closer_looks.factorio(points, types.SimpleNamespace(out=pathlib.Path(d)), float("inf"), person)
                self.assertEqual((said, child.call_count), (closer_looks.HERE_SAID, runs))


    def test_last_input_comes_from_the_run(self):
        with tempfile.TemporaryDirectory() as d, unittest.mock.patch.object(look_run, "input_tick", return_value=99):
            note = pathlib.Path(d) / look_run.LAST_INPUT
            note.write_text("7", encoding="ascii")
            person = closer_looks.Person()
            person.ours(note)
            self.assertTrue(person.here())  # 99 came after the run had looked for the last time

    def test_other_tests_input_is_no_person(self):
        lock = types.SimpleNamespace(acquire=unittest.mock.Mock(side_effect=[SystemExit("held"), None]))
        with unittest.mock.patch.object(look_run, "input_tick", side_effect=[1, 2, 2]), unittest.mock.patch.object(look_run, "unused_for", return_value=60), \
                unittest.mock.patch.object(closer_looks.time, "sleep"):
            person = closer_looks.Person()
            self.assertTrue(closer_looks.take(lock, person))
            self.assertFalse(person.here())


class Front(unittest.TestCase):
    def test_window_goes_to_the_main_screen(self):
        """Godot counts from the corner of all screens: at (0, 0) the window stood 288 lines above a main screen beside a higher one."""
        import zenith_side
        at = re.findall(r"window_set_position\((.*)\)  #|window_set_position\((.*)\)\n", zenith_side.FRONT)
        self.assertEqual(["".join(a) for a in at], ["DisplayServer.screen_get_position(DisplayServer.get_primary_screen())"])


class Page(unittest.TestCase):
    def test_pairs_and_json(self):
        with tempfile.TemporaryDirectory() as d:
            out = pathlib.Path(d)
            (out / "factorio" / "N9-12").mkdir(parents=True)
            (out / "zenith" / "plain").mkdir(parents=True)
            Image.new("RGB", (1920, 1080), (200, 0, 0)).save(out / "factorio" / "N9-12" / "acc_trains_heat_day.png")
            Image.new("RGB", (1920, 1080), (0, 200, 0)).save(out / "zenith" / "plain" / "acc_trains_heat_day.jpg")
            (out / "factorio" / "steps.jsonl").write_text(json.dumps(
                {"step": "acc_trains_heat_day", "check": "N9-12", "result": "ok", "gui": False, "pictures": ["acc_trains_heat_day.png"]}) + "\n", encoding="utf-8")
            closer_looks.Done(out).note("", "trains_heat_day", True, {"pictures": ["acc_trains_heat_day.png"], "folder": "plain"})
            rows = closer_looks.page(closer_looks.all_points(), out)
            with Image.open(out / "pairs" / "acc_trains_heat_day.jpg") as im:
                self.assertEqual(im.size, (2 * closer_looks.NARROW + 8, 1080))
            row = next(r for r in rows if r["id"] == "heat-glow")
            self.assertEqual(row["pictures"][0][1], "both")
            text = (out / "index.html").read_text(encoding="utf-8")
            self.assertIn("pairs/acc_trains_heat_day.jpg", text)
            self.assertIn("For a person", text)
            self.assertFalse(re.search(r"[A-Z]:[\\/]", text))  # no path of a PC on the page


if __name__ == "__main__":
    unittest.main()
