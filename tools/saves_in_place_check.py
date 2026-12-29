"""Worlds played in place (docs/SAVES-IN-PLACE.md) with the real Zenith and the real Factorio, neither with a window.

  python tools/saves_in_place_check.py [case ...] [--keep] [--port 48000]

Zenith's own menu is driven (client/tests/saves_in_place_live.gd) on worlds this check makes itself; what a save holds is
then read by Factorio alone, without the bridge, by the save's own player. Cases, each on its own ports and folders, so
they can run beside each other:

  round    Factorio -> Zenith (saved three ways) -> Factorio alone -> Zenith -> Factorio alone: nothing lost or doubled
  car      saved while driving, with the debug menu's speed on
  own      a world made in Zenith: its first player in Factorio gets Zenith's character, on foot and driving
  alone    a world made in Zenith, played in Factorio with the bridge on (this one, and 0.3.3's), then in Zenith again
  hub      own with the character in a space platform's hub (needs Space Age)
  remote   the window closed while a train is driven remotely: no hidden driver in the player's save
  changed  the save is played in Factorio while Zenith has it open
  killed   Factorio killed while it writes a big world: the player's save is as it was
  ended    Zenith killed at several moments of a save: the player's save is whole, old or new
  copy     the setting "always play a copy": the player's save is never written
  over     Save as over another world, one that was ticked before, and "Save as a new world" there
  odd      signs in names, folders, long names; saved while paused, dead, on another surface, twice; the folder deleted
  crash    Zenith killed, killed again, Factorio killed, another world played after it: what the autosaves hold is never lost
  closing  the window closed while a save is being written, and closed twice while the save's window asks: Zenith ends by
           itself, and Factorio finds the last change
  closing_copy  the same with "always play a copy": closed during Save game and during Save as
  given_up a new game cancelled while Factorio makes its map: no save of it is left, and another world starts at once
  combine  Zenith's own worlds moved into the folder Zenith among Factorio's saves: the same tick in Factorio alone, played there
  later    an autosave older than the save, and what is kept when the window is closed twice
  pause    the game stands still while Zenith's menu is open, and goes on: closed, Esc twice quickly, a lost answer, saved
  pause_left   left, quit, killed while paused, and a world written while paused
  pause_copy   paused with "always play a copy": saved, saved as, saved and left
A pause case run alone keeps to the 20 ports from --port.

Nothing of the player's is used: every program gets its own APPDATA, LOCALAPPDATA and ProgramData, its own ports on
127.0.0.1 and saves made here. Their Factorio and Zenith folders are compared before and after. Needs Factorio, Godot 4.8
and the built native library. Exit code 75: tests are locked on this PC.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import zipfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import check as checks  # noqa: E402
import safe_delete  # noqa: E402
import scratch_server  # noqa: E402
import test_telemetry  # noqa: E402

LEVEL = ROOT / "tools" / "saves_in_place_level.lua"
SCENE = "base/menu-simulations/menu-simulation-burner-city.zip"  # a small world with a player, from the install
HIDDEN = 0x4000 | 0x08000000 if os.name == "nt" else 0  # below normal priority, no console window
CASES = ("round", "car", "own", "changed", "killed", "ended", "copy", "over", "odd", "later", "crash", "alone", "remote", "hub", "given_up",
         "pause", "pause_left", "pause_copy", "closing", "closing_copy", "combine")


class Failed(Exception):
    pass


def own_env(folder: pathlib.Path) -> dict:
    env = {k: v for k, v in os.environ.items() if k.upper() not in ("APPDATA", "LOCALAPPDATA", "PROGRAMDATA", "HOME")}
    for name in ("APPDATA", "LOCALAPPDATA", "ProgramData", "HOME"):
        (folder / name).mkdir(parents=True, exist_ok=True)
        env[name] = str(folder / name)
    return env


class Factorio:
    """Factorio on its own, as the player has it: no bridge, no window, a data folder of its own."""

    def __init__(self, exe: pathlib.Path, folder: pathlib.Path, port: int):
        self.exe, self.dir, self.port = exe, folder, port
        self.data = folder / "alone"
        for d in ("mods", "saves"):
            (self.data / d).mkdir(parents=True, exist_ok=True)
        read = exe.parents[2] / "data"
        (self.data / "config.ini").write_text(f"[path]\nread-data={read}\nwrite-data={self.data}\n[other]\ncheck-updates=false\n", encoding="utf-8")
        dlc = {n: False for n in ("space-age", "quality", "elevated-rails", "recycler")}
        (self.data / "mods/mod-list.json").write_text(json.dumps({"mods": [{"name": "base", "enabled": True}]
            + [{"name": n, "enabled": e} for n, e in dlc.items()]}), encoding="utf-8")
        self.env = own_env(folder / "alone-user")
        self.server = None

    def args(self, *more):
        return [str(self.exe), "--config", str(self.data / "config.ini"), "--mod-directory", str(self.data / "mods"), *map(str, more)]

    def bridge(self, version: str | None = None) -> None:
        """Puts the bridge among this Factorio's mods: this one, or a release's."""
        to = self.data / "mods/factorio-3d-bridge"
        if version is None:
            shutil.copytree(ROOT / "mod/factorio-3d-bridge", to)
        else:
            packed = self.data / "bridge.zip"
            subprocess.run(["git", "-C", str(ROOT), "archive", "--format=zip", "-o", str(packed), version, "mod/factorio-3d-bridge"], check=True, creationflags=HIDDEN)
            with zipfile.ZipFile(packed) as z:
                z.extractall(self.data / "bridge")
            shutil.copytree(self.data / "bridge/mod/factorio-3d-bridge", to)

    def play(self, save: pathlib.Path, tag: str) -> tuple[dict, pathlib.Path]:
        """The save played a little in single player, and saved: who is in it then, and the new save."""
        return self.read(save, tag, "play"), self.data / f"saves/_autosave-{tag}.zip"

    def read(self, save: pathlib.Path, tag: str, how="read") -> dict:
        """The save opened in single player: who is in it, with what."""
        out = self.data / f"script-output/dump-{tag}.json"
        out.unlink(missing_ok=True)
        p = subprocess.run(self.args("--test-save", save, "--test-arg", f"{how}:{tag}", "--test-ticks", "200"), env=self.env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, creationflags=HIDDEN, timeout=120)
        if not out.exists():
            raise Failed(f"Factorio didn't open {save.name}: {p.stdout.decode('utf-8', 'replace')[-1200:]}")
        return json.loads(out.read_text(encoding="utf-8"))

    def start(self, save: pathlib.Path):
        settings = self.data / "server-settings.json"
        settings.write_text(json.dumps({"name": "check", "description": "", "visibility": {"public": False, "lan": False}, "require_user_verification": False,
                                        "autosave_interval": 0, "auto_pause": False}), encoding="utf-8")
        self.log = self.data / "server.out"
        self.server = subprocess.Popen(self.args("--start-server", save, "--server-settings", settings, "--port", self.port, "--bind", "127.0.0.1",
                                                 "--rcon-bind", f"127.0.0.1:{self.port}", "--rcon-password", "x"),
                                       env=self.env, stdin=subprocess.DEVNULL, stdout=open(self.log, "wb"), stderr=subprocess.STDOUT, creationflags=HIDDEN)
        end = time.time() + 90
        while "to(InGame)" not in self.log.read_text("utf-8", "replace"):
            if self.server.poll() is not None or time.time() > end:
                raise Failed("Factorio's server: " + self.log.read_text("utf-8", "replace")[-1200:])
            time.sleep(0.1)

    def lua(self, code: str) -> str:
        return rcon(self.port, "x", "/sc " + " ".join(code.split()))

    def stop(self):
        """/quit saves over the file it was started on, as Factorio does."""
        rcon(self.port, "x", "/quit")
        self.server.wait(60)
        self.server = None

    def kill(self):
        if self.server and self.server.poll() is None:
            self.server.kill()
            self.server.wait(10)


def rcon(port: int, password: str, line: str) -> str:
    def packet(i, kind, body):
        d = struct.pack("<ii", i, kind) + body.encode() + b"\0\0"
        return struct.pack("<i", len(d)) + d

    def read(s):
        def exactly(n):
            b = b""
            while len(b) < n:
                part = s.recv(n - len(b))
                if not part:
                    raise ConnectionError
                b += part
            return b
        d = exactly(struct.unpack("<i", exactly(4))[0])
        return struct.unpack("<ii", d[:8])[1], d[8:-2].decode("utf-8", "replace")

    try:
        with socket.create_connection(("127.0.0.1", port), timeout=30) as s:
            s.sendall(packet(1, 3, password))
            while read(s)[0] != 2:
                pass
            s.sendall(packet(2, 2, line))
            return read(s)[1]
    except (ConnectionError, OSError):
        return ""


class Zenith:
    """Zenith without a window, its menu driven command by command."""

    def __init__(self, godot: str, exe: pathlib.Path, folder: pathlib.Path, port: int, *options: str):
        self.dir = folder
        self.drive = pathlib.Path(tempfile.mkdtemp(prefix="drive-", dir=folder))
        self.env = own_env(folder / "user")
        self.saves = folder / "user/APPDATA/Factorio/saves"
        self.saves.mkdir(parents=True, exist_ok=True)
        self.data = folder / "zenith-data"
        (self.data / "mods").mkdir(parents=True, exist_ok=True)
        # The worlds are without the expansion; its mods off, as a player without it has them.
        (self.data / "mods/mod-list.json").write_text(json.dumps({"mods": [{"name": "base", "enabled": True}, {"name": "factorio-3d-bridge", "enabled": True}]
            + [{"name": n, "enabled": False} for n in ("space-age", "quality", "elevated-rails", "recycler")]}), encoding="utf-8")
        self.n = 0
        self.log = self.drive / "zenith.log"
        self.p = subprocess.Popen([godot, "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"), "--log-file", str(self.log), "res://tests/saves_in_place_live.tscn", "--",
                                   f"--drive={self.drive}", f"--factorio={exe}", f"--server-data={self.data}", f"--saves-dir={folder / 'zenith-saves'}", f"--port-base={port}",
                                   "--addons=off", "--update-check=off", *options],
                                  env=self.env, stdin=subprocess.DEVNULL, stdout=open(self.drive / "out.txt", "wb"), stderr=subprocess.STDOUT, creationflags=HIDDEN)

    def send(self, *command):
        self.n += 1
        part = self.drive / f"{self.n}.new"
        part.write_text(json.dumps(command), encoding="utf-8")
        part.rename(self.drive / f"{self.n}.do")

    def answer(self, seconds=600):  # (a busy PC: a start alone can take minutes)
        done = self.drive / f"{self.n}.done"
        end = time.time() + seconds
        while not done.exists():
            if self.p.poll() is not None or time.time() > end:
                raise Failed(f"Zenith {'ended' if self.p.poll() is not None else 'gave no answer'} ({self.n}): " + self.tail())
            time.sleep(0.05)
        while True:
            try:
                return json.loads(done.read_text(encoding="utf-8"))
            except PermissionError:  # (Windows: just renamed)
                time.sleep(0.05)

    def do(self, *command):
        self.send(*command)
        return self.answer()

    def tail(self):
        return (self.drive / "out.txt").read_text("utf-8", "replace")[-2500:]

    def play(self, path: pathlib.Path):
        a = self.do("play", path.as_posix())
        if not a["ok"]:
            raise Failed(f"Zenith didn't start {path.name}: {a['said']}\n{self.tail()}")
        self.at = a
        self.lua("rcon.print(1)")  # (Factorio holds back a save's first Lua command)
        return a

    def lua(self, code: str) -> str:
        return self.do("rcon", "/sc __factorio-3d-bridge__ " + " ".join(code.split())).strip()

    def save(self, button: str, **more):
        """Save game, answered with `button`."""
        asked = self.do("begin", "save")
        after = self.do("press", button, more.get("tick", False)) if asked["window"] else asked
        return asked, after, self.do("settled")

    def end(self):
        if self.p.poll() is None:
            try:
                self.do("end")
                self.p.wait(40)
            except (Failed, subprocess.TimeoutExpired):
                self.kill()

    def kill(self):
        """The engine, and with it the console program that started it."""
        if os.name == "nt":
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(self.p.pid)], capture_output=True, creationflags=HIDDEN)
        else:
            self.p.kill()
        self.p.wait(20)


class Case:
    def __init__(self, name: str, tools: dict, folder: pathlib.Path, port: int, narrow=False):
        self.name, self.dir, self.port, self.tools = name, folder, port, tools
        self.step = 4 if narrow else 10  # ports a Zenith takes: its server's three and its own
        self.passed = self.failed = 0
        self.factorio = Factorio(tools["factorio"], folder, port + (19 if narrow else 90))
        self.zeniths: list[Zenith] = []

    def check(self, ok: bool, what: str) -> bool:
        self.passed += bool(ok)
        self.failed += not ok
        print(f"  {'ok  ' if ok else 'FAIL'} {self.name}: {what}", flush=True)
        return bool(ok)

    def zenith(self, *options) -> Zenith:
        z = Zenith(self.tools["godot"], self.tools["factorio"], self.dir, self.port + self.step * (len(self.zeniths) % 4 if self.step == 4 else len(self.zeniths)), *options)
        self.zeniths.append(z)
        return z

    def saves(self) -> pathlib.Path:
        folder = self.dir / "user/APPDATA/Factorio/saves"
        folder.mkdir(parents=True, exist_ok=True)
        return folder

    def world(self, name: str) -> pathlib.Path:
        """A save as a player of Factorio has it: a character with armour, ammo, requests, filters, a quickbar."""
        to = self.saves() / (name + ".zip")
        shutil.copyfile(self.tools["plain"], to)
        return to

    def close(self):
        for z in self.zeniths:
            if z.p.poll() is None:
                z.kill()
        self.factorio.kill()


def with_level(src: pathlib.Path, dst: pathlib.Path):
    """A copy of a save with the check's level script after the world's own."""
    with zipfile.ZipFile(src) as a, zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as b:
        for i in a.infolist():
            data = a.read(i)
            if i.filename.endswith("/control.lua"):
                data = b"require('__base__/script/freeplay/control.lua')\n" + LEVEL.read_bytes()
            b.writestr(i, data)


def make_plain(exe: pathlib.Path, folder: pathlib.Path, port: int) -> pathlib.Path:
    f = Factorio(exe, folder, port)
    raw, seed, plain = (f.data / "saves" / n for n in ("raw.zip", "seed.zip", "plain.zip"))
    shutil.copyfile(exe.parents[2] / "data" / SCENE, raw)
    try:
        f.start(raw)
        f.stop()
        with_level(raw, seed)
        shutil.copyfile(seed, plain)
        f.start(plain)
        f.lua("rcon.print(1)")
        said = f.lua("remote.call('saves-in-place', 'fill', 78, 128) rcon.print('filled')")
        f.stop()
    finally:
        f.kill()
    if "filled" not in said:
        raise Failed("the test world wasn't made: " + said)
    return plain


def the_same(case: Case, before: dict, after: dict, what: str, moved=False, but: dict | None = None) -> None:
    """One player, one character, and everything it had. `but`: items that are to differ."""
    p, q = before["players"][0], after["players"][0]
    want = {**p["items"], **(but or {})}
    want = {k: v for k, v in want.items() if v}
    case.check(q["controller"] == "character" and len(after["players"]) == 1 and (len(after["characters"]) == 1 or q.get("vehicle")) and all(c["owned"] for c in after["characters"]),
               f"{what}: the player is back in their own character, and there is no other: {q['controller']}, {len(after['characters'])}")
    case.check(q["items"] == want, f"{what}: everything they carried" + ("" if q["items"] == want else f": {q['items']} instead of {want}"))
    kept = ("filters", "grid", "requests", "quick", "running")
    case.check(all(p.get(k) == q.get(k) for k in kept), f"{what}: armour grid, filters, requests, quickbar"
               + "".join(f"; {k}: {q.get(k)} instead of {p.get(k)}" for k in kept if p.get(k) != q.get(k)))
    if not moved:
        case.check(abs(p["x"] - q["x"]) < 1 and abs(p["y"] - q["y"]) < 1 and p["surface"] == q["surface"], f"{what}: where they stood ({q['x']:.1f}, {q['y']:.1f})")


# --- the cases --------------------------------------------------------------------------------------------------------

def case_round(c: Case):
    path = c.world("Wörld é")
    first = path.read_bytes()
    before = c.factorio.read(path, "before")
    z = c.zenith()
    at = z.play(path)
    c.check(pathlib.Path(at["world"]) == path and pathlib.Path(at["working"]) != path, "Zenith plays a copy of the save")
    unit = z.do("settled")["unit"]
    z.lua('local c = storage.f3d.puppet c.insert{name="coal", count=11} c.teleport(c.surface.find_non_colliding_position("character", {60, 100}, 60, 0.5))')
    c.check(path.read_bytes() == first, "the save is untouched while it is played")
    asked, _, done = z.save("cancel")
    c.check(asked["window"] == "Overwrite" and path.read_bytes() == first, "Save game asks; Cancel leaves the save")
    _, _, done = z.save("plain")
    c.check(done["ok"] and done["said"].startswith("Saved") and path.read_bytes() != first, f"Save without a backup: {done['said']}")
    kept = z.do("backups")
    c.check(len(kept) == 1 and pathlib.Path(kept[0]["path"]).read_bytes() == first, "the untouched save is in the backups all the same")
    time.sleep(1)
    now = z.do("settled")
    c.check(now["unit"] not in (0, unit), f"the game goes on, with a character: {unit} -> {now['unit']}")
    one = c.factorio.read(path, "one")
    the_same(c, before, one, "after Zenith, in Factorio alone", moved=True, but={"main:coal": 44})
    c.check(abs(one["players"][0]["x"] - 60) < 6 and abs(one["players"][0]["y"] - 100) < 6, "and they stand where they went")
    # Back up and save, then leave with a save.
    z.lua('storage.f3d.puppet.remove_item{name="iron-plate", count=7}')
    _, _, done = z.save("backup")
    c.check(done["ok"] and len(z.do("backups")) == 2, "Back up and save: a second backup")
    z.lua('storage.f3d.puppet.insert{name="stone", count=3}')
    asked = z.do("begin", "exit")
    c.check(asked["window"] == "Overwrite" and "first?" in asked["text"], f"leaving asks once: {asked['window']} {asked['text'][:120]}")
    z.do("press", "plain")
    left = z.do("settled")
    c.check(left["state"] == 0 and left["ok"], f"Save and exit: back in the menu ({left['text'][:80]})")
    two = c.factorio.read(path, "two")
    the_same(c, before, two, "after Save and exit", moved=True, but={"main:coal": 44, "main:iron-plate": before["players"][0]["items"]["main:iron-plate"] - 7, "main:stone": 3})
    # Factorio plays on, and Zenith after it.
    c.factorio.start(path)
    c.factorio.lua("rcon.print(1)")
    c.factorio.lua('game.surfaces[1].create_entity{name="steel-chest", position=game.surfaces[1].find_non_colliding_position("steel-chest", {60, 90}, 60, 1), force="player"}.insert{name="coal", count=123}')
    c.factorio.stop()
    z.play(path)
    chest = z.lua('rcon.print(game.surfaces[1].find_entities_filtered{name="steel-chest"}[1].get_item_count("coal"))')
    c.check(chest == "123", f"what was built in Factorio is there in Zenith: {chest}")
    asked, _, done = z.save("plain", tick=True)
    c.check(asked["window"] == "Overwrite" and done["ok"], "saved, and ticked")
    asked, _, done = z.save("plain")
    c.check(asked["window"] == "" and done["ok"], "ticked: not asked again")
    three = c.factorio.read(path, "three")
    the_same(c, two, three, "after the second time in Zenith", moved=True)
    z.end()


def case_car(c: Case):
    path = c.world("Car")
    before = c.factorio.read(path, "before")
    z = c.zenith()
    z.play(path)
    z.lua('''local c = storage.f3d.puppet local f = c.surface
        local v = f.create_entity{name="car", position=f.find_non_colliding_position("car", c.position, 60, 1), force=c.force} v.insert{name="coal", count=9} v.set_driver(c) c.health = 99
        game.speed = 1''')
    z.do("rcon", "/f3d-pause off")
    _, _, done = z.save("plain")
    c.check(done["ok"], "saved while driving: " + done["said"])
    time.sleep(1)
    c.check(z.lua("local c = storage.f3d.puppet rcon.print(c and c.vehicle and c.vehicle.name or 'on foot')") == "car", "the player in Zenith still drives")
    after = c.factorio.read(path, "after")
    c.check(after["players"][0].get("vehicle") == "car" and after["speed"] == 1, f"in Factorio they sit in the car: {after['players'][0].get('vehicle')}")
    the_same(c, before, after, "car", moved=True)
    # The window is closed: saved as ticked, else asked.
    z.do("begin", "close")
    z.send("press_only", "plain")
    z.p.wait(120)
    again = c.factorio.read(path, "again")
    the_same(c, before, again, "closing the window", moved=True)


def case_own(c: Case):
    z = c.zenith()
    path = c.saves() / "Neu.zip"
    a = z.do("create", "Neu", path.as_posix())
    if not c.check(a["ok"] and path.exists(), f"a new world is made in Factorio's saves folder: {a['said']}"):
        return
    z.lua("rcon.print(1)")
    z.lua('local c = storage.f3d.puppet c.insert{name="modular-armor"} c.insert{name="coal", count=44} c.teleport(c.surface.find_non_colliding_position("character", {30, -12}, 60, 0.5))')
    asked, _, done = z.save("plain")
    c.check(asked["window"] == "Overwrite" and done["ok"], f"it is asked about as any: {done['said']}")
    c.check(z.do("backups") == [], "made in Zenith: no copy is kept unasked")
    got = read_own(c, path, "own")
    p = got["players"][0]
    c.check(p["items"].get("main:coal", 0) == 44 and p["items"].get("armor:modular-armor") == 1 and abs(p["x"] - 30) < 6 and len(got["characters"]) == 1,
            f"its first player in Factorio is Zenith's character: {p['items']} at {p['x']:.0f}, {p['y']:.0f}; {len(got['characters'])} character")
    # Driving, and riding along: in the seat still, in Zenith and in Factorio alone.
    for seat in ("driver", "passenger"):
        z.lua(f'''local c = storage.f3d.puppet local f = c.surface if c.vehicle then c.vehicle.destroy() end
            local v = f.create_entity{{name="car", position=f.find_non_colliding_position("car", c.position, 60, 1), force=c.force}} v.set_{seat}(c)''')
        _, _, done = z.save("plain")
        time.sleep(1)
        c.check(done["ok"] and z.lua("rcon.print(storage.f3d.puppet.vehicle and 'seated' or 'on foot')") == "seated", f"saved as a car's {seat}: {done['said']}")
        p = read_own(c, path, seat)["players"][0]
        c.check(p["items"].get("main:coal", 0) == 44 and p["items"].get("armor:modular-armor") == 1 and p.get("vehicle") == "car",
                f"its first player is that {seat}: {p['items']}, in {p.get('vehicle')}")
    z.end()


def read_own(c: Case, path: pathlib.Path, tag: str) -> dict:
    """A world made in Zenith, read with the check's script behind the world's own (which Zenith added its lines to)."""
    return c.factorio.read(level_behind(path, c.dir / f"{tag}-read.zip"), tag)


def case_hub(c: Case):
    if not (c.tools["factorio"].parents[2] / "data/space-age").is_dir():
        print("  skip hub: this Factorio has no Space Age")
        return
    z = c.zenith()
    mods = [{"name": n, "enabled": True} for n in ("base", "space-age", "quality", "elevated-rails", "recycler")]
    (c.factorio.data / "mods/mod-list.json").write_text(json.dumps({"mods": mods}), encoding="utf-8")
    (z.data / "mods/mod-list.json").write_text(json.dumps({"mods": [*mods, {"name": "factorio-3d-bridge", "enabled": True}]}), encoding="utf-8")
    path = c.saves() / "Orbit.zip"
    a = z.do("create", "Orbit", path.as_posix())
    if not c.check(a["ok"] and path.exists(), f"a new world with Space Age: {a['said']}"):
        return
    z.lua("rcon.print(1)")
    where = "local c = storage.f3d.puppet rcon.print(c and c.valid and c.hub and 'hub' or c and c.valid and c.surface.name or 'nobody')"
    z.lua('''local c = storage.f3d.puppet c.insert{name="modular-armor"} c.insert{name="coal", count=44}
        local p = c.force.create_space_platform{name="Orbit", planet="nauvis", starter_pack="space-platform-starter-pack"} p.apply_starter_pack()
        local h = p.hub c.teleport(p.surface.find_non_colliding_position("character", h.position, 16, 0.5) or h.position, p.surface)
        local pod = h.create_cargo_pod() pod.set_passenger(c) pod.cargo_pod_destination = {type=defines.cargo_destination.station, station=h}
        pod.force_finish_ascending() pod.force_finish_descending()''')
    c.check(z.lua(where) == "hub", "the character is in a platform's hub")
    _, _, done = z.save("plain")
    time.sleep(1)
    c.check(done["ok"] and z.lua(where) == "hub", f"saved, and in the hub again: {done['said']}, {z.lua(where)}")
    z.end()
    got = read_own(c, path, "hub")
    p = got["players"][0]
    c.check(p["items"].get("main:coal", 0) == 44 and p["items"].get("armor:modular-armor") == 1 and p["surface"].startswith("platform"),
            f"its first player in Factorio is Zenith's character: {p['items']} on {p['surface']}")
    c.check(p.get("hub") is True, f"and is in the hub: {p.get('hub')}")


def case_remote(c: Case):
    path = c.world("Zug")
    before = c.factorio.read(path, "before")
    z = c.zenith()
    z.play(path)
    at = json.loads(z.lua('''local c = storage.f3d.puppet local f = c.surface local p = f.find_non_colliding_position("rocket-silo", c.position, 200, 2)
        local x, y = math.floor(p.x / 2) * 2 + 1, math.floor(p.y / 2) * 2 + 1
        for i = -4, 4, 2 do f.create_entity{name="straight-rail", position={x + i, y}, direction=defines.direction.east, force=c.force} end
        local l = f.create_entity{name="locomotive", position={x, y}, direction=defines.direction.east, force=c.force} l.insert{name="coal", count=9}
        rcon.print(helpers.table_to_json{u=l.unit_number, x=math.floor(l.position.x * 256), y=math.floor(l.position.y * 256)})'''))
    driver = f"local l = game.surfaces[1].find_entities_filtered{{type='locomotive', position={{{at['x'] / 256}, {at['y'] / 256}}}, radius=3}}[1] rcon.print(l.get_driver() and 'driven' or 'empty')"
    start = ("drive_remotely", at["u"], at["x"] / 256, at["y"] / 256)
    z.do(*start)
    time.sleep(1)
    c.check(z.lua(driver) == "driven", "a train is driven remotely")
    z.save("plain")
    # A key held: such a message may still be on its way when the save ends the drive.
    z.do("send", {"t": "drive", "rd": 1, "rv": 1, "a": 1, "s": 0, **at})
    time.sleep(1)
    c.check(z.lua(driver) == "empty" and z.do("driving") == 0, "saved: the drive has ended, and a late message doesn't seat the driver again")
    z.do(*start)
    time.sleep(1)
    c.check(z.lua(driver) == "driven" and z.do("driving") == at["u"], "and can be started again")
    z.do("begin", "close")
    z.send("press_only", "plain")
    z.p.wait(120)
    after = c.factorio.read(path, "after")
    c.check(not after["seated"], f"in Factorio nobody sits in the locomotive: {after['seated']}")
    the_same(c, before, after, "closed while driving remotely", moved=True)


def level_behind(path: pathlib.Path, to: pathlib.Path) -> pathlib.Path:
    """A copy with the check's script behind the world's own (which Zenith added its lines to)."""
    with zipfile.ZipFile(path) as s, zipfile.ZipFile(to, "w", zipfile.ZIP_DEFLATED) as d:
        for i in s.infolist():
            data = s.read(i)
            d.writestr(i, data + b"\n" + LEVEL.read_bytes() if i.filename.endswith("/control.lua") else data)
    return to


def case_alone(c: Case):
    """Zenith -> Factorio in single player with the bridge on -> Zenith. With 0.3.3's bridge there nothing is noted: both
    characters stay, and /f3d-player puts them together. (The way back needs a save out of single player: see the skip below.)"""
    z = c.zenith()
    path = c.saves() / "Allein.zip"
    a = z.do("create", "Allein", path.as_posix())
    if not c.check(a["ok"] and path.exists(), f"a new world is made: {a['said']}"):
        return
    z.lua("rcon.print(1)")
    z.lua('storage.f3d.puppet.insert{name="iron-gear-wheel", count=44}')
    z.save("plain")
    z.end()
    ask = """local s = storage.f3d local c = s.puppet local n = 0 for _ in pairs(game.surfaces[1].find_entities_filtered{type="character"}) do n = n + 1 end
        rcon.print(helpers.table_to_json({owner = s.owner_index or 0, held = s.held_for or 0, all = n, name = game.get_player(1) and game.get_player(1).name or "",
        gears = c and c.valid and c.get_item_count("iron-gear-wheel") or -1, coal = c and c.valid and c.get_item_count("coal") or -1,
        x = c and c.valid and c.position.x or 0}))"""
    for version in (None, "v0.3.3"):
        what = "this bridge" if version is None else version
        if version and subprocess.run(["git", "-C", str(ROOT), "rev-parse", "-q", "--verify", version + "^{commit}"], capture_output=True, creationflags=HIDDEN).returncode:
            print(f"  skip alone: {what}: this copy of the repository doesn't have that release", flush=True)
            continue
        f = c.factorio = Factorio(c.tools["factorio"], c.dir / ("alone-" + what.replace(" ", "-")), c.port + 95)
        f.bridge(version)
        there, saved = f.play(level_behind(path, f.dir / "in.zip"), "allein")
        p = there["players"][0]
        c.check("factorio-3d-bridge" in there["mods"] and p["items"].get("main:iron-gear-wheel") == 44 and p["items"].get("main:coal") == 55,
                f"{what}: played in Factorio by {p['name']!r} with Zenith's things: {p['items']}")
        if not saved.exists():  # (2.1.28 writes no autosave under --test-save, and there is no other single player without a window)
            print(f"  skip alone: {what}: the way back into Zenith isn't checked, Factorio saved nothing", flush=True)
            continue
        # What a server finds before anybody plays there: whether the logged-off character's LuaEntity is still valid.
        f.start(saved)
        f.lua("rcon.print(1)")
        print("       the bridge's reference to the player's character on a server: "
              + rcon(f.port, "x", "/sc __factorio-3d-bridge__ local p = storage.f3d.puppet rcon.print(p and tostring(p.valid) or 'none')").strip(), flush=True)
        f.kill()
        back = c.saves() / f"Allein {what}.zip"
        shutil.copyfile(saved, back)
        z = c.zenith()
        z.play(back)
        got = json.loads(z.lua(ask))
        if version is not None:
            c.check(got["owner"] == 0, f"{what}: nothing was noted, nobody is taken by name: {got}")
            z.do("rcon", "/f3d-player 1")
            got = json.loads(z.lua(ask))
        c.check(got["owner"] == 1 and got["held"] == 1 and got["all"] == 1 and got["gears"] == 44 and got["coal"] == 55 and abs(got["x"] - p["x"]) < 3,
                f"{what}: Zenith plays that player, with everything, where they were: {got}, {p['x']:.1f}")
        z.end()


def case_changed(c: Case):
    path = c.world("Both")
    z = c.zenith()
    z.play(path)
    c.factorio.start(path)
    c.factorio.lua("rcon.print(1)")
    c.factorio.lua('game.players[1].insert{name="coal", count=1}')
    c.factorio.stop()
    theirs = path.read_bytes()
    asked, _, _ = z.save("cancel")
    c.check(asked["window"] == "Changed" and path.read_bytes() == theirs, f"played in Factorio meanwhile: asked, and Cancel keeps that: {asked['window']}")
    z.do("begin", "save")
    z.do("press", "new")
    z.do("press", "SaveAsConfirm", False, "Both in Zenith")
    done = z.do("settled")
    mine = c.saves() / "Zenith/Both in Zenith.zip"
    c.check(done["ok"] and mine.exists() and path.read_bytes() == theirs, "saved as a new world, both are there")
    z.end()
    if mine.exists():
        the_same(c, c.factorio.read(path, "theirs"), c.factorio.read(mine, "mine"), "the new world", moved=True, but={"main:coal": 33})


def big_world(c: Case, z: Zenith, name: str) -> pathlib.Path:
    """A new world with a few thousand chunks, saved once: writing it takes a second or two."""
    path = c.saves() / (name + ".zip")
    a = z.do("create", name, path.as_posix())
    if not a["ok"]:
        raise Failed(f"the big world wasn't made: {a['said']}")
    z.at = a
    z.lua("rcon.print(1)")
    z.lua(f"local s = game.surfaces[1] s.request_to_generate_chunks({{0, 0}}, {c.tools['chunks']}) s.force_generate_chunk_requests()")
    z.do("rcon", "/version")  # (answered once the chunks are there)
    z.save("plain")
    started = time.time()
    _, _, done = z.save("plain")
    c.check(done["ok"] and done["said"].startswith("Saved"), f"a world of {path.stat().st_size / 1e6:.0f} MB: saved in {time.time() - started:.1f} s ({done['said'] or done['text'][:200]})")
    return path


def case_killed(c: Case):
    z = c.zenith()
    path = big_world(c, z, "Killed")
    first = path.read_bytes()
    half = pathlib.Path(z.at["working"]).with_suffix(".tmp.zip")
    z.do("begin", "save")
    z.send("press_only", "plain")
    end = time.time() + 30
    while not half.exists() and time.time() < end:
        time.sleep(0.002)
    caught = half.exists()
    end_now(z.at["pid"])
    z.answer()
    end = time.time() + 30
    said = z.do("asked")
    while "stopped" not in said["text"] and time.time() < end:
        time.sleep(0.3)
        said = z.do("asked")
    c.check(caught and path.read_bytes() == first, f"Factorio killed while it writes ({half.stat().st_size if half.exists() else 0} bytes of it there): the save is as it was")
    c.check(said["window"] == "Message" and "stopped" in said["text"], f"the player is told, once: {said['window']} {said['text'][:60]!r}")
    kept = [w for w in z.do("worlds") if w[0] == "kept"]
    a = z.do("play", path.as_posix())
    c.check(a["ok"] and not list(path.parent.glob("*.zenith-*")), f"and it can be played on; nothing left beside it, {len(kept)} kept")
    z.end()


def case_ended(c: Case):
    z = c.zenith()
    big = big_world(c, z, "Ended")
    z.end()
    states = []
    for i, wait in enumerate(c.tools["waits"]):
        path = c.saves() / f"Ended {i}.zip"
        shutil.copyfile(big, path)
        first = path.read_bytes()
        z = c.zenith()
        at = z.play(path)
        z.do("begin", "save")
        z.send("press_only", "plain")
        z.answer()
        time.sleep(wait)
        end_now(at["me"])
        z.p.wait(120)
        left = [f.name.split(".zip")[1] for f in path.parent.glob("*.zenith-*")]
        now = path.read_bytes()
        states.append("as it was" if now == first else "saved")
        c.check(whole(path), f"Zenith ended {wait:.1f} s into a save: the save is whole, {states[-1]}{', left beside it: ' + left[0] if left else ''}")
        end = time.time() + 20
        while running(at["pid"]) and time.time() < end:
            time.sleep(0.2)
        c.check(not running(at["pid"]), "and its server ends too")
    c.check(states[0] == "as it was" and states[-1] == "saved", f"ended before and after the save was written: {states}")
    z = c.zenith()
    for i in range(len(states)):
        z.play(c.saves() / f"Ended {i}.zip")
        z.do("begin", "exit")
        z.do("press", "DontSave")
        z.do("settled")
    kept = [w[1] for w in z.do("worlds") if w[0] == "kept"]
    c.check(not list(c.saves().glob("*.zenith-*")), f"played again: nothing left beside them; kept because it never got into its save: {kept}")
    z.end()


def end_now(pid: int) -> None:
    if pid > 0:  # (0 or below is no program: off Windows a whole group, or all the user has)
        os.kill(pid, 9)


def running(pid: int) -> bool:
    if os.name != "nt":
        return pathlib.Path(f"/proc/{pid}").exists()
    said = subprocess.run(["tasklist", "/FI", f"PID eq {pid}", "/NH"], capture_output=True, creationflags=HIDDEN).stdout.decode("utf-8", "replace")
    return str(pid) in said


def whole(path: pathlib.Path) -> bool:
    try:
        with zipfile.ZipFile(path) as a:
            return a.testzip() is None and any("level.dat" in n for n in a.namelist())
    except (zipfile.BadZipFile, OSError):
        return False


def case_copy(c: Case):
    path = c.world("Copied")
    first = path.read_bytes()
    mine = c.dir / "zenith-saves/Copied.zip"
    mine.parent.mkdir(exist_ok=True)
    shutil.copyfile(path, mine)
    z = c.zenith("--save-mode=copy")
    at = z.play(mine)
    c.check(pathlib.Path(at["working"]) == mine, "always a copy: the server runs on Zenith's own save, as before")
    asked = z.do("begin", "save")
    c.check(asked["window"] == "" and mine.read_bytes() != first and path.read_bytes() == first, f"Save game asks nothing and writes only that: {asked}")
    z.end()


def case_over(c: Case):
    """Save as over another world, whatever was ticked for that one before."""
    a, b = c.world("Mine"), c.world("Ticked")
    z = c.zenith()
    z.play(b)
    _, _, done = z.save("plain", tick=True)
    z.do("begin", "exit")
    z.do("press", "DontSave")
    z.do("settled")
    theirs = b.read_bytes()
    kept = len(z.do("backups"))
    z.play(a)
    z.do("begin", "save_as")
    asked = z.do("press", "SaveAsConfirm", False, "Ticked")
    c.check(asked["window"] != "" and b.read_bytes() == theirs,
            f"Save as over another world that was ticked is asked about: window {asked['window']!r}, that world {'as it was' if b.read_bytes() == theirs else 'REPLACED'}, backups {kept} -> {len(z.do('backups'))}")
    if asked["window"]:
        z.do("press", "cancel")
    z.do("settled")
    z.end()
    # Save as over a world, then "Save as a new world" there: which one is played on.
    z = c.zenith()
    d = c.world("Another")
    theirs = d.read_bytes()
    z.play(a)
    z.do("begin", "save_as")
    z.do("press", "SaveAsConfirm", False, "Another")
    z.do("press", "new")
    z.do("press", "SaveAsConfirm", False, "Rather this")
    z.do("settled")
    c.check((c.saves() / "Zenith/Rather this.zip").exists() and d.read_bytes() == theirs, "saved as a new world instead")
    asked = z.do("begin", "save")
    c.check("Rather this" in asked["text"], f"the next Save game is for that one: {asked['text'][:110]}")
    z.do("press", "plain")
    z.do("settled")
    c.check(d.read_bytes() == theirs, "and the other world is as it was")
    z.end()


def case_odd(c: Case):
    """Names and places a player has, and the game as it can be while it is saved."""
    z = c.zenith()
    path = c.world("Bob's #1 & 50% (a) [b]=x;^!")
    sub = c.saves() / "Old & gone" / "Déjà vu 世界.zip"
    long = c.saves() / ("L" * 120 + ".zip")
    dot = c.saves() / "Ends with a dot and a space. .zip"
    sub.parent.mkdir(exist_ok=True)
    for p in (sub, long, dot):
        shutil.copyfile(path, p)
    before = c.factorio.read(path, "before")
    z.do("load", path.as_posix())
    at = z.do("playing")
    if not c.check(at["ok"], f"played from the list: {path.name} {at['said'][:200]}"):
        return
    z.lua("rcon.print(1)")
    # Twice at once, and paused.
    z.do("rcon", "/f3d-pause on")
    asked = z.do("begin", "save")
    done = z.do("press_hasty", "plain")
    c.check(asked["window"] == "Overwrite" and done["ok"] and done["window"] == "" and done["said"].startswith("Saved") and whole(path), f"saved while paused, the buttons pressed again meanwhile: {done['said']}, {done['window']} {done['text'][:100]}")
    c.check(z.lua("rcon.print(tostring(game.tick_paused))") == "true", "and it is paused again")
    z.do("rcon", "/f3d-pause off")
    time.sleep(1)
    c.check(z.lua("local p = storage.f3d.puppet rcon.print(p and p.valid and p.get_item_count('coal') or -1)") == "33", "and goes on with the character")
    the_same(c, before, c.factorio.read(path, "paused"), "saved while paused")
    # Three saves right after each other, with something being made and the second gun in hand.
    z.lua('local c = storage.f3d.puppet c.insert{name="copper-plate", count=40} c.begin_crafting{recipe="copper-cable", count=30} c.get_inventory(defines.inventory.character_guns)[2].set_stack{name="pistol"} c.selected_gun_index = 2')
    state = 'local c = storage.f3d.puppet rcon.print(math.floor(c.position.x) .. "," .. math.floor(c.position.y) .. " gun " .. c.selected_gun_index .. " making " .. tostring(c.crafting_queue_size > 0))'
    was = z.lua(state)
    for i in range(3):
        _, _, done = z.save("plain")
        c.check(done["said"].startswith("Saved") and done["window"] == "", f"save {i + 1} right after the last: {done['window']} {done['text'][:160]}")
    time.sleep(0.5)
    now = z.lua(state)
    c.check(now == was, f"and the player in Zenith is as before: {was} -> {now}")
    z.lua('local c = storage.f3d.puppet while c.crafting_queue_size > 0 do c.cancel_crafting{index = 1, count = 999} end c.get_inventory(defines.inventory.character_guns)[2].clear() c.remove_item{name="copper-plate", count=999} c.remove_item{name="copper-cable", count=999}')
    # On another surface.
    z.lua('local c = storage.f3d.puppet local s = game.create_surface("elsewhere") s.request_to_generate_chunks({0, 0}, 2) s.force_generate_chunk_requests() c.teleport({3, 4}, s)')
    time.sleep(1)
    _, _, done = z.save("plain")
    c.check(done["said"].startswith("Saved"), f"saved on another surface: {done['text'][:160]}")
    got = c.factorio.read(path, "elsewhere")
    c.check(got["players"][0]["surface"] == "elsewhere", f"the player is there in Factorio: {got['players'][0]['surface']}")
    the_same(c, before, got, "on another surface", moved=True)
    # The next world, from the game; its folder is gone when it is saved.
    asked = z.do("load", sub.as_posix())
    c.check(asked["window"] == "Overwrite", f"another world from the game asks: {asked['window']} {asked['text'][:120]}")
    z.do("press_only", "DontSave")
    at = z.do("playing")
    if not c.check(at["ok"] and pathlib.Path(at["world"]) == sub, f"played from a folder of the saves folder: {at['world']} {at['said'][:200]}"):
        return
    shutil.rmtree(sub.parent)
    z.lua("rcon.print(1)")
    asked, _, done = z.save("plain")
    c.check(done["said"].startswith("Saved") and sub.exists() and whole(sub), f"the save's folder was deleted meanwhile: {asked['window']!r} {done['said']} {done['text'][:120]}")
    # Dead.
    z.lua("storage.f3d.puppet.die()")
    time.sleep(1)
    _, _, done = z.save("plain")
    c.check(done["said"].startswith("Saved") and whole(sub), f"saved while dead: {done['text'][:160]}")
    got = c.factorio.read(sub, "dead")
    print("       dead, in Factorio alone:", got["players"][0]["controller"], got["players"][0]["items"], len(got["characters"]), flush=True)
    for p in (long, dot):
        z.do("load", p.as_posix())
        z.do("press_only", "DontSave")
        at = z.do("playing")
        if c.check(at["ok"], f"played: {p.name[:40]}: {at['said'][:200]}"):
            z.lua("rcon.print(1)")
            first = p.read_bytes()
            _, _, done = z.save("backup")
            c.check(done["said"].startswith("Saved") and p.read_bytes() != first, f"and saved with a backup: {done['window']} {done['text'][:200]}")
        else:
            return
    c.check(z.do("latest")[0] == dot.as_posix(), f"Continue: {z.do('latest')}")
    c.check(not list(c.saves().rglob("*.zenith-*")), "nothing left beside them")
    z.end()


def case_later(c: Case):
    """An autosave of Zenith's loaded after the world was saved again, and what is kept when the window is closed twice."""
    path = c.world("Later")
    settings = c.dir / "user/APPDATA/Godot/app_userdata/Zenith/settings.cfg"
    settings.parent.mkdir(parents=True, exist_ok=True)
    settings.write_text("[factorio]\nautosave_interval=1\n", encoding="utf-8")
    z = c.zenith()
    z.play(path)
    end = time.time() + 100
    autos = []
    while not (autos and whole(autos[0])) and time.time() < end:
        time.sleep(0.2)
        autos = list(pathlib.Path(z.at["working"]).parent.glob("_autosave?.zip"))
    if not c.check(bool(autos), "an autosave of Zenith's is beside the played copy"):
        return
    auto = autos[0]
    time.sleep(2)
    z.lua('storage.f3d.puppet.insert{name="stone", count=9}')
    _, _, done = z.save("plain")
    z.do("begin", "exit")
    z.do("press", "DontSave")
    z.do("settled")
    theirs = path.read_bytes()
    listed = [w for w in z.do("worlds") if w[0] == "autosave"]
    at = z.play(auto)
    c.check(pathlib.Path(at["world"]) == path, f"loaded, it is that world's: {listed} {at['world']}")
    asked = z.do("begin", "save")
    c.check(asked["window"] == "Changed", f"saving it says that the world was saved since: {asked['window']!r}: {asked['text'][:200]}")
    z.do("press", "cancel")
    c.check(path.read_bytes() == theirs, "Cancel leaves the save")
    # Closed twice: kept, and Continue has it.
    z.do("settled")
    z.lua('storage.f3d.puppet.insert{name="wood", count=21}')
    z.do("begin", "close")
    z.send("begin", "close")
    z.p.wait(120)
    c.check(path.read_bytes() == theirs, "closed twice: the save is as it was")
    z = c.zenith()
    last = z.do("latest")
    c.check("/kept/" in last[0] and last[1] == "Later", f"Continue has what was played: {last}")
    at = z.play(pathlib.Path(last[0]))
    c.check(int(z.lua("rcon.print(storage.f3d.puppet.get_item_count('wood'))")) >= 21, "with what was picked up")
    asked, _, done = z.save("cancel")
    print("       kept, asked:", asked, flush=True)
    c.check(path.read_bytes() == theirs, "and the save still untouched")
    z.end()


