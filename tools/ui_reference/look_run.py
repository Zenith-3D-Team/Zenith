"""The window run of docs/FACTORIO-CHECKS.md: every ready scene and mouse step in real Factorio, in runs of at most two minutes,
only while nobody uses the PC. One command; stop and start it as often as you like, it goes on where it was.

    python tools/ui_reference/look_run.py --list     # the runs still to do, with their expected seconds
    python tools/ui_reference/look_run.py --dry      # every step's script on a headless Factorio (probe.py): no window
    python tools/ui_reference/look_run.py            # waits for an idle PC, does a run, waits again, until all is done

A run starts when no key or mouse was used for two minutes, no game of the owner's runs (tools/owner_game.py), nothing else holds
the window lock, and it can end before --until. The first input of a person ends it at once: what the script sends itself is
compared with the time of the last input Windows reports. Runs with pictures only (game.take_screenshot) keep the game's window off
the screen and never use the mouse; they come first. Runs with mouse steps need the window in front. The win screen comes last, alone.

Under --out (git-ignored; the pictures show Factorio's art): <check>/*.png, steps.jsonl (what the script read from the game before
and after each step, and during the mouse steps whenever it changed), look_run.log, state.json (what is done).
To stop it: --stop (it ends within seconds, also in the middle of a run). Exit code: 0 all done or --until reached, 75 tests are
locked by the owner.
"""
from __future__ import annotations

import argparse
import collections
import ctypes
import datetime
import json
import os
import pathlib
import subprocess
import sys
import threading
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "look")]
import capture  # noqa: E402
import child_job  # noqa: E402
import owner_game  # noqa: E402
import test_telemetry  # noqa: E402

OUT = capture.main_checkout() / "art-src" / "closer" / "shots"
RUNS = capture.main_checkout() / "art-src" / "alt" / "runs"
SECONDS = HERE / "look_seconds.json"  # step -> expected seconds, written by --dry
MOST_S = 120.0        # one run, from the game's start to its end
END_S = 6.0           # of these kept for the end
QUIET_S = 120.0       # nobody used the PC for so long
QUIET_MOUSE_S = 210.0  # before mouse runs: Windows lets a program come to the front by itself after 200 s without input
START_S = {"base": 25.0, "sa": 45.0, "bridge": 25.0}  # the game's start until this PC's own is known
TRIES = 3
NEEDS_GB = 4.0
HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
LAST_INPUT = "last_input.txt"
PERSON, FAILED, LOCKED, BUSY = 3, 1, 4, 5  # (busy: not now, but nobody touched anything)
GAME_MODS = {"base": ("base",), "sa": None, "bridge": ("base",)}


def shots(scene: str, names: str) -> list[str]:
    return [f"acc_{scene}_{n}" for n in names.split()]


def mouse(names: str) -> list[list[str]]:
    return [[f"acc_{n}"] for n in names.split()]


