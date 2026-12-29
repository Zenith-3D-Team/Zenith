#!/usr/bin/env python3
"""What two teams see of each other, in a window: real Factorio with two Zeniths on opposite teams (client/tests/two_teams_live.gd),
and one player of the red team in Factorio itself, for the players list and for the map Factorio draws for that team.

    python tools/look/two_teams_live.py --out <dir> [--headless] [--no-player] [-- client arguments]

A new map each time, so no save is touched. Each team has a small base (machine, tank, chest, turret, a belt going round,
walls, a ghost, robots, a car) seven chunks from the other's, on ground both had charted before anything stood there:

    never     both at home, neither has seen the other's base
    visit     red walks up to blue's base; blue watches red come
    left      red is home again, blue has rebuilt; red has the base as last seen
    radar     a radar of red's stands beside blue's base
    return    blue walks up to red's base
    behind    blue is home again, red has rebuilt

Pictures of the other base in the 3D remote view, the map, the far view and the players list, from both sides, and Factorio's
own map of it for red (`red-<phase>-factorio.png`, scaled up; from LuaForce.get_chunk_chart). What each client held at each
picture is compared with what Factorio's rules let it know; the pictures are for the eye.

The clients keep no chunks built past the ones they are sent (--warm-rings=0): from home the other base is then drawn by the
far view, not as it stood when the character left.

Factorio's window is the owner's Steam copy with folders of its own (SteamAppId in the environment, as
tools/ui_reference/capture.py does), muted and minimised; Zenith's are muted and off the screen."""
import argparse
import ctypes
import json
import os
import pathlib
import subprocess
import sys
import threading
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import safe_delete  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock  # noqa: E402
from scratch_server import ScratchServer, link_mod  # noqa: E402

MAIN = test_profile.main_checkout(REPO)
HIDDEN = getattr(subprocess, "CREATE_NO_WINDOW", 0)
BASES = {"blue": (16, 0), "red": (240, 0)}  # chunks 0 and 7
LANE = 18  # the row they walk along, south of both bases
SIGHT = 2  # chunks round a character that its team sees
FAR_WAIT = 90.0  # seconds; the far view asks for changes every 20
GOALS = {"blue": 196, "red": 60}  # how far each walks up to the other
BUILT = {"assembling-machine-2": 1, "storage-tank": 1, "steel-chest": 1, "gun-turret": 1, "transport-belt": 16, "stone-wall": 33}
REBUILT = dict(BUILT, **{"storage-tank": 3, "stone-wall": 41})
del REBUILT["assembling-machine-2"]
MOVING = {"construction-robot": 3, "car": 1}
MOD = "/sc __factorio-3d-bridge__ "
CHARACTER = "local function who(port) local s = storage.f3d_extra and storage.f3d_extra[port] or storage.f3d return s.puppet end "