def tick(z: Zenith) -> int:
    return int(z.lua("rcon.print(game.tick)"))


def stands(c: Case, z: Zenith, what: str, seconds=3.0):
    a = tick(z)
    time.sleep(seconds)
    b = tick(z)
    c.check(a == b, f"{what}: the game stands still for {seconds:.0f} s: tick {a} -> {b}")


def goes(c: Case, z: Zenith, what: str):
    a = tick(z)
    time.sleep(1.5)
    b = tick(z)
    now = z.do("pause_settled")
    c.check(b - a > 45 and not now["paused"] and now["connected"] and now["ready"], f"{what}: the game goes on: tick {a} -> {b}, {now}")


def gone(c: Case, pid: int, what: str):
    end = time.time() + 30
    while running(pid) and time.time() < end:
        time.sleep(0.2)
    c.check(not running(pid), what)


def case_pause(c: Case):
    """The game stands still while Zenith's menu is open, and goes on however the menu is closed or the world is saved."""
    path = c.world("Paused")
    z = c.zenith()
    z.play(path)
    now = z.do("esc")
    if not c.check(now["paused"] and now["open"], f"the menu opened: paused: {now}"):
        return
    stands(c, z, "menu open")
    said = z.do("rcon", "/f3d-pause check").strip()
    c.check(said == "paused 0", f"the bridge says so too: {said}")
    time.sleep(8)  # (longer than the client's own timeout)
    stands(c, z, "after 14 s", 1.0)
    z.do("esc")
    goes(c, z, "closed")
    for times, gap in ((2, 0.0), (2, 0.04), (2, 0.06), (2, 0.1), (4, 0.05), (6, 0.03)):
        now = z.do("esc", times, gap)
        goes(c, z, f"Esc {times} times, {gap * 1000:.0f} ms apart")
    now = z.do("esc", 3, 0.05)
    c.check(now["paused"], f"Esc 3 times: the menu is open and the game paused: {now}")
    z.do("esc")
    now = z.do("esc", 1, 0.0, True)
    c.check(now["open"] and not now["paused"], f"the answer to the pause got lost: {now}")
    goes(c, z, "the answer lost, the menu still open")
    z.do("esc")
    goes(c, z, "and closed")
    # Saved from the paused menu.
    z.lua('storage.f3d.puppet.insert{name="stone", count=5}')
    z.do("esc")
    asked, _, done = z.save("cancel")
    now = z.do("pause_settled")
    c.check(asked["window"] == "Overwrite" and now["paused"], f"Save game, cancelled: still paused: {now}")
    _, _, done = z.save("plain")
    c.check(done["ok"] and done["said"].startswith("Saved") and whole(path), f"Save game while paused: {done['said']} {done['text'][:160]}")
    goes(c, z, "saved, the menu closed")
    c.check(z.lua("rcon.print(storage.f3d.puppet.get_item_count('stone'))") == "5", "with the character and its things")
    c.check(c.factorio.read(path, "paused")["players"][0]["items"].get("main:stone") == 5, "and Factorio alone finds them in the save")
    z.do("esc")
    z.do("begin", "save_as")
    z.do("press", "SaveAsConfirm", False, "Paused again")
    done = z.do("settled")
    c.check((c.saves() / "Zenith/Paused again.zip").exists(), f"Save as while paused: {done['said']} {done['text'][:160]}")
    goes(c, z, "saved as another")
    z.end()