# (check, mods, groups): a group's steps belong together, in one run and in this order. The check names the folder: the
# section's letter in docs/FACTORIO-CHECKS.md and the number of the check.
PICTURES = [
    ("N9-1", "base", [shots("networks_constant", "plain alt")]),
    ("N9-2", "base", [shots("networks_combinators", "plain alt night"), shots("networks_unpowered", "plain")]),
    ("N9-3", "base", [shots("networks_wired", "boxes gate_shut gate_night gate_open")]),
    ("N9-8", "base", [shots("trains_stop_lights", "night blink")]),
    ("N9-9", "base", [shots("trains_night_lights", "all moving")]),
    ("N9-10", "base", [shots("trains_doors", "run alt")]),
    ("N9-11", "base", [shots("trains_beacons", "alt_off anim night")]),
    ("N9-12", "base", [shots("trains_heat", "day night")]),
    ("N9-13", "base", [shots("trains_names", "alt_off alt_on")]),
    ("U9-7", "base", [shots("windows_b_pipeline", "over")]),
    ("W8-3", "base", [shots("world_ore", "full one_at_100 one_at_1"), shots("world_fish", "lake")]),
    ("W8-5", "base", [shots("world_worms", "nothing character tank spidertron construction_robot"),
                      shots("world_turrets", "no_biter biter_at_22 biter_at_15")]),
    ("W8-6", "base", [shots("world_flare", "ground")]),
    ("W8-7", "base", [shots("world_puff", "place")]),
    ("S10-11", "base", [shots("servers_radar", "radar")]),
    ("W8-2", "sa", [shots("world_lamps", "electric big electric_day")]),
    ("W8-8", "sa", [shots("world_alt", "machines wagons")]),
    ("U9-7", "sa", [shots("windows_b_icons", "all"), shots("windows_b_frozen", "frozen"), shots("windows_b_lightning", "day night")]),
    ("U9-8", "sa", [["acc_windows_b_speaker"], ["entity_programmable_speaker"], ["entity_display_panel"], ["entity_arithmetic_combinator"],
                    ["entity_train_stop"], ["entity_locomotive"], ["blueprint"]]),
    ("U9-9", "sa", [["acc_windows_b_open_" + n] for n in ("loader", "infinity_chest", "infinity_pipe", "linked_chest", "energy_interface")]),
    ("S10-1", "sa", [shots("space_tiles", "damaged lost hit")]),
    ("S10-2", "sa", [shots("space_overboard", "drift plate")]),
    ("S10-3", "sa", [shots("space_split", "whole split")]),
    ("S10-5", "sa", [shots("space_stack", "arm"), shots("space_tesla", "chain"), shots("space_railgun", "shot"), shots("space_fusion", "run night")]),
    ("S10-6", "sa", [["platform_panel_6_travelling"]]),
    # what the build cards owe besides (checks/owed.lua; tools/look/closer_points.py has the questions)
    ("OW-N1", "base", [shots("owed_wire_ends", "left right night")]),
    ("OW-N2w", "base", [shots("owed_gate_wall", "sides")]),
    ("OW-N2", "base", [shots("owed_mines", "sunk sink")]),
    ("OW-W1", "sa", [shots("owed_speed", "turn engine"), shots("owed_drills", "night day")]),
    ("OW-puff", "sa", [shots("owed_puffs", "place"), shots("owed_puffs_vehicles", "place")]),
    ("OW-S1", "sa", [shots("owed_gleba", "plants tower"), shots("owed_cold", "cold warm far")]),
    ("OW-S2", "sa", [["acc_owed_recipes_nauvis"], ["acc_owed_recipes_platform"], *(["acc_owed_page_" + n] for n in ("crusher", "thruster_fuel", "lightning_rod", "vulcanus", "aquilo"))]),
    ("OW-U5", "sa", [["acc_owed_rich_text"], shots("owed_long_text", "panel")]),
]
MOUSE = [
    ("A6-1", "base", mouse("building_paste_drag")),
    ("A6-2", "base", mouse("building_q_resource_none building_q_resource_owned building_q_resource_burner")),
    ("A6-3", "base", mouse("building_q_ground_none building_q_ground_owned")),
    ("A6-4", "base", mouse("building_artillery_map")),
    ("A6-5", "base", mouse("building_alt_b")),
    ("A6-6", "base", mouse("building_e_train_stop building_e_map_tag")),
    ("A6-7", "base", mouse("building_decon_trees building_decon_all_super building_decon_all_plain")),
    ("A6-8", "base", mouse("building_shift_belt_owned building_shift_belt_ghost building_tank_c building_wire_chain")),
    ("N9-4", "base", [["acc_networks_wires_look", "acc_networks_wires_shift1", "acc_networks_wires_shift2", "acc_networks_wires_shift3"]]),
    ("N9-5", "base", mouse("networks_beacon_hover networks_beacon_held networks_beacon_held_machine")),
    ("N9-6", "base", mouse("networks_mix_pipe networks_mix_tank networks_mix_underground networks_chest_hover")),
    ("N9-7", "base", mouse("networks_wagon_attach")),
    ("N9-13", "base", [["acc_trains_names_windows", "acc_trains_names_map"]]),
    ("U9-1", "base", mouse("windows_a_queue_hover windows_a_queue_clicks")),
    ("U9-2", "base", mouse("windows_a_queue_move")),
    ("U9-6", "base", mouse("windows_a_alert windows_a_alert_map")),
    ("U9-11", "base", mouse("windows_b_mining_reach windows_b_mining_full")),
    ("W8-6", "base", mouse("world_flare_map")),
    ("S10-10", "base", mouse("servers_forces")),
    ("A6-4", "sa", mouse("building_artillery_other")),
    ("N9-14", "sa", mouse("trains_rail_shift")),
    ("U9-5", "sa", mouse("windows_a_chooser_api windows_a_chooser_decider windows_a_chooser_constant windows_a_chooser_train")),
    ("U9-8", "sa", [*mouse("windows_b_selector"), ["chat_open"], ["click_train_group"]]),
    ("S10-4", "sa", [[f"acc_space_air_{p}_noon", f"acc_space_air_{p}_night"] for p in ("vulcanus", "gleba", "fulgora", "aquilo")]),
    ("S10-6", "sa", mouse("space_hub_panel")),
    ("U9-10", "bridge", mouse("windows_b_mod_settings")),
    ("OW-board", "base", mouse("owed_board")),
    ("OW-M2", "base", mouse("owed_artillery_unexplored")),
    ("OW-S3", "sa", mouse("owed_platform_delete")),
    ("OW-A1", "base", mouse("owed_paste_over owed_paste_flip")),
    ("OW-A2", "sa", mouse("owed_q_ground owed_q_ground_hand")),
    ("OW-A3", "base", mouse("owed_key_o owed_key_f1 owed_key_f2 owed_key_f3")),
    ("OW-U1b", "base", mouse("owed_queue_prereq")),
    ("OW-N3", "base", mouse("owed_wires_combinators")),
    ("OW-tank", "base", mouse("owed_tank_marks")),
    ("OW-S1", "sa", mouse("owed_heat_range owed_heat_range_held")),
]
LAST = [("U9-3", "base", mouse("windows_a_victory"))]  # the game may stop at the win screen: no step can follow
CHECK_OF = {(kind, step): check for kind, plan in (("pictures", PICTURES), ("mouse", MOUSE), ("mouse", LAST))
            for check, _mods, groups in plan for g in groups for step in g}