GROUND = """
if remote.interfaces.freeplay then remote.call('freeplay', 'set_skip_intro', true) remote.call('freeplay', 'set_disable_crashsite', true) end
storage.f3d.owner_pick = 0
local s = game.surfaces.nauvis s.always_day = true s.peaceful_mode = true game.map_settings.enemy_expansion.enabled = false
game.map_settings.pollution.enabled = false
s.request_to_generate_chunks({ 128, 0 }, 9) s.force_generate_chunk_requests()
for _, e in pairs(s.find_entities_filtered({ force = 'enemy' })) do e.destroy() end
local a = { { -80, -64 }, { 336, 64 } }
for _, e in pairs(s.find_entities_filtered({ area = a })) do if e.type ~= 'character' then e.destroy() end end
local t = {} for x = -80, 335 do for y = -64, 63 do t[#t + 1] = { name = 'grass-1', position = { x, y } } end end
s.set_tiles(t) s.destroy_decoratives({ area = a })
game.create_force('zenith-red')
rcon.print('ground')
"""
SIDES = CHARACTER + """
local s = game.surfaces.nauvis local red = game.forces['zenith-red']
who(%(red)d).force = red who(%(blue)d).force = game.forces.player
who(%(red)d).teleport({ 240, %(lane)d }, s) who(%(blue)d).teleport({ 16, %(lane)d }, s)
local p = game.get_player(1) if p then p.force = red p.color = { 1, 0.2, 0.1 } p.teleport({ 240, %(lane)d + 3 }, s) end
for _, f in pairs({ red, game.forces.player }) do f.chart(s, { { -64, -64 }, { 319, 63 } }) end
for _, f in pairs({ 'explored' }) do
  storage.f3d.explored = storage.f3d.explored or {} storage.f3d.explored_forces = storage.f3d.explored_forces or {}
  local function all(t) local e = t[s.index] or {} t[s.index] = e for x = -2, 9 do e[x] = e[x] or {} for y = -2, 1 do e[x][y] = true end end end
  local every = { storage.f3d } for _, x in pairs(storage.f3d_extra or {}) do every[#every + 1] = x end
  for _, c in pairs(every) do
    c.explored = c.explored or {} all(c.explored)
    c.explored_forces = c.explored_forces or {} c.explored_forces['zenith-red'] = c.explored_forces['zenith-red'] or {} all(c.explored_forces['zenith-red'])
  end
end
rcon.print('sides ' .. who(%(red)d).unit_number .. ' ' .. who(%(blue)d).unit_number)
"""
BUILD = """
local s = game.surfaces.nauvis local E, S, W, N = defines.direction.east, defines.direction.south, defines.direction.west, defines.direction.north
local n = 0
for name, at in pairs({ player = { 16, 0 }, ['zenith-red'] = { 240, 0 } }) do
  local x, y = at[1], at[2]
  local function mk(what, dx, dy, o)
    o = o or {} o.name = what o.position = { x + dx, y + dy } o.force = name o.raise_built = true
    local e = s.create_entity(o) if e then n = n + 1 end return e
  end
  mk('electric-energy-interface', -14, -10) mk('substation', -10, -10)
  local m = mk('assembling-machine-2', -5.5, -6.5) m.set_recipe('iron-gear-wheel') m.insert({ name = 'iron-plate', count = 100 })
  mk('storage-tank', 0.5, -6.5).insert_fluid({ name = 'water', amount = 12000 })
  mk('steel-chest', 4.5, -6.5).insert({ name = 'iron-plate', count = 50 }) mk('gun-turret', 9, -6)
  mk('car', -13, 3) mk('entity-ghost', 5.5, 2.5, { inner_name = 'assembling-machine-2' })
  for i = -16, 16 do mk('stone-wall', i + 0.5, 11.5) end
  for i = 0, 3 do
    mk('transport-belt', -7.5 + i, -0.5, { direction = E }) mk('transport-belt', -3.5, -0.5 + i, { direction = S })
    mk('transport-belt', -3.5 - i, 3.5, { direction = W }) mk('transport-belt', -7.5, 3.5 - i, { direction = N })
  end
  for _, b in pairs(s.find_entities_filtered({ name = 'transport-belt', area = { { x - 9, y - 2 }, { x - 2, y + 5 } } })) do
    b.get_transport_line(1).insert_at_back({ name = 'copper-plate' }) b.get_transport_line(2).insert_at_back({ name = 'iron-gear-wheel' })
  end
  for i = 1, 3 do mk('construction-robot', 9 + i * 2, i * 2 - 2) end
end
rcon.print('built ' .. n)
"""
REBUILD = """
local s = game.surfaces.nauvis local x, name = %d, '%s'
for _, e in pairs(s.find_entities_filtered({ name = 'assembling-machine-2', force = name })) do e.destroy({ raise_destroy = true }) end
for _, dy in pairs({ -6.5, -1.5 }) do s.create_entity({ name = 'storage-tank', position = { x + 15.5, dy }, force = name, raise_built = true }) end
for i = 0, 7 do s.create_entity({ name = 'stone-wall', position = { x + i + 0.5, 9.5 }, force = name, raise_built = true }) end
rcon.print('rebuilt')
"""
RADAR = """
local s = game.surfaces.nauvis
for _, e in pairs({ { 'electric-energy-interface', 56, -20 }, { 'substation', 60, -20 }, { 'radar', 64.5, -19.5 } }) do
  s.create_entity({ name = e[1], position = { e[2], e[3] }, force = 'zenith-red', raise_built = true })
end
rcon.print('radar')
"""
NO_RADAR = "for _, e in pairs(game.surfaces.nauvis.find_entities_filtered({ name = 'radar' })) do e.destroy({ raise_destroy = true }) end rcon.print('gone')"
FOLLOW = CHARACTER + """local p, a = game.get_player(1), who(%d) if p and p.character and a and a.valid then
local d = { a.position.x, a.position.y + 3 } if math.abs(p.position.x - d[1]) > 0.4 then p.teleport(d) end end"""
CHART = """
local f, s = game.forces['zenith-red'], game.surfaces.nauvis local seen, n = {}, 0
helpers.write_file('chart.bin', '', false, 0)
for cy = -1, 0 do for cx = -1, 1 do
  local c = f.get_chunk_chart(s, { cx, cy }) seen[#seen + 1] = (f.is_chunk_visible(s, { cx, cy }) and 1 or 0) + (c and 2 or 0)
  helpers.write_file('chart.bin', c or string.rep('\\0', 2048), true, 0)
end end rcon.print(table.concat(seen, ' '))
"""