def case_pause_left(c: Case):
    """Left, quit and killed while the game is paused, and a world that was saved so."""
    path = c.world("Left")
    z = c.zenith()
    at = z.play(path)
    c.check(z.do("esc")["paused"], "paused")
    z.do("begin", "exit")
    z.do("press", "DontSave")
    left = z.do("settled")
    c.check(left["state"] == 0, f"Exit to menu while paused: {left}")
    gone(c, at["pid"], "and the server has ended")
    at = z.play(path)
    goes(c, z, "the world played again")
    c.check(z.do("esc")["paused"], "and paused")
    z.do("begin", "quit")
    z.send("press_only", "DontSave")
    try:
        z.p.wait(60)
    except subprocess.TimeoutExpired:
        c.check(False, "Quit game while paused: Zenith is still there")
    gone(c, at["pid"], "Quit game while paused: both have ended")
    # Zenith ended by force while the game is paused.
    z = c.zenith()
    at = z.play(path)
    c.check(z.do("esc")["paused"], "paused in a new Zenith")
    end_now(at["me"])
    z.p.wait(20)
    gone(c, at["pid"], "Zenith killed while paused: its server ends too")
    z = c.zenith()
    at = z.play(path)
    goes(c, z, "and the world loads and plays")
    z.do("begin", "exit")
    z.do("press", "DontSave")
    z.do("settled")
    # A world written while paused, by whoever.
    c.factorio.start(path)
    c.factorio.lua("rcon.print(1)")
    c.factorio.lua("game.tick_paused = true")
    try:
        c.factorio.stop()
    except subprocess.TimeoutExpired:
        print("       a paused server doesn't end with /quit: no such save made", flush=True)
        c.factorio.kill()
    c.factorio.start(path)
    c.factorio.lua("rcon.print(1)")
    loads = c.factorio.lua("rcon.print(tostring(game.tick_paused))").strip()
    c.factorio.kill()
    print(f"       a world saved while paused loads paused: {loads}", flush=True)
    z.play(path)
    goes(c, z, f"a world saved while paused (loads paused: {loads})")
    z.end()