# --- what to do ---------------------------------------------------------------------------------------------------------

def load(path: pathlib.Path, other):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return other


class State:
    """done: finished steps; tries: how often a step failed or took too long (never counted when a person ended the run)."""

    def __init__(self, out: pathlib.Path) -> None:
        self.path = out / "state.json"
        d = load(self.path, {})
        self.done, self.tries, self.start = d.get("done", {}), d.get("tries", {}), d.get("start", {})

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps({"done": self.done, "tries": self.tries, "start": self.start}, indent=1), encoding="utf-8")
        os.replace(tmp, self.path)

    def given_up(self, step: str) -> bool:
        return step not in self.done and self.tries.get(step, 0) >= TRIES

    def start_s(self, mods: str) -> float:
        return self.start.get(mods, START_S[mods])


def runs_of(plan, kind: str, state: State, seconds: dict, alone: bool = False) -> list[dict]:
    """The groups with something left to do, packed in their order into runs that fit MOST_S. A run has one set of mods."""
    out: list[dict] = []
    for mods in ("base", "sa", "bridge"):
        room = MOST_S - END_S - state.start_s(mods)
        mine: list[dict] = []
        for _check, m, groups in plan:
            for g in groups if m == mods else ():
                if all(s in state.done or state.given_up(s) for s in g):
                    continue
                need = sum(seconds.get(s, 5.0) for s in g)
                run = None if alone else next((r for r in mine if r["seconds"] + need <= room), None)
                if run is None:
                    run = {"kind": kind, "mods": mods, "steps": [], "seconds": 0.0}
                    mine.append(run)
                run["steps"] += g
                run["seconds"] += need
        out += mine
    return out


def runs_left(state: State) -> list[dict]:
    seconds = load(SECONDS, {})
    return runs_of(PICTURES, "pictures", state, seconds) + runs_of(MOUSE, "mouse", state, seconds) \
        + runs_of(LAST, "mouse", state, seconds, alone=True)


def show(state: State) -> None:
    left, total = runs_left(state), 0.0
    for i, r in enumerate(left, 1):
        all_s = r["seconds"] + state.start_s(r["mods"])
        total += all_s
        checks = list(dict.fromkeys(CHECK_OF[r["kind"], s] for s in r["steps"]))
        print(f"{i:2d}. {r['kind']:8s} {r['mods']:6s} {all_s:4.0f} s ({state.start_s(r['mods']):.0f} s of it the start), {len(r['steps'])} steps: {', '.join(checks)}")
        print("      " + " ".join(s.removeprefix("acc_") for s in r["steps"]))
    print(f"{len(left)} runs, {total / 60:.1f} minutes of windows; {len(state.done)} steps done" + "".join(
        f"\ngiven up after {TRIES} tries: {s}" for s in state.tries if state.given_up(s)))


# --- the PC --------------------------------------------------------------------------------------------------------------

class LastInput(ctypes.Structure):
    _fields_ = [("size", ctypes.c_uint), ("tick", ctypes.c_uint)]


def now_tick() -> int:
    return ctypes.windll.kernel32.GetTickCount() & 0xFFFFFFFF


def input_tick() -> int:
    last = LastInput(ctypes.sizeof(LastInput), 0)
    ctypes.windll.user32.GetLastInputInfo(ctypes.byref(last))
    return last.tick


def unused_for() -> float:
    return ((now_tick() - input_tick()) & 0xFFFFFFFF) / 1000.0


def screen_locked() -> bool:
    """The lock screen is up: no window can come to the front."""
    user = ctypes.WinDLL("user32")
    user.OpenInputDesktop.restype = ctypes.c_void_p
    user.CloseDesktop.argtypes = [ctypes.c_void_p]
    desk = user.OpenInputDesktop(0, False, 0x0001)
    if not desk:
        return True
    user.CloseDesktop(desk)
    return any(exe.lower() == "logonui.exe" for _p, _q, exe in owner_game.processes())


def measuring() -> bool:
    """The QUIET file of with_lock.py: a measurement has the PC to itself."""
    sys.path.append(str(RUNS))
    try:
        import with_lock
        return with_lock.quiet()
    except Exception:  # noqa: BLE001 (not every checkout has it)
        return False


def busy(kind: str, unattended: bool = False) -> str:
    """Why no run may start now, "" when one may. unattended: nobody works at this PC, so its last input doesn't matter."""
    from probe import free_gb
    need = QUIET_MOUSE_S if kind == "mouse" else QUIET_S
    if not unattended and unused_for() < need:
        return f"somebody used the PC less than {need:.0f} s ago"
    game = owner_game.playing()
    if game:
        return f"a game of the owner's is running ({game})"
    if kind == "mouse" and screen_locked():
        return "the screen is locked"
    if free_gb() < NEEDS_GB:
        return f"less than {NEEDS_GB:.0f} GB of memory free"
    return "a measurement needs the PC" if measuring() else ""