# A nest on ground red charted and nobody sees (docs/decisions/NESTS-NOT-SEEN.md): whether Factorio's map shows it.
NEST = """
local f, s = game.forces['zenith-red'], game.surfaces.nauvis local step = %d
if step == 1 then storage.f3d.look_chart = f.get_chunk_chart(s, { 3, -1 })
  s.create_entity({ name = 'biter-spawner', position = { 112, -16 }, force = 'enemy' }) rcon.print('nest') return end
if step == 3 then f.chart(s, { { 97, -31 }, { 126, -1 } }) rcon.print('charted') return end
rcon.print((f.is_chunk_visible(s, { 3, -1 }) and 'in sight, ' or 'out of sight, ') .. (f.get_chunk_chart(s, { 3, -1 }) == storage.f3d.look_chart and 'as before' or 'another picture'))
"""


def one_line(lua):
    return " ".join(line.strip() for line in lua.strip().splitlines())


class Client:
    """One team's Zenith: what it said, and what it is told to do."""

    def __init__(self, who, cmd, out):
        self.who, self.out, self.sent, self.done = who, out, 0, 0
        self.said, self.held, self.crossed, self.far = threading.Event(), {}, [], []
        self.file = out / f"{who}.do"
        self.file.write_text("", encoding="utf-8")
        env = dict(os.environ, APPDATA=str(out / f"appdata-{who}"))
        (out / f"appdata-{who}").mkdir(exist_ok=True)
        self.proc = owner_game.open_window(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8",
                                           errors="replace", env=env, creationflags=HIDDEN)
        self.here = threading.Event()
        threading.Thread(target=self._listen, daemon=True).start()

    def _listen(self):
        mark = f"two_teams_live: {self.who} "
        with open(self.out / f"{self.who}.log", "w", encoding="utf-8") as log:
            for line in self.proc.stdout:
                log.write(line)
                if "SCRIPT ERROR" in line or "[profile]" in line:
                    print(f"{self.who}: {line.strip()[:260]}", flush=True)
                if mark not in line:
                    continue
                words = line.split(mark, 1)[1].strip()
                if words == "here":
                    self.here.set()
                elif words.endswith(" done"):
                    self.done = int(words.split()[0])
                elif words.startswith("holds "):
                    _, name, text = words.split(" ", 2)
                    self.held[name] = json.loads(text)
                elif words.startswith("far "):
                    self.far.append(words[4:])
                    print(f"{self.who}: {words}", flush=True)
                elif words.startswith(("comes ", "goes ")):
                    self.crossed.append(words)
                    print(f"{self.who}: {words}", flush=True)
                else:
                    print(f"{self.who}: {words}", flush=True)

    def tell(self, **what):
        self.sent += 1
        with open(self.file, "a", encoding="utf-8", newline="\n") as f:
            f.write(json.dumps(what) + "\n")

    def wait(self, seconds=120.0):
        limit = time.time() + seconds
        while self.done < self.sent:
            if self.proc.poll() is not None or time.time() > limit:
                raise RuntimeError(f"{self.who}: stopped at step {self.done + 1} of {self.sent} (see {self.who}.log)")
            time.sleep(0.05)