def case_pause_copy(c: Case):
    """The same with the setting "always play a copy", where Factorio itself saves and quits."""
    path = c.world("Paused copy")
    mine = c.dir / "zenith-saves/Paused copy.zip"
    mine.parent.mkdir(exist_ok=True)
    shutil.copyfile(path, mine)
    z = c.zenith("--save-mode=copy")
    at = z.play(mine)
    first = mine.read_bytes()
    c.check(z.do("esc")["paused"], "a copy: paused")
    z.do("begin", "save")
    done = z.do("settled")
    c.check(mine.read_bytes() != first and done["window"] == "", f"a copy: Save game while paused: {done['text'][:160]}")
    goes(c, z, "a copy, saved")
    z.do("esc")
    z.do("begin", "save_as")
    z.do("press", "SaveAsConfirm", False, "Paused copy 2")
    done = z.do("settled")
    c.check((c.dir / "zenith-saves/Paused copy 2.zip").exists(), f"a copy: Save as while paused: {done['text'][:160]}")
    goes(c, z, "a copy, saved as another")
    z.lua('storage.f3d.puppet.insert{name="wood", count=17}')
    c.check(z.do("esc")["paused"], "a copy: paused again")
    z.do("begin", "exit")
    z.do("press", "SaveConfirm")
    left = z.do("settled")
    c.check(left["state"] == 0, f"a copy: Save and exit while paused: {left['text'][:160]}")
    gone(c, at["pid"], "and the server has ended")
    z.play(mine)
    c.check(z.lua("rcon.print(storage.f3d.puppet.get_item_count('wood'))") == "17", "with what was done last in the save")
    z.end()