class Hands:
    """hover.py's user32: presses, clicks and moves are noted with their time, so that a person's input can be told from ours, and
    refused once the run was stopped. Letting go always works."""

    def __init__(self, user) -> None:
        self.user, self.sent, self.stopped, self.down = user, collections.deque(maxlen=64), threading.Event(), {}

    def _send(self, call, *args):
        mark = [(now_tick() - 20) & 0xFFFFFFFF, None]
        self.sent.append(mark)
        try:
            return call(*args)
        finally:
            mark[1] = now_tick() + 60

    def _refuse(self) -> None:
        if self.stopped.is_set():
            raise Stopped

    def keybd_event(self, vk, scan, flags, extra):
        if flags & 2:
            self.down.pop(vk, None)
        else:
            self._refuse()
            self.down[vk] = scan
        return self._send(self.user.keybd_event, vk, scan, flags, extra)

    def mouse_event(self, flags, *rest):
        if not flags & 0x0054:  # the three buttons' up
            self._refuse()
        return self._send(self.user.mouse_event, flags, *rest)

    def SetCursorPos(self, x, y):  # noqa: N802 (Windows' name)
        self._refuse()
        return self._send(self.user.SetCursorPos, x, y)

    def GetForegroundWindow(self):  # noqa: N802
        self._refuse()  # the first call of hover.py's focus() and ensure_front()
        return self.user.GetForegroundWindow()

    def let_go(self) -> None:
        for vk, scan in list(self.down.items()):
            self.keybd_event(vk, scan, 2, 0)

    def ours(self, tick: int) -> bool:
        return any(a <= tick and (b is None or tick <= b) for a, b in list(self.sent))

    def __getattr__(self, name):
        return getattr(self.user, name)


class Stopped(RuntimeError):
    pass


class Clock:
    """hover.py's time: a wait ends when the run is stopped."""

    def __init__(self, stopped: threading.Event) -> None:
        self.stopped = stopped

    def sleep(self, seconds: float) -> None:
        self.stopped.wait(seconds)

    def __getattr__(self, name):
        return getattr(time, name)


class Watch:
    """Zenith's side of `Run.watch` (tools/look/zenith_side.py): from `seen`, the last input known to be ours, on, the first one that is not sets
    hands.stopped within some hundredths of a second. Nothing more is pressed then, every wait ends, and what is held is let go."""

    def __init__(self, hands: Hands, seen: int, let_go=lambda: None) -> None:
        self.hands, self.seen, self.let_go, self.over = hands, seen, let_go, threading.Event()
        threading.Thread(target=self._look, daemon=True).start()

    def _look(self) -> None:
        while not self.over.wait(0.02):
            tick = input_tick()
            if tick == self.seen:
                continue
            self.seen = tick
            if not self.hands.ours(tick):
                self.hands.stopped.set()
                self.let_go()
                self.hands.let_go()
                return


# --- one run (a process of its own) ---------------------------------------------------------------------------------------

def say(text: str) -> None:
    print(f"{datetime.datetime.now():%H:%M:%S} {text}", flush=True)