def minimise(pid):
    """That process's window, without taking the focus (it plays on: Factorio's own multiplayer does)."""
    user = ctypes.WinDLL("user32")
    kind = ctypes.WINFUNCTYPE(ctypes.c_bool, ctypes.c_void_p, ctypes.c_void_p)
    found = []

    def each(window, _):
        owner = ctypes.c_ulong()
        user.GetWindowThreadProcessId(ctypes.c_void_p(window), ctypes.byref(owner))
        if owner.value == pid and user.IsWindowVisible(ctypes.c_void_p(window)):
            found.append(window)
        return True

    user.EnumWindows(kind(each), None)
    for window in found:
        user.ShowWindow(ctypes.c_void_p(window), 7)  # SW_SHOWMINNOACTIVE
    return bool(found)


class Player:
    """A player in Factorio itself, joined to the server, in folders of its own."""

    def __init__(self, server, out):
        self.home = out / "factorio-player"
        safe_delete.remove_tree(self.home)
        (self.home / "mods").mkdir(parents=True)
        data = (server.factorio_bin.parent.parent.parent / "data").resolve()
        volumes = "".join(f"{v}-volume=0\n" for v in ("master", "game-effects", "music", "ambient", "gui-effects", "alert", "environment", "walking-sound"))
        (self.home / "config.ini").write_text(
            f"[path]\nread-data={data}\nwrite-data={self.home}\n[sound]\n{volumes}[graphics]\nfull-screen=false\n"
            "minimize-on-focus-loss=false\ngraphics-quality=low\nvideo-memory-usage=low\n[other]\ncheck-updates=false\n"
            "[interface]\nshow-tips-and-tricks-notifications=false\n", encoding="ascii")
        (self.home / "player-data.json").write_text(json.dumps({"service-username": "Red"}), encoding="ascii")
        link_mod(self.home / "mods" / server.mod_dir.name, server.mod_dir)
        listed = server.mods_dir / "mod-list.json"
        if listed.exists():
            (self.home / "mods" / "mod-list.json").write_text(listed.read_text(encoding="utf-8"), encoding="utf-8")
        start = subprocess.STARTUPINFO()
        start.dwFlags, start.wShowWindow = subprocess.STARTF_USESHOWWINDOW, 7
        self.proc = owner_game.open_window(
            [str(server.factorio_bin), "--config", str(self.home / "config.ini"), "--mod-directory", str(self.home / "mods"),
             "--disable-audio", "--window-size", "1280x720", "--mp-connect", f"127.0.0.1:{server.game_port}"],
            env=dict(os.environ, SteamAppId="427520", SteamGameId="427520"), startupinfo=start,
            stdout=open(self.home / "stdout.log", "wb"), stderr=subprocess.STDOUT)

    def wait(self, server, seconds=150.0):
        limit, small = time.time() + seconds, False
        while time.time() < limit:
            small = small or minimise(self.proc.pid)
            if server.rcon("/sc local p=game.get_player(1) rcon.print(p and p.connected and p.character and 1 or 0)").strip() == "1":
                minimise(self.proc.pid)
                return True
            if self.proc.poll() is not None:
                break
            time.sleep(1.0)
        print("Factorio's player didn't join (see factorio-player/factorio-current.log)", flush=True)
        return False

    def close(self):
        if self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(20)
            except subprocess.TimeoutExpired:
                self.proc.kill()
        safe_delete.remove_link(self.home / "mods" / "factorio-3d-bridge")