def case_crash(c: Case):
    """What was played since the last save is only in the autosaves when Zenith or Factorio crashes, and the next session uses their places."""
    path, other = c.world("Evening"), c.world("Other")
    first = path.read_bytes()
    settings = c.dir / "user/APPDATA/Godot/app_userdata/Zenith/settings.cfg"
    settings.parent.mkdir(parents=True, exist_ok=True)
    settings.write_text("[factorio]\nautosave_interval=1\nautosave_slots=1\n", encoding="utf-8")
    playing, count = c.dir / "zenith-data/playing", "rcon.print(storage.f3d.puppet.get_item_count('stone'))"

    def played(z, stone: int):
        """So much more stone, and the autosave that has it."""
        z.lua("storage.f3d.puppet.insert{name='stone', count=%d}" % stone)
        since, end = time.time(), time.time() + 150
        while time.time() < end:
            autos = [f for f in playing.glob("_autosave*.zip") if f.stat().st_mtime > since and ".tmp" not in f.name and whole(f)]
            if autos:
                return int(z.lua(count))
            time.sleep(0.2)
        raise Failed("no autosave: " + z.tail())

    def killed(z):
        end_now(z.at["me"])
        z.p.wait(120)
        end = time.time() + 60
        while running(z.at["pid"]) and time.time() < end:
            time.sleep(0.2)

    def on(z, answer=None):
        z.at = answer or z.do("playing")
        if not z.at["ok"]:
            raise Failed(f"nothing is played: {z.at['said']}\n{z.tail()}")
        z.lua("rcon.print(1)")
        return int(z.lua(count))

    def kept():
        return sorted(playing.glob("kept/*.zip"))

    start = "--play-in-place=" if c.tools["option"] else "--menu-launch="
    z = c.zenith(start + path.as_posix())
    had = on(z)
    evening = played(z, 9)
    c.check(evening >= had + 9 and path.read_bytes() == first, f"an evening is played and only autosaved ({had} -> {evening} stone)")
    killed(z)
    z = c.zenith(start + path.as_posix())
    now = on(z)
    c.check(now == evening, f"Zenith killed, started again with the save: it goes on from the autosave ({now} stone), and the log says so: "
            + next((x for x in (z.drive / 'out.txt').read_text('utf-8', 'replace').splitlines() if "unexpectedly" in x), "NOTHING"))
    killed(z)
    c.check(len(kept()) == 1 and whole(kept()[0]), f"killed again before anything was saved: {[k.name for k in kept()]}")
    z = c.zenith()
    z.play(other)
    played(z, 1)
    c.check(len(kept()) == 1, "another world is played and autosaved: the evening is still there")
    z.do("begin", "exit")
    z.do("press", "DontSave")
    z.do("settled")
    asked = z.do("go_on", path.as_posix())
    c.check(asked["window"] == "GoOnFrom" and "Zenith ended unexpectedly" in asked["text"], f"with somebody there it is asked: {asked['window']!r}: {asked['text']}")
    z.send("press_only", "kept")
    z.answer()
    now = on(z)
    c.check(now == evening, f"gone on from the autosave: {now} stone")
    night = played(z, 7)
    end_now(z.at["pid"])
    end = time.time() + 30
    said = z.do("asked")
    while "stopped" not in said["text"] and time.time() < end:
        time.sleep(0.3)
        said = z.do("asked")
    asked = z.do("go_on", path.as_posix())
    c.check("Factorio ended unexpectedly" in asked["text"], f"Factorio killed: {asked['text']}")
    z.send("press_only", "kept")
    z.answer()
    now = on(z)
    c.check(now == night, f"and what was played until then goes on: {now} of {night} stone")
    asked, _, done = z.save("plain")
    c.check(done["said"].startswith("Saved") and path.read_bytes() != first and whole(path), f"saved: {done['said']}")
    killed(z)
    z = c.zenith()
    asked = z.do("go_on", path.as_posix())
    now = on(z)
    c.check(asked["window"] == "" and now == night, f"killed after saving: nothing is asked, the save has it all ({now} stone)")
    z.end()