class Run:
    def __init__(self, out: pathlib.Path, run: dict, state: State, unattended: bool = False, since: int | None = None) -> None:
        import hover
        self.since = since  # the last input the program that started this one knows of: a later one is a person's
        self.unattended, self.gui_scale = unattended, 1.0
        self.out, self.run, self.state, self.hover = out, run, state, hover
        self.hands = Hands(hover.user32)
        hover.user32, hover.time = self.hands, Clock(self.hands.stopped)
        self.why, self.game, self.began, self.over = "", None, 0.0, threading.Event()
        self.shots = capture.RUN / "script-output" / "ui_reference"
        self.read_to = self.logged_to = 0
        self.changes: list = []
        self.finished: set = set()

    # Ends the game at the first input of a person, at --stop and after MOST_S.
    def watch(self) -> None:
        self.seen, n = self.first, 0
        while not self.over.wait(0.02):
            tick, n = input_tick(), n + 1
            if tick != self.seen:
                self.seen = tick
                if not self.hands.ours(tick):
                    self.why = "a person used the PC"
            if self.began and time.time() - self.began > MOST_S:
                self.why = self.why or f"it took more than {MOST_S:.0f} s"
            if n % 25 == 0 and (self.out / "STOP").exists():
                self.why = "--stop"
            if self.why:
                self.hands.stopped.set()
                if self.game is not None and self.game.poll() is None:
                    self.game.kill()
                self.hover.let_go()
                self.hands.let_go()
                return

    def begin(self) -> None:
        """Checks once more under the lock, and from here on every input counts."""
        self.first = input_tick() if self.since is None else self.since
        why = busy(self.run["kind"], self.unattended)
        if why:
            say("not now: " + why)
            raise SystemExit(PERSON if self.first != input_tick() else BUSY)
        threading.Thread(target=self.watch, daemon=True).start()

    def start(self) -> None:
        run, mods = self.run, self.run["mods"]
        exe = capture.DEFAULT_FACTORIO
        capture.write_setup(exe, run["steps"], hover=run["kind"] == "mouse", bridge=mods == "bridge", mods=GAME_MODS[mods], look=True)
        save = make_save(mods)
        self.hands._refuse()  # somebody came while the map was made: no window at all
        for old in (self.shots.glob("*") if self.shots.exists() else ()):
            old.unlink()
        info = subprocess.STARTUPINFO()
        if run["kind"] == "pictures":
            info.dwFlags, info.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 7  # minimised and without the focus
        self.front = self.hands.user.GetForegroundWindow()
        self.began = time.time()
        self.game = owner_game.open_window(
            capture.factorio_cmd(exe, "--load-game", str(save), "--disable-audio", "--window-size", "1920x1080"),
            env=capture.env(), startupinfo=info, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if self.hands.stopped.is_set():
            self.game.kill()

    def news(self) -> list[dict]:
        """The whole new lines of the mod's log."""
        try:
            data = (self.shots / "look.jsonl").read_bytes()[self.read_to:]
        except OSError:
            return []
        data = data[:data.rfind(b"\n") + 1]
        self.read_to += len(data)
        return [json.loads(line) for line in data.decode("utf-8", "replace").splitlines() if line.strip()]

    def game_log(self) -> list[str]:
        """The steps' own lines in Factorio's log since the last call."""
        try:
            data = (capture.RUN / "factorio-current.log").read_bytes()[self.logged_to:]
        except OSError:
            return []
        self.logged_to += len(data)
        return [t for t in data.decode("utf-8", "replace").splitlines()
                if any(m in t for m in ("[acc]", "[acc_building]", "[networks]", "[f3d-ui-capture]", "[world_flare_map]"))]

    def step_done(self, line: dict, pictures: list[str]) -> None:
        name = line["step"]
        folder = self.out / CHECK_OF[self.run["kind"], name]
        bad = [p for p in pictures if not good_picture(folder / p)]
        if self.run["kind"] == "mouse" or line.get("gui", True):
            spots = name_spots([line, *self.changes])
            for p in pictures:
                if p not in bad:
                    hide_name(folder / p, self.gui_scale, spots)
        ok = bool(line.get("ok")) and not bad and not line.get("timed_out")
        entry = {"at": f"{datetime.datetime.now():%Y-%m-%d %H:%M:%S}", "check": folder.name, "result": "ok" if ok else "FAILED", **line,
                 "pictures": pictures, "bad_pictures": bad, "changes": self.changes, "game_log": self.game_log()}
        self.changes = []
        with (self.out / "steps.jsonl").open("a", encoding="utf-8") as f:
            f.write(json.dumps(entry, ensure_ascii=False) + "\n")
        self.finished.add(name)
        if ok:
            self.state.done[name] = {"check": folder.name, "pictures": len(pictures)}
        else:
            self.state.tries[name] = self.state.tries.get(name, 0) + 1
        self.state.save()
        say(f"  {folder.name} {name}: {'ok' if ok else 'FAILED'}, {len(pictures)} pictures"
            + (f", bad: {', '.join(bad)}" if bad else "") + (f", {str(line.get('error')).splitlines()[0]}" if line.get("error") else ""))

    def alive(self) -> bool:
        return self.game.poll() is None and not self.hands.stopped.is_set()

    def note_start(self, line: dict) -> None:
        s = round(time.time() - self.began + 1.0, 1)
        self.gui_scale = float(line.get("gui_scale") or 1)
        self.state.start[self.run["mods"]] = s
        self.state.save()
        say(f"  the game took {s:.0f} s to start; its GUI is at {line.get('gui_scale')}")
        if self.run["kind"] == "mouse" and line.get("gui_scale") not in (1, 1.0):
            raise RuntimeError("the GUI is not at 100 %: every click would miss")

    def pictures(self) -> None:
        from planet_nauvis import off_the_screen
        wanted, looked = list(self.run["steps"]), 0.0
        while self.alive() and wanted:
            if time.time() - looked > 0.5:
                looked = time.time()
                # once the game is loaded: a window that is only minimised may draw no pictures
                if self.read_to == 0 and "Factorio initialised" in read_text(capture.RUN / "factorio-current.log"):
                    off_the_screen(self.game.pid)
                window = self.hover.window_of(self.game.pid)
                if window and self.hands.user.GetForegroundWindow() == window:
                    off_the_screen(self.game.pid)
                    if self.front:
                        self.hover.focus(self.front)
            for line in self.news():
                if line.get("began"):
                    self.note_start(line)
                elif line.get("step") in wanted:
                    wanted.remove(line["step"])
                    names = line.get("pictures") or []
                    self.take_over(names, self.out / CHECK_OF["pictures", line["step"]])
                    self.step_done(line, names)
            self.hands.stopped.wait(0.1)

    def take_over(self, names: list[str], folder: pathlib.Path) -> None:
        """Copies the pictures; the game writes them some frames after the step's end."""
        folder.mkdir(parents=True, exist_ok=True)
        limit = time.time() + 8
        for n in names:
            while not good_picture(self.shots / n, black=True) and time.time() < limit and self.alive():
                time.sleep(0.1)
            try:
                (folder / n).write_bytes((self.shots / n).read_bytes())
            except OSError:
                pass

    def mouse(self) -> None:
        hover, n = self.hover, 1
        for name in self.run["steps"]:
            # the mod has its own order, so the step's name comes from its file
            spec = self.shots / f"hover_{n:03d}.json"
            while self.alive() and not spec.exists():
                self.collect()
                self.hands.stopped.wait(0.1)
            if not self.alive():
                return
            time.sleep(0.1)
            step = json.loads(spec.read_text(encoding="utf-8"))
            self.collect()
            name, window = step["name"], hover.window_of(self.game.pid)
            if window is None:
                raise RuntimeError("no game window")
            if hover.client_rect(window)[2:] != (hover.W, hover.H):
                hover.borderless(window)  # with a title bar it does not fit on a screen of its own size
                self.hands.stopped.wait(0.7)
            if self.unattended and n == 1 and hover.user32.GetForegroundWindow() != window:
                hover.key(hover.VK["alt"])  # whose key was pressed last may bring its window to the front
            x, y, w, h = hover.client_rect(window)
            if (w, h) != (hover.W, hover.H):
                raise RuntimeError(f"the window is {w}x{h}, not {hover.W}x{hover.H}")
            folder = self.out / CHECK_OF["mouse", name]
            folder.mkdir(parents=True, exist_ok=True)
            acts = step.get("actions") or []
            acts = [acts[k] for k in sorted(acts, key=int)] if isinstance(acts, dict) else acts
            grabbed = [f"{g}.png" for g in hover.run_actions(window, acts, folder)]
            if name == "acc_windows_a_victory":
                self.collect()
                self.step_done({"step": name, "ok": True}, grabbed)
                return
            for attempt in range(3):
                hover.ensure_front(window)
                if attempt:  # the Esc menu, which stops the game, is the likeliest thing in the way
                    say(f"  {name}: the game didn't go on; pressing Esc")
                    hover.key(hover.VK["escape"])
                    time.sleep(0.5)
                hover.next_step()
                limit = time.time() + 4
                line = None
                while line is None and self.alive() and time.time() < limit:
                    line = self.collect(name)
                    self.hands.stopped.wait(0.05)
                if line or not self.alive():
                    break
            if line is None:
                if self.alive():
                    raise RuntimeError(f"{name}: the game didn't answer")
                return
            self.step_done(line, grabbed)
            n += 1

    def collect(self, want: str = "") -> dict | None:
        found = None
        for line in self.news():
            if line.get("began"):
                self.note_start(line)
            elif "during" in line:
                self.changes.append(line)
            elif line.get("step") == want:
                found = line
        return found

    def go(self) -> int:
        cursor = self.hover.wt.POINT()
        self.hands.user.GetCursorPos(ctypes.byref(cursor))
        code = 0
        try:
            self.start()
            (self.pictures if self.run["kind"] == "pictures" else self.mouse)()
        except Stopped:
            pass
        except self.hover.NotInFront as err:
            self.why = self.why or str(err)
        except RuntimeError as err:
            self.why = self.why or str(err)
        finally:
            self.hover.let_go()
            self.hands.let_go()
            if self.run["kind"] == "mouse" and not self.hands.stopped.is_set():
                self.hands.SetCursorPos(cursor.x, cursor.y)
            if self.game is not None and self.game.poll() is None:
                self.game.kill()  # by force, so it leaves nothing in Steam's cloud
                self.game.wait(30)
            self.over.set()
            tick = input_tick()
            if tick not in (self.seen, self.first) and not self.hands.ours(tick):
                self.why = self.why or "a person used the PC"
            (self.out / LAST_INPUT).write_text(str(tick), encoding="ascii")  # what comes after it is a person's (closer_looks.py)
        left = [s for s in self.run["steps"] if s not in self.finished]
        code = PERSON if self.why in ("a person used the PC", "--stop") else FAILED if left else 0
        if code == FAILED:
            self.state.tries[left[0]] = self.state.tries.get(left[0], 0) + 1  # it was that one's turn
            self.state.save()
            for line in read_text(capture.RUN / "factorio-current.log").splitlines()[-6:]:
                say("    game: " + line[:200])
        say(f"  the run took {time.time() - self.began:.0f} s, {len(self.finished)} steps" + (f"; ended early: {self.why}" if self.why else ""))
        return code


def read_text(path: pathlib.Path) -> str:
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def good_picture(path: pathlib.Path, black: bool = False) -> bool:
    """A whole picture, and not one single colour (unless `black`: any whole picture will do)."""
    from PIL import Image
    try:
        with Image.open(path) as im:
            im.load()
            return black or any(lo != hi for lo, hi in im.convert("RGB").getextrema())
    except (OSError, SyntaxError, ValueError):
        return False


def name_spots(lines: list[dict]) -> list[tuple[float, float]]:
    """Where a map or remote view of these states draws the player's own dot, in the picture's 1920x1080 pixels."""
    out = []
    for line in lines:
        for state in (line.get("before"), line.get("after"), line.get("now")):
            if not isinstance(state, dict) or state.get("controller") != "remote":
                continue
            me, at, zoom = state.get("character_at"), state.get("at"), state.get("zoom") or 1.0  # (none: the character is on another surface)
            if me and at:
                out.append((960 + (me[0] - at[0]) * 32 * zoom, 540 + (me[1] - at[1]) * 32 * zoom))
    return out


def hide_name(path: pathlib.Path, gui_scale: float = 1.0, spots=()) -> None:
    """Factorio's minimap, and its map at the player's dot, write the player's name: the owner's Steam name. Both places are painted over."""
    from PIL import Image, ImageDraw
    with Image.open(path) as im:
        im = im.convert("RGB")
    d, s = ImageDraw.Draw(im), gui_scale
    d.rectangle((im.width - 262 * s, 125 * s, im.width, 480 * s), fill=(48, 48, 48))
    for x, y in spots:
        x, y = x * im.width / 1920, y * im.height / 1080
        d.rectangle((x - 110 * s, y - 30 * s, x + 110 * s, y + 30 * s), fill=(48, 48, 48))
    im.save(path)


def make_save(mods: str) -> pathlib.Path:
    """A new map for these mods, made once (Factorio does it without a window)."""
    save = capture.RUN / "saves" / f"look-{mods}.zip"
    if not save.exists():
        info = subprocess.STARTUPINFO()
        info.dwFlags, info.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 0
        subprocess.run(capture.factorio_cmd(capture.DEFAULT_FACTORIO, "--create", str(save), "--map-gen-seed", "123456"), env=capture.env(),
                       startupinfo=info, creationflags=HIDDEN, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=300)
        if not save.exists():
            raise RuntimeError(f"no map was made; see {capture.RUN / 'factorio-current.log'}")
    return save


def one_run(out: pathlib.Path, given: dict | None = None, unattended: bool = False, since: int | None = None) -> int:
    """The next run, or the one given, under the window lock. The program in front of this one waits and starts it."""
    from belt_truth_run import WindowLock
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)  # screen coordinates in real pixels
    except OSError:
        ctypes.windll.user32.SetProcessDPIAware()
    test_telemetry.refuse_if_locked()
    state = State(out)
    left = [given] if given else runs_left(state)
    if not left:
        return 0
    lock = WindowLock(RUNS / "window.lock", owner="look-run", wait=0.0)
    try:
        lock.acquire()
    except SystemExit:
        return LOCKED  # somebody else has it: look again later
    try:
        run = Run(out, left[0], state, unattended, since)
        run.begin()
        say(f"run: {left[0]['kind']}, {left[0]['mods']}, {len(left[0]['steps'])} steps, about {left[0]['seconds'] + state.start_s(left[0]['mods']):.0f} s")
        return run.go()
    finally:
        lock.release()