class Look:
    def __init__(self, a, out, server, cap):
        self.a, self.out, self.server, self.clients, self.player = a, out, server, {}, None
        self.cap = cap
        self.ports = {"red": a.port + 3, "blue": a.port + 4}
        self.follow, self.bad, self.visible = threading.Event(), 0, {}

    def lua(self, text, timeout=60):
        return self.server.rcon(MOD + one_line(text), timeout=timeout).strip()

    def start_clients(self, rest):
        profile = test_profile.for_tool(self.a.profile, REPO)
        print(profile["line"], flush=True)
        for who, port in self.ports.items():
            cfg = test_profile.fresh_settings(self.out / f"settings-{who}.cfg")
            cfg.write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\nview_radius=4\n', encoding="utf-8", newline="\n")
            view = ["--headless"] if self.a.headless else ["--position", "20000,20000", "--resolution", "1920x1080"]
            self.clients[who] = Client(who, self.cap.apply([
                self.a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(self.out / f"godot-{who}.log"), *view,
                "-s", "res://tests/two_teams_live.gd", "--", f"--factorio-port={self.a.port}", f"--port={port}", "--no-menu",
                "--factorio-player=", "--warm-rings=0", f"--settings-file={cfg}", f"--live-to={self.out}", f"--live-who={who}", *profile["args"], *rest]), self.out)
            time.sleep(2.0)
        for c in self.clients.values():
            if not c.here.wait(200):
                raise RuntimeError(f"{c.who}: no world (see {c.who}.log)")

    def both(self, phase, who=("red", "blue")):
        """The other base from each side, and Factorio's own map of it for red."""
        for w in who:
            self.clients[w].tell(do="looks", name=phase, at=BASES["blue" if w == "red" else "red"])
        for w in who:
            self.clients[w].wait()
        self.chart(phase)

    def chart(self, phase):
        if self.player is None:
            return
        self.visible[phase] = self.lua(CHART)
        file = self.server.data_dir / "script-output" / "chart.bin"
        if not file.exists():
            return
        try:
            from PIL import Image
        except ImportError:
            return
        raw, picture = file.read_bytes(), Image.new("RGB", (96, 64))
        for i in range(min(6, len(raw) // 2048)):
            chunk = raw[i * 2048:(i + 1) * 2048]
            for p in range(1024):
                v = chunk[2 * p] | chunk[2 * p + 1] << 8
                picture.putpixel((i % 3 * 32 + p % 32, i // 3 * 32 + p // 32), ((v >> 11) * 255 // 31, (v >> 5 & 63) * 255 // 63, (v & 31) * 255 // 31))
        picture.resize((960, 640), Image.NEAREST).save(self.out / f"red-{phase}-factorio.png")

    def walk(self, who, to, watcher=None, name=""):
        """It walks; the other team watches the ground where it comes into sight."""
        if watcher:
            edge = (SIGHT + 1) * 32 if who == "red" else (BASES["red"][0] // 32 - SIGHT) * 32
            self.clients[watcher].tell(do="watch", name=name, at=[edge - 16 if who == "red" else edge + 16, LANE], seconds=22.0)
            time.sleep(3.0)
        self.clients[who].tell(do="walk", to=to)
        for w in [who] + ([watcher] if watcher else []):
            self.clients[w].wait()
        x, y = (float(v) for v in self.lua(CHARACTER + "local p = who(%d).position rcon.print(p.x .. ' ' .. p.y)" % self.ports[who]).split())
        self.check(f"{who} walked to x = {to} (in Factorio)", abs(x - to) < 4.0 and abs(y - LANE) < 4.0, f"{x:.1f}, {y:.1f}")

    def follower(self):
        """Factorio's player keeps beside red's Zenith."""
        text = MOD + one_line(FOLLOW % self.ports["red"])
        while not self.follow.wait(0.1):
            try:
                self.server.rcon(text)
            except OSError:
                pass

    def check(self, what, ok, said=""):
        self.bad += not ok
        print(("ok     " if ok else "WRONG  ") + what + ("" if ok else f": {said}"), flush=True)

    def judge(self, who, phase, built, moving, listed=None, live=True):
        """`built` and `moving`: what of the other team's base this side may have, by name; `listed`: whether the players list
        and the map may say where Factorio's player is."""
        for part in ("far", "map", "players", "3d"):
            h = self.clients[who].held.get(f"{phase}-{part}")
            if h is None:
                self.check(f"{who} {phase} {part}: a picture", False)
                continue
            if h["full"] and part in ("far", "3d"):
                ents = {k: n for k, n in h["ents"].items() if k in BUILT or k == "ghost"}
                self.check(f"{who} {phase} {part}: the buildings it may know", ents == built, f"{ents}, not {built}")
                got = {k: n for k, n in h["movers"].items() if k in MOVING}
                self.check(f"{who} {phase} {part}: robots and car {'live' if moving else 'not told of'}", got == moving, str(got))
            self.check(f"{who} {phase} {part}: no warning over their machines", h["warned"] == 0, str(h["warned"]))
            if self.player is not None and listed is not None and part in ("map", "players"):
                said = [s for n, s in h["listed"]]
                self.check(f"{who} {phase} {part}: the list {'says' if listed else 'does not say'} where red's player is",
                           len(said) == 1 and bool(said[0]) == listed, str(h["listed"]))
                self.check(f"{who} {phase} {part}: the map {'marks' if listed else 'does not mark'} them", bool(h["marked"]) == listed, str(h["marked"]))

    def run(self):
        red, blue = self.clients["red"], self.clients["blue"]
        sides = self.lua(SIDES % dict(self.ports, lane=LANE))
        self.units = dict(zip(("red", "blue"), sides.split()[1:]))
        print(sides, flush=True)
        time.sleep(12.0)  # (Factorio keeps charted ground in sight for ten seconds: the bases come after that)
        print(self.lua(BUILD), flush=True)
        time.sleep(2.0)
        if self.player is not None:
            threading.Thread(target=self.follower, daemon=True).start()
        t0, tick0 = time.time(), int(self.lua("rcon.print(game.tick)"))
        self.both("never")
        self.walk("red", GOALS["red"], "blue", "comes")
        blue.tell(do="looks", name="visit", at=[GOALS["red"], LANE])
        self.both("visit", ("red",))
        blue.wait()
        self.walk("red", BASES["red"][0], "blue", "goes")
        print(self.lua(REBUILD % (16, "player")), flush=True)
        self.both("left")
        print(self.lua(RADAR), flush=True)
        if self.player is not None:  # (without one Factorio charts nothing for a team)
            red.tell(do="far", name="radar", at=BASES["blue"], seconds=FAR_WAIT, chunks=2)
            red.wait()
            said = red.far[-1] if red.far else "nothing said"
            self.check(f"red: the far view has what the radar sees within {FAR_WAIT:.0f} s", "2 of 2" in said, said)
        self.both("radar", ("red",))
        print(self.lua(NO_RADAR), flush=True)
        self.walk("blue", GOALS["blue"], "red", "comes-blue")
        self.both("return", ("blue",))
        self.walk("blue", BASES["blue"][0], "red", "goes-blue")
        print(self.lua(REBUILD % (240, "zenith-red")), flush=True)
        self.both("behind", ("blue",))
        if self.player is not None:
            for step, what in ((1, ""), (2, "a new nest, not charted since"), (3, ""), (2, "the same, charted")):
                said = self.lua(NEST % step)
                time.sleep(2.0)
                if what:
                    print(f"Factorio itself, red's map, {what}: {said}", flush=True)
        ups = (int(self.lua("rcon.print(game.tick)")) - tick0) / (time.time() - t0)
        print(f"UPS {ups:.1f} over {time.time() - t0:.0f} s", "" if ups >= frame_cap.UPS_MIN else "(too slow to judge how it moves)", flush=True)
        for c in (red, blue):
            fps = sorted(h["fps"] for h in c.held.values())
            print(f"{c.who}: {fps[len(fps) // 2]:.0f} fps in the middle picture of {len(fps)}, lowest {fps[0]:.0f}", flush=True)
            if not self.a.headless:
                print(f"{c.who}: {self.cap.result(log=self.out / f'godot-{c.who}.log', ups=ups)}", flush=True)
            c.tell(do="quit")

    def verdict(self):
        red, blue = self.clients["red"], self.clients["blue"]
        self.judge("red", "never", {}, {})
        self.judge("blue", "never", {}, {}, listed=False)
        self.judge("red", "visit", BUILT, MOVING)
        for part in ("map", "players"):
            h = blue.held.get(f"visit-{part}", {})
            if self.player is not None:
                self.check(f"blue visit {part}: red's player beside the base is listed with a place and marked",
                           bool(h) and bool(h["listed"][0][1]) and bool(h["marked"]), str(h)[:300])
        self.judge("red", "left", BUILT, {})
        self.judge("blue", "left", {}, {}, listed=False)
        self.judge("red", "radar", REBUILT, MOVING)
        self.judge("blue", "return", BUILT, MOVING, listed=True)
        self.judge("blue", "behind", BUILT, {}, listed=False)
        for c, name, edge, side in ((blue, "comes", 96, "in"), (blue, "goes", 96, "out"), (red, "comes-blue", 160, "in"), (red, "goes-blue", 160, "out")):
            unit = self.units["red" if c is blue else "blue"]
            words = [w.split() for w in c.crossed]  # comes|goes, the watch's name, "unit", which, "x", where
            at = [float(w[5]) for w in words if w[1] == name and w[3] == unit and w[0] == ("comes" if side == "in" else "goes")]
            self.check(f"{c.who}: the other team's character goes {side} of sight at x = {edge}", bool(at) and all(abs(x - edge) < 4.0 for x in at), str(at))
        for phase, seen in self.visible.items():
            print(f"Factorio itself, red, {phase}: (1 in sight, 2 charted) {seen}", flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=35470)
    ap.add_argument("--headless", action="store_true", help="no windows and no pictures: only what each client held")
    ap.add_argument("--no-player", action="store_true", help="without the player in Factorio (no window of Factorio's)")
    ap.add_argument("--profile", choices=test_profile.PROFILES, default="bare",
                    help="bare (the default): the Zenith model pack, no add-ons")
    ap.add_argument("--godot", default=str(MAIN / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    cap = frame_cap.choose("look", a.fps_cap)
    test_telemetry.refuse_if_locked()
    if not a.headless:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    lock = pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", MAIN / "art-src/alt/runs/window.lock"))
    window = WindowLock(lock, owner="two-teams-look", wait=1200.0)
    window.acquire()
    server = look = None
    try:
        server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=123456)
        server.start(wait_timeout=180)
        look = Look(a, out, server, cap)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        print(server.all_ground(), flush=True)  # what is judged is only what the other team hides, not what nobody explored
        print(look.lua(GROUND, timeout=120), flush=True)
        if not (a.no_player or a.headless):
            look.player = Player(server, out)
        look.start_clients([r for r in rest if r != "--"])
        if look.player is not None and not look.player.wait(server):
            look.player.close()
            look.player = None
        look.run()
        look.verdict()
        print("all as it should be" if look.bad == 0 else f"{look.bad} WRONG", flush=True)
        return 1 if look.bad else 0
    finally:
        if look is not None:
            look.follow.set()
            for c in look.clients.values():
                try:
                    c.proc.wait(15)
                except subprocess.TimeoutExpired:
                    c.proc.kill()
            if look.player is not None:
                look.player.close()
        if server is not None:
            server.cleanup()
        window.release()


if __name__ == "__main__":
    sys.exit(main())