def case_given_up(c: Case):
    other = c.world("Other")
    z = c.zenith()
    caught = 0
    for i, wait in enumerate((0.2, 0.8, 2.0)):
        path = c.saves() / f"Given up {i}.zip"
        a = z.do("give_up", path.stem, path.as_posix(), wait)
        left = sorted(f.name for f in c.saves().iterdir() if f.name.startswith(path.stem))
        if a["making"]:
            caught += 1
            c.check(a["menu"] and a["said"] == "" and a["creator"] > 0 and not running(int(a["creator"])) and not left, f"cancelled {wait} s into its map: Factorio has ended, nothing of it is left: {a}, {left}")
        else:
            c.check(a["menu"] and left == [path.name] and whole(path), f"its map was made within {wait} s: a whole save: {left}")
    c.check(caught > 0, f"{caught} were cancelled while Factorio made the map")
    a = z.do("play", other.as_posix())
    c.check(a["ok"], f"another world starts at once: {a['said']}")
    time.sleep(3)
    c.check(not [f for f in c.saves().glob("Given up*.tmp.zip")], "and no cancelled one comes after it")
    z.end()


# --- the run ----------------------------------------------------------------------------------------------------------

def stones(dump: dict) -> int:
    return max((w["items"].get("main:stone", 0) for w in [*dump["players"], *dump["characters"]]), default=0)