# --- waiting --------------------------------------------------------------------------------------------------------------

def until_time(text: str) -> datetime.datetime:
    h, m = (int(v) for v in text.split(":"))
    return datetime.datetime.now().replace(hour=h, minute=m, second=0, microsecond=0)


def wait_and_run(out: pathlib.Path, until: str) -> int:
    out.mkdir(parents=True, exist_ok=True)
    (out / "STOP").unlink(missing_ok=True)
    pid = out / "look_run.pid"
    other = load(pid, 0)
    if other and "look_run" in (owner_game.command_line(other) or ""):
        print(f"already running (process {other})")
        return 1
    pid.write_text(str(os.getpid()), encoding="ascii")
    ctypes.windll.kernel32.SetPriorityClass(ctypes.windll.kernel32.GetCurrentProcess(), 0x4000)  # below normal
    end = until_time(until)
    said, useless = "", 0
    say(f"waiting for an idle PC until {until}; process {os.getpid()}")
    try:
        while True:
            state = State(out)
            left = runs_left(state)
            if not left:
                say("all runs are done" + "".join(f"\n  given up: {s}" for s in state.tries if state.given_up(s)))
                return 0
            if (out / "STOP").exists():
                say("stopped (--stop)")
                return 0
            if datetime.datetime.now() + datetime.timedelta(seconds=MOST_S + 30) > end:
                say(f"{until} is near: {len(left)} runs are left; start it again to go on")
                return 0
            if test_telemetry.test_lock() is not None:
                say("NOT RUN: tests are locked on this PC by the owner")
                return test_telemetry.EXIT_LOCKED
            why = busy(left[0]["kind"])
            if why:
                if why != said:
                    say("waiting: " + why)
                    said = why
                time.sleep(5)
                continue
            before = (len(state.done), sum(state.tries.values()))
            code = subprocess.run([sys.executable, str(pathlib.Path(__file__).resolve()), "--one", "--out", str(out)], creationflags=HIDDEN).returncode
            state = State(out)
            if code == LOCKED and said != "lock":
                say("waiting: another test has the window lock")
                said = "lock"
            if (len(state.done), sum(state.tries.values())) != before:
                said = ""
            useless = 0 if code != FAILED or len(state.done) > before[0] else useless + 1
            if useless >= 3:
                say("three runs in a row failed: stopped, somebody should look at it")
                return 1
            time.sleep(10 if code in (PERSON, LOCKED, BUSY) else 30)  # others wait for the lock too
    finally:
        pid.unlink(missing_ok=True)