def closed(c: Case, z: Zenith, at: dict, what: str) -> None:
    """Zenith ends by itself, and its server with it."""
    started = time.time()
    try:
        z.p.wait(180)
    except subprocess.TimeoutExpired:
        c.check(False, f"{what}: Zenith ends by itself: {z.tail()}")
        z.kill()
        return
    took = time.time() - started
    end = time.time() + 30
    while running(at["pid"]) and time.time() < end:
        time.sleep(0.2)
    c.check(z.p.returncode == 0 and not running(at["pid"]), f"{what}: Zenith ends by itself ({took:.1f} s), its server too: {z.p.returncode}")


def a_big_one(c: Case, name: str, *options) -> tuple[Zenith, pathlib.Path, dict]:
    path = c.world(name)
    if options:
        mine = c.dir / "zenith-saves" / (name + ".zip")
        mine.parent.mkdir(exist_ok=True)
        shutil.copyfile(path, mine)
        path = mine
    z = c.zenith(*options)
    at = z.play(path)
    z.lua(f"local s = game.surfaces[1] s.request_to_generate_chunks({{0, 0}}, {c.tools['chunks']}) s.force_generate_chunk_requests()")
    z.do("rcon", "/version")
    return z, path, at


def change(c: Case, z: Zenith, n: int) -> None:
    who = "storage.f3d.puppet" if z.lua('rcon.print(storage.f3d.puppet and "yes" or "no")') == "yes" else "game.players[1].character"
    said = z.lua(f'rcon.print({who}.insert{{name="stone", count={n}}})')
    c.check(said == str(n), f"the last change is made: {n} stone ({said})")


def holds_stone(c: Case, path: pathlib.Path, tag: str, n: int, what: str) -> None:
    c.check(whole(path), f"{what}: the save is whole ({path.stat().st_size / 1e6:.0f} MB)")
    got = stones(c.factorio.read(path, tag))
    c.check(got == n, f"{what}: Factorio opens it, with the last change in it: {got} stone")


def case_closing(c: Case):
    z, path, at = a_big_one(c, "In place")
    first = path.read_bytes()
    change(c, z, 7)
    asked = z.do("begin", "save")
    c.check(asked["window"] == "Overwrite", f"in place: Save game asks: {asked['window']}")
    said = z.do("close_while_saving", "plain")
    c.check(said["saving"] and path.read_bytes() == first, f"in place: closed while the save is being written: {said}")
    closed(c, z, at, "in place")
    holds_stone(c, path, "inplace", 7, "in place")

    z, path, at = a_big_one(c, "Asked")
    first = path.read_bytes()
    change(c, z, 17)
    asked = z.do("begin", "close")
    c.check(asked["window"] == "Overwrite", f"the window closed: asked: {asked['window']}")
    z.send("begin", "close")
    closed(c, z, at, "closed again while asked")
    # What was played waits in playing/ for the next start.
    playing = c.dir / "zenith-data" / "playing"
    waits = list(playing.glob("*.zip"))
    note = json.loads((playing / "world.json").read_text(encoding="utf-8")) if (playing / "world.json").is_file() else {}
    c.check(path.read_bytes() == first and len(waits) == 1 and note.get("pending") is True and note.get("name") == "Asked",
            f"closed again while asked: the save untouched, what was played pending: {[w.name for w in waits]}, pending {note.get('pending')}")
    if waits:
        copy = c.dir / "asked-pending.zip"
        shutil.copyfile(waits[0], copy)  # (reading it mustn't change what the next start finds)
        holds_stone(c, copy, "asked", 17, "closed again while asked, the pending one")
    # The next start: kept, offered by Continue, and played on.
    z = c.zenith()
    last = z.do("latest")
    kept = list((c.dir / "zenith-data").rglob("kept/*.zip"))
    c.check(len(kept) == 1 and "/kept/" in last[0] and last[1] == "Asked",
            f"the next start keeps it and Continue offers it: {[k.name for k in kept]}, {last}")
    at = z.play(pathlib.Path(last[0]))
    got = z.lua('rcon.print(storage.f3d.puppet.get_item_count("stone"))')
    c.check(got == "17", f"played on, with what was picked up: {got} stone")
    c.check(path.read_bytes() == first, "and the save still untouched")
    z.end()


def case_closing_copy(c: Case):
    z, path, at = a_big_one(c, "Copy", "--save-mode=copy")
    first = path.read_bytes()
    change(c, z, 11)
    said = z.do("close_while_saving", "save")
    c.check(said["saving"], f"copy, Save game: closed while the save is being written: {said}")
    closed(c, z, at, "copy, Save game")
    c.check(path.read_bytes() != first, "copy, Save game: Zenith's copy is written")
    holds_stone(c, path, "copysave", 11, "copy, Save game")

    z, path, at = a_big_one(c, "Copy as", "--save-mode=copy")
    first = path.read_bytes()
    change(c, z, 13)
    other = path.parent / "Copy as new.zip"
    said = z.do("close_while_saving", "save_as", "Copy as new")
    c.check(said["saving"] and not other.exists(), f"copy, Save as: closed while the save is being written: {said}")
    closed(c, z, at, "copy, Save as")
    holds_stone(c, other, "copyas", 13, "copy, Save as, the new name")
    holds_stone(c, path, "copyasown", 13, "copy, Save as, the server's own save")


def case_combine(c: Case):
    """Zenith's own worlds moved into the folder Zenith among Factorio's saves."""
    mine = c.dir / "zenith-saves"
    (mine / "Old").mkdir(parents=True)
    shutil.copyfile(c.tools["plain"], mine / "Mine.zip")
    shutil.copyfile(c.tools["plain"], mine / "Old/Older.zip")
    before = c.factorio.read(mine / "Mine.zip", "mine")
    z = c.zenith()
    run = z.do("combine")
    there = c.saves() / "Zenith"
    c.check(run["why"] == "" and run["done"] == 2 and (there / "Mine.zip").exists() and (there / "Old/Older.zip").exists() and not list(mine.rglob("*.zip")), f"moved into Factorio's saves folder: {run}")
    listed = z.do("worlds")
    c.check(any(w[1] == "Mine" and pathlib.Path(w[2]) == there / "Mine.zip" for w in listed), f"and in Zenith's one list: {listed}")
    moved = c.factorio.read(there / "Mine.zip", "moved")
    the_same(c, before, moved, "from the folder, in Factorio alone")
    c.check(moved["tick"] == before["tick"], f"at the same tick: {before['tick']} and {moved['tick']}")
    # Factorio itself finds it in the subfolder of its own saves folder: by its path, and by name.
    own = c.factorio.data / "saves/Zenith"
    own.mkdir()
    shutil.copyfile(there / "Mine.zip", own / "Mine.zip")
    for name in (own / "Mine.zip", "Zenith/Mine", "Zenith/Mine.zip"):
        c.factorio.start(name)
        loaded = next((x.strip() for x in c.factorio.log.read_text("utf-8", "replace").splitlines() if "Loading map" in x), "no line")
        c.check("saves/Zenith/Mine.zip" in loaded.replace("\\", "/"), f"--start-server {'<path>' if isinstance(name, pathlib.Path) else name}: {loaded[-90:]}")
        c.factorio.stop()
    z.play(there / "Mine.zip")
    z.do("backup_when", "first")
    asked, _, done = z.save("plain")
    c.check(done["said"].startswith("Saved Mine"), f"played there and saved ({asked['window']}): {done['said']}")
    kept_of = lambda name: [f for f in c.dir.rglob("save-backups/*.zip") if f.name.startswith(name + " ")]
    c.check(asked["window"] == "" and len(kept_of("Mine")) == 1 and kept_of("Mine")[0].read_bytes() == c.tools["plain"].read_bytes(), f"an older Zenith's world: nothing is asked, and one backup of it as it was: {[f.name for f in kept_of('Mine')]}")
    z.lua("rcon.print(1)")
    asked, _, done = z.save("plain")
    c.check(asked["window"] == "" and len(kept_of("Mine")) == 1, f"the second save makes none: {done['said']}")
    z.do("backup_when", "every")
    z.do("begin", "exit")
    z.do("press", "DontSave")
    z.do("settled")
    after = c.factorio.read(there / "Mine.zip", "played")
    the_same(c, before, after, "after Zenith, in Factorio alone", moved=True)
    c.check(after["tick"] >= before["tick"], f"no tick is lost: {before['tick']} and {after['tick']}")
    z.end()
    # "Always play a copy": they are Zenith's own still, played themselves, and the second time goes on where the first ended.
    ticks, began = [after["tick"]], time.time()
    for i in range(2):
        z = c.zenith("--save-mode=copy")
        at = z.play(there / "Mine.zip")
        c.check(pathlib.Path(at["working"]) == there / "Mine.zip", f"always a copy: played itself: {at['working']}")
        ticks.append(int(z.lua("rcon.print(game.tick)")))
        z.do("begin", "save")
        z.do("settled")
        z.end()
        ticks.append(c.factorio.read(there / "Mine.zip", f"copy{i}")["tick"])
    # One put there by hand was never written by Zenith: its state is kept before the first write, and only then.
    hand = there / "By hand.zip"
    shutil.copyfile(c.tools["plain"], hand)
    first = hand.read_bytes()
    kept = lambda: [f for f in c.dir.rglob("save-backups/*.zip") if f.name.startswith("By hand ")]
    for i in range(2):
        z = c.zenith("--save-mode=copy")
        z.play(hand)
        z.do("begin", "save")
        z.do("settled")
        z.end()
        c.check(len(kept()) == 1 and kept()[0].read_bytes() == first and hand.read_bytes() != first, f"put there by hand, time {i + 1}: its first state is kept once: {[f.name for f in kept()]}")
    c.check(not [f for f in c.dir.rglob("save-backups/Mine *.zip") if f.stat().st_mtime > began], "moved there by the combining: no backup with always a copy")
    c.check(ticks == sorted(ticks) and ticks[2] > ticks[0] and not list(mine.glob("*.zip")), f"twice, and it went on: {ticks}, in Zenith's own folder {list(mine.glob('*.zip'))}")


def player_folders() -> dict:
    """The player's own Factorio and Zenith folders, to see that they are as they were: names, sizes, times; nothing is opened."""
    seen = {}
    appdata = os.environ.get("APPDATA", "")
    zenith = pathlib.Path(appdata) / "Godot/app_userdata/Zenith"
    for top in (pathlib.Path(appdata) / "Factorio/saves", zenith / "saves", zenith / "save-backups", zenith / "server-data/saves", zenith / "server-data/playing") if appdata else ():
        for f in top.rglob("*") if top.is_dir() else ():
            if not f.is_file():
                continue
            st = f.stat()
            seen[str(f)] = (st.st_size, st.st_mtime_ns)
    return seen


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("cases", nargs="*", metavar="case", help=", ".join(CASES))
    ap.add_argument("--port", type=int, default=48000)
    ap.add_argument("--keep", action="store_true", help="keep the folder with the worlds and logs")
    ap.add_argument("--plain", help="a test world an earlier run made (with --keep)")
    ap.add_argument("--chunks", type=int, default=26, help="how far the big world is generated, in chunks from its middle")
    ap.add_argument("--waits", default="0.1,1.0,2.0,6.0", help="seconds into a save at which Zenith is ended")
    ap.add_argument("--menu-launch", action="store_true", help="crash: start with --menu-launch=, not --play-in-place= (to try a Zenith without that)")
    ap.add_argument("--factorio", help="factorio.exe (found by itself otherwise)")
    a = ap.parse_args()
    wanted = a.cases or list(CASES)
    narrow = len(wanted) == 1 and wanted[0].startswith("pause")
    if any(x not in CASES for x in wanted):
        ap.error(f"cases: {', '.join(CASES)}")
    test_telemetry.refuse_if_locked()
    exe = scratch_server.find_factorio(a.factorio)
    if exe is None:
        print("SKIPPED: no Factorio found (--factorio=<factorio.exe>)")
        return 0
    before = player_folders()
    top = pathlib.Path(tempfile.mkdtemp(prefix="zenith-saves-in-place-"))
    failed = 0
    try:
        plain = pathlib.Path(a.plain) if a.plain else make_plain(exe, top / "make", a.port + 19 if narrow else a.port + 95 + sum(map(ord, wanted[0])) % 50 * 100)
        tools = {"godot": checks.godot_path(), "factorio": exe, "plain": plain, "chunks": a.chunks, "option": not a.menu_launch, "waits": [float(x) for x in a.waits.split(",")]}
        for name in wanted:
            c = Case(name, tools, top / name, a.port + (0 if narrow else 100 * CASES.index(name)), narrow)
            started = time.time()
            try:
                globals()["case_" + name](c)
            except (Failed, subprocess.TimeoutExpired, AssertionError) as e:
                c.check(False, f"stopped: {e}")
            finally:
                c.close()
            failed += c.failed
            print(f"{name}: {c.passed} passed, {c.failed} failed, {time.time() - started:.0f} s", flush=True)
    finally:
        if a.keep or failed:
            print(f"kept: {top}")
        else:
            time.sleep(1)
            safe_delete.remove_tree(top)  # (the bridge's junction in it only unlinked)
    now = player_folders()
    changed = [f for f in {*before, *now} if before.get(f) != now.get(f)]
    print("the player's own folders: " + ("as they were" if not changed else "changed (by a program of theirs?):"))
    for f in sorted(changed):
        print(f"  {f}: {before.get(f)} -> {now.get(f)}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