# --- without a window --------------------------------------------------------------------------------------------------------

def dry(only: list[str], keep: bool = True) -> int:
    """Every step's script on a headless server, one a set of mods; keeps the seconds each step will take."""
    test_telemetry.refuse_if_locked()
    seconds, bad = load(SECONDS, {}), 0
    for mods in ("base", "sa", "bridge"):
        steps = [("step:" if plan is PICTURES else "mouse:") + s for plan in (PICTURES, MOUSE) for _c, m, groups in plan if m == mods
                 for g in groups for s in g if not only or any(o in s for o in only)]
        if not steps:
            continue
        cmd = [sys.executable, str(HERE / "probe.py"), "--lines", "--timeout", "400", *steps]
        cmd += ["--mods", ",".join(GAME_MODS[mods])] if GAME_MODS[mods] else []
        cmd += ["--bridge"] if mods == "bridge" else []
        got = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", creationflags=HIDDEN)
        answers = {}
        for line in got.stdout.splitlines():
            if line.startswith("{"):
                d = json.loads(line)
                answers[d["step"]] = d["result"]
            else:
                print("   ", line)
        for s in steps:
            r = answers.get(s)
            ok = isinstance(r, dict) and r.get("ok") and "error" not in (r.get("after") or {}) and "error" not in (r.get("before") or {})
            if ok:
                seconds[s.split(":")[1]] = round(r["seconds"], 1)
                print(f"ok   {mods:6s} {s} {r['seconds']:.1f} s {json.dumps(r.get('after') or r.get('before'))[:160]}")
            else:
                bad += 1
                print(f"BAD  {mods:6s} {s} {json.dumps(r)[:700]}")
        if got.returncode and got.stderr:
            print(got.stderr[-600:])
    seconds.setdefault("acc_windows_a_victory", 17.0)
    if keep:
        SECONDS.write_text(json.dumps(dict(sorted(seconds.items())), indent=1) + "\n", encoding="utf-8")
    print(f"{bad} bad")
    return 1 if bad else 0


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--list", action="store_true", help="the runs still to do")
    ap.add_argument("--dry", action="store_true", help="every step without a window, through probe.py")
    ap.add_argument("--only", default="", help="with --dry: comma-separated parts of step names")
    ap.add_argument("--make-saves", action="store_true", help="make the maps the runs load (without a window)")
    ap.add_argument("--stop", action="store_true", help="end the one that waits or runs")
    ap.add_argument("--until", default="23:00", help="no window after this time of today (default 23:00)")
    ap.add_argument("--out", type=pathlib.Path, default=OUT)
    ap.add_argument("--one", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--run", default="", help=argparse.SUPPRESS)  # with --one: this run, as JSON (tools/look/closer_looks.py)
    ap.add_argument("--unattended", action="store_true", help=argparse.SUPPRESS)
    ap.add_argument("--since", type=int, default=None, help=argparse.SUPPRESS)
    ap.add_argument("--most", type=float, default=MOST_S, help=argparse.SUPPRESS)  # seconds a run may take: longer on a PC where the game starts slowly
    ap.add_argument("--keep-seconds", action="store_true", help="with --dry: leave look_seconds.json as it is")
    a = ap.parse_args()
    globals()["MOST_S"] = a.most
    if a.list:
        show(State(a.out))
        return 0
    if a.dry:
        return dry([s for s in a.only.split(",") if s], not a.keep_seconds)
    if a.stop:
        (a.out / "STOP").write_text("", encoding="ascii")
        return 0
    if a.make_saves:
        test_telemetry.refuse_if_locked()
        for mods in GAME_MODS:
            capture.write_setup(capture.DEFAULT_FACTORIO, [], bridge=mods == "bridge", mods=GAME_MODS[mods], look=True)
            print(make_save(mods))
        return 0
    if os.name != "nt":
        raise SystemExit("Windows only")
    if not child_job.end_children_with_me():  # the game goes with this process, even when that is killed
        say("Windows gave no job object: if this program is killed, end the game by hand")
    return one_run(a.out, json.loads(a.run) if a.run else None, a.unattended, a.since) if a.one else wait_and_run(a.out, a.until)


if __name__ == "__main__":
    sys.exit(main())
