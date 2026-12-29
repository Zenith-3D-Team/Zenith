"""Zenith's side of tools/look/closer_looks.py: a server of its own whose scenes and steps are those real Factorio is pictured with
(tools/ui_reference/f3d-ui-capture, the interface "f3d-look"), and one Zenith on it. A step's pictures get the names Factorio's have.

A scene is built, Zenith goes there and draws it whole; only then does what moves begin, and each picture is taken as many ticks later
as in Factorio. A mouse step gets the same real mouse and keys: a place in the world is worked out in Zenith's own view, a place in a
window is the same pixel (Zenith's windows are laid out as Factorio's). No Factorio player is on the server, so no name is in a picture."""
from __future__ import annotations

import collections
import ctypes
import json
import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "ui_reference")]
import closer_points  # noqa: E402
import planet_gleba as gleba  # noqa: E402
import planet_nauvis as nauvis  # noqa: E402
import owner_game  # noqa: E402
import safe_delete  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

CAPTURE = HERE.parent / "ui_reference" / "f3d-ui-capture"
PACKS = {"placeholders": ["builtin:fue5", "builtin:wube3dp", "zip:Zenith.zip"], "fue5": ["builtin:wube3dp", "zip:Zenith.zip"],
         "wube3dp": ["builtin:fue5", "zip:Zenith.zip"], "factorio": ["builtin:fue5", "builtin:wube3dp", "builtin:placeholders", "zip:Zenith.zip"]}
FAR = ("acc_world_worms", "acc_world_turrets")  # a character near them would change what is looked at
STEP_S = 110.0

# --- Zenith's little scripts (as in planet_nauvis.py) ---------------------------------------------------------------------------

ARRIVED = """
var limit := Time.get_ticks_msec() + 15000
while main.hud.ui.model.character_si != int(arg) and Time.get_ticks_msec() < limit:
	await tree.process_frame
await tree.create_timer(0.5).timeout
return main.hud.ui.model.character_si == int(arg)
"""
# [zoom as Factorio's, 1 without the interface]: Factorio's view (F6), so many times nearer than in play.
VIEW = """
var a: Array = JSON.parse_string(arg)
var clean: bool = int(a[1]) == 1
main.rig.leave_factorio_view()
main.rig.toggle_factorio_view()
main.rig.distance /= float(a[0])
main.rig._distance_goal = main.rig.distance
main.rig._factorio_snap = [main.rig._yaw_goal, main.rig.pitch_degrees, main.rig._distance_goal]
load("res://scripts/ui/interface_state.gd").set_hidden(&"clean_shot", clean, tree)
main.hud.visible = not clean
main.avatar.visible = not clean
return main.rig.distance
"""
SETTLE = """
var limit := Time.get_ticks_msec() + int(float(arg) * 1000.0)
var full = load("res://scripts/world/full_detail.gd")
await tree.create_timer(0.5).timeout
while Time.get_ticks_msec() < limit and not (full.settled(main) and main.decoratives.settled()):
	await tree.process_frame
return Time.get_ticks_msec() < limit
"""
# [[milliseconds from now, file], ...]: taken first, written afterwards, so that they come as fast as asked.
BURST = """
var from := Time.get_ticks_msec()
var taken: Array = []
var late := 0
for shot: Array in JSON.parse_string(arg):
	while Time.get_ticks_msec() - from < int(shot[0]):
		await tree.process_frame
	if DisplayServer.get_name() != "headless":
		await RenderingServer.frame_post_draw
		taken.append([tree.root.get_texture().get_image(), str(shot[1])])
	late = maxi(late, Time.get_ticks_msec() - from - int(shot[0]))
for t: Array in taken:
	(t[0] as Image).save_jpg(str(t[1]), 0.92)
return {"taken": taken.size(), "late_ms": late, "fps": Engine.get_frames_per_second()}
"""
LOOK_AT = "main.hud.ui.remote_view(Vector2(float(arg.get_slice(\",\", 0)), float(arg.get_slice(\",\", 1))))\nreturn main.hud.ui.remote"
# surface, x, y: another surface's world (a platform's: no character can be there)
LOOK_ELSEWHERE = """
var ui: Node = main.hud.ui
ui.open_map(true)
await tree.create_timer(0.5).timeout
ui.map_view.show_surface(int(arg.get_slice(",", 0)), false)
ui._zoom_into_world(Vector2(float(arg.get_slice(",", 1)), float(arg.get_slice(",", 2))))
await tree.create_timer(2.0).timeout
return ui.remote
"""
# surface (0: the character's), x, y, Factorio's zoom
MAP = """
var ui: Node = main.hud.ui
ui.open_map(true)
await tree.create_timer(0.5).timeout
if int(arg.get_slice(",", 0)) > 0:
	ui.map_view.show_surface(int(arg.get_slice(",", 0)), false)
ui.map_view.following = false
ui.map_view.centre = Vector2(float(arg.get_slice(",", 1)), float(arg.get_slice(",", 2)))
ui.map_view.zoom = clampf(float(arg.get_slice(",", 3)) * 32.0, ui.map_view.MIN_ZOOM, ui.map_view.MAX_ZOOM)
ui.map_view._redraw = true
await tree.create_timer(1.0).timeout
return ui.map_view.is_open()
"""
HOME = """
var ui: Node = main.hud.ui
ui.close_all()
ui._drop_hand()
if ui.map_view.is_open():
	ui.open_map(false)
if ui.remote:
	ui.end_remote_view()
ui.set_alt_mode(false)
await tree.create_timer(0.2).timeout
return true
"""
ALT = "main.hud.ui.set_alt_mode(arg == \"1\")\nreturn main.hud.ui.alt_mode"
HOLD = "main.hud.ui._debug_hold(arg)\nawait tree.create_timer(0.4).timeout\nreturn main.hud.ui.held_item()"
STATE = """
var ui: Node = main.hud.ui
return {"hand": ui.held_item(), "tool": str(main.input.get("cursor_tool")), "window": ui.screen.title_text() if ui.screen.is_open() else "",
	"map": ui.map_view.is_open(), "alt": ui.alt_mode, "queue": ui.model.research_queue if "research_queue" in ui.model else []}
"""
PROJECT = """
var out: Array = []
var ui: Node = main.hud.ui
for p: Array in JSON.parse_string(arg):
	var at := Vector2(float(p[0]), float(p[1]))
	var px: Vector2 = ui.map_view.tiles_to_screen(at) if ui.map_view.is_open() else tree.root.get_camera_3d().unproject_position(Vector3(at.x, 0.0, at.y))
	out.append([px.x, px.y])
return out
"""
FRONT = """
DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, false)
DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_BORDERLESS, true)
DisplayServer.window_set_position(DisplayServer.screen_get_position(DisplayServer.get_primary_screen()))  # (0, 0) is the corner of all screens together: above the main one when another starts higher
DisplayServer.window_set_size(Vector2i(1920, 1080))
DisplayServer.window_move_to_foreground()
await tree.create_timer(0.7).timeout
return DisplayServer.window_is_focused()
"""
BACK = """
DisplayServer.window_set_position(Vector2i(20000, 20000))
DisplayServer.window_set_flag(DisplayServer.WINDOW_FLAG_NO_FOCUS, true)
return true
"""

# --- the server's ----------------------------------------------------------------------------------------------------------------

GO = """local c=storage.f3d.puppet if c.vehicle then c.vehicle.set_driver(nil) end c.destructible=false local s=game.surfaces[%d] local at={%f,%f} c.teleport(s.find_non_colliding_position('character',at,60,0.2) or at,s) rcon.print(c.surface.index)"""
# What the step's stand-in carries goes to Zenith's character.
CARRY = """local c=storage.f3d.puppet local from for _,e in pairs(game.surfaces[%d].find_entities_filtered{name='character',position={%f,%f},radius=2}) do if e~=c then from=e end end
local v=c.get_main_inventory() v.clear() if from then local w=from.get_main_inventory() for i=1,math.min(#v,#w) do if w[i].valid_for_read then v[i].set_stack(w[i]) end end end rcon.print(from and 1 or 0)"""
ENTITIES = """local skip={} for _,t in pairs({'character','spider-leg','beam','explosion','smoke','smoke-with-trigger','trivial-smoke','projectile','artillery-flare','particle-source','fire'}) do skip[t]=true end
local o={} for _,e in pairs(game.surfaces[%d].find_entities_filtered{area={{%f,%f},{%f,%f}}}) do
if e.valid and not skip[e.type] and not e.name:find('shadow') and (e.type~='corpse' or e.name:find('remnants')) then
o[#o+1]=e.name end end helpers.write_file('things.txt',table.concat(o,'\\n'),false,0) rcon.print(#o)"""


def together(a: str, b: str) -> bool:
    """Whether the two steps go on from each other in look_run.py's plan (Shift+click after Shift+click)."""
    import look_run
    return any(a in g and b in g for plan in (look_run.PICTURES, look_run.MOUSE) for _c, _m, groups in plan for g in groups)


class Used(RuntimeError):
    """A person uses the PC."""


class Side:
    """One server and one Zenith with these client arguments."""

    def __init__(self, a, out: pathlib.Path, args: tuple, save: pathlib.Path, cap, seen: int = 0) -> None:
        """seen: the time of the last input that is known not to be a person's (look_run.input_tick())."""
        import hover
        import look_run
        self.a, self.out, self.server, self.zenith, self.day = a, out, None, None, {}
        self.hands = look_run.Hands(getattr(hover.user32, "user", hover.user32))
        hover.user32, hover.time = self.hands, look_run.Clock(self.hands.stopped)
        self.watch = None if a.headless else look_run.Watch(self.hands, seen, hover.let_go)
        self.last = ""  # the step before
        self.work = a.out / "session"
        try:
            self._start(args, save, cap)
        except BaseException as err:
            self.close()
            if self.hands.stopped.is_set() and isinstance(err, Exception):
                raise Used("a person used the PC") from err
            raise

    def _start(self, args: tuple, save: pathlib.Path, cap) -> None:
        a, out = self.a, self.out
        self.work.mkdir(parents=True, exist_ok=True)
        out.mkdir(parents=True, exist_ok=True)
        packs = [PACKS[x] for x in args if x in PACKS]
        settings = f"\n[model_packs]\n\noff={json.dumps(packs[0])}\n" if packs else ""
        rest = ["--ui-scale=1", *(x for x in args if x not in PACKS)]
        mod = self.work / "mods" / CAPTURE.name  # with its own config.lua: no step runs by itself
        if mod.exists():
            safe_delete.remove_tree(mod)
        shutil.copytree(CAPTURE, mod)
        (mod / "config.lua").write_text('return {only = {"-"}, exact = true}\n', encoding="utf-8")
        copy = self.work / "map.zip"
        shutil.copyfile(save, copy)
        self.server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, save_path=copy, extra_mods=[mod])
        self.server.start(wait_timeout=300)
        self.free()
        for _ in range(2):
            self.server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        self.lua("storage.f3d.owner_pick=0 game.surfaces.nauvis.peaceful_mode=true game.surfaces.nauvis.always_day=true rcon.print(1)")
        self.server.rcon("/f3d-perf remote_artillery on")
        print(self.server.all_ground(), flush=True)  # the scenes stand on ground nobody explored
        self.zenith = nauvis.Zenith(a, self.work, cap, rest, settings, self.hands.stopped)

    def close(self) -> None:
        try:
            if self.zenith is not None:
                self.zenith.close()
        finally:
            if self.server is not None:
                self.server.cleanup()
            if self.watch is not None:
                self.watch.over.set()

    def alive(self) -> bool:
        return self.zenith is not None and self.zenith.proc.poll() is None and self.server.proc is not None and self.server.proc.poll() is None

    def lua(self, text: str, timeout: float = 60.0) -> str:
        return self.server.rcon(nauvis.MOD + nauvis.one_line(text), timeout=timeout).strip()

    def look(self, call: str, *args, timeout: float = 90.0):
        """One of the mod's "f3d-look" functions."""
        given = "".join("," + (json.dumps(x) if isinstance(x, str) else repr(x)) for x in args)
        said = self.lua(f"rcon.print(helpers.table_to_json({{remote.call('f3d-look','{call}'{given})}}))", timeout)
        try:
            back = json.loads(said)
        except ValueError:
            raise RuntimeError(f"{call}: {said[:300]}") from None
        back = back[0] if isinstance(back, list) and back else None
        if isinstance(back, dict) and back.get("ok") is False:
            raise RuntimeError(str(back.get("error")).splitlines()[0])
        return back

    def go(self, surface: int, x: float, y: float) -> None:
        there = self.lua(GO % (surface, x, y))
        if there != str(surface):
            raise RuntimeError(f"Zenith's character could not go to surface {surface}: {there[:200]}")
        if not self.zenith.ask(ARRIVED, str(surface), 40):
            raise RuntimeError("Zenith did not follow its character to the scene's surface")

    # --- one step --------------------------------------------------------------------------------------------------------------

    def step(self, name: str) -> dict:
        """Zenith's pictures of one step, under the names Factorio's have; with --headless what both games hold."""
        try:
            self.free()
            return self._step(name)
        except Exception as err:  # noqa: BLE001 (whatever broke: a person's input came first)
            if self.hands.stopped.is_set():
                raise Used("a person used the PC") from err
            raise

    def _step(self, name: str) -> dict:
        self.zenith.ask(HOME)
        if self.last and not together(self.last, name):  # (first off that ground: a deleted surface takes who stands on it along)
            self.lua("local c=storage.f3d.puppet if c.vehicle then c.vehicle.set_driver(nil) end c.teleport({0,0},game.surfaces.nauvis) rcon.print(1)")
            self.look("forget")
            time.sleep(0.2)
        self.last = name
        where = (self.look("where", name) or {}).get("spec")
        gated = name.removeprefix("acc_") in closer_points.EXPLORED_ONLY
        if gated:
            self.server.all_ground(False)
        try:
            return self.scene(name, where) if where else self.windows(name)
        finally:
            if gated and self.alive():
                self.server.all_ground()

    def free(self) -> None:
        if self.hands.stopped.is_set():
            raise Used("a person used the PC")

    def scene(self, name: str, at: dict) -> dict:
        x, y, zoom, surface = at["x"], at["y"], at["zoom"], int(at["surface"])
        if at.get("platform"):
            if not self.zenith.ask(LOOK_ELSEWHERE, f"{surface},{x},{y}", 40):
                raise RuntimeError("Zenith does not show the platform")
        else:  # the character stands below the picture, out of every train's way
            self.go(surface, x, y + (60 if name.startswith(FAR) else 540 / 32 / zoom + 4))
            self.zenith.ask(LOOK_AT, f"{x},{y}")
        self.zenith.ask(ALT, "1" if at.get("alt") else "0")
        self.zenith.ask(VIEW, json.dumps([zoom, 0 if at.get("alt") else 1]))
        if at.get("daytime") is not None and not at.get("platform"):  # now already: Zenith's light eases over
            self.lua(f"local s=game.surfaces[{surface}] s.always_day=false s.freeze_daytime=true s.daytime={at['daytime']} rcon.print(1)")
            self.hands.stopped.wait(0.0 if self.a.headless or at["daytime"] == self.day.get(surface, 0) else 4.0)
            self.day[surface] = at["daytime"]
        whole = self.zenith.ask(SETTLE, "3" if self.a.headless else "12", 40)
        begun = self.look("stage", name)
        since = time.time()
        shots = sorted(zip(begun["ticks"], begun["pictures"]))
        if self.a.headless:
            return self.compare(name, at, shots)
        plan = [[max(0, round((t / 60 + 0.1 - (time.time() - since)) * 1000)), self.file(p)] for t, p in shots]
        got = self.zenith.ask(BURST, json.dumps(plan), plan[-1][0] / 1000 + 60)
        return {"pictures": [p for _t, p in shots], "whole": whole, "late_ms": got["late_ms"], "fps": got["fps"]}

    def file(self, picture: str) -> str:
        return (self.out / (pathlib.Path(picture).stem + ".jpg")).as_posix()

    def compare(self, name: str, at: dict, shots: list) -> dict:
        w, h = min(30.0, 713 / 32 / at["zoom"]), min(18.0, 540 / 32 / at["zoom"])
        area = (at["x"] - w, at["y"] - h, at["x"] + w, at["y"] + h)
        time.sleep(1.5)
        self.lua(ENTITIES % (int(at["surface"]), *area))
        game = collections.Counter((self.server.data_dir / "script-output" / "things.txt").read_text(encoding="utf-8").splitlines())
        held = self.zenith.ask(nauvis.HOLDS, json.dumps([area[0], area[1], 2 * w, 2 * h]))
        mine = collections.Counter(n for n, _x, _y in held["ents"]) + collections.Counter(held["movers"])
        lost = {n: c - mine[n] for n, c in game.items() if c > mine[n]}
        return {"pictures": [p for _t, p in shots], "in_factorio": sum(game.values()), "in_zenith": sum(mine.values()), "not_in_zenith": lost}

    def windows(self, name: str) -> dict:
        """A step with a window, a page or mouse actions."""
        s = self.look("stage", name)
        surface = int(s["surface"])
        self.lua(CARRY % (surface, s["x"], s["y"]))
        self.look("gone")
        self.go(surface, s["x"], s["y"])
        view, opened, page = s.get("view"), s.get("opened"), s.get("page")
        self.zenith.ask(VIEW, json.dumps([1, 0]))
        if s.get("hand"):
            self.zenith.ask(HOLD, s["hand"])
        if view:
            self.zenith.ask(MAP, f"{int(view['surface']) if int(view['surface']) != surface else 0},{view['x']},{view['y']},{s.get('zoom') or 1}")
        shown = ""
        if opened:
            shown = self.zenith.ask(nauvis.OPEN, json.dumps([opened["name"], opened["x"], opened["y"]]))
            if shown in ("", "not there"):
                raise RuntimeError(f"{opened['name']} {'is not there' if shown else 'has no window'} in Zenith")
        elif page:
            kind, what = page[0], page[1]
            self.zenith.ask(gleba.RESEARCH if kind == "technology" else gleba.PEDIA, what if kind == "technology" else f"{PAGE_KINDS.get(kind, kind.lower())},{what}")
        self.zenith.ask(SETTLE, "3" if self.a.headless else "10", 40)
        if not s.get("mouse"):
            files = [name + ".png"]
            if not self.a.headless:
                self.zenith.ask(BURST, json.dumps([[600, self.file(files[0])]]))
            return {"pictures": files, "window": shown}
        moves = self.moves(s)
        grabs = [str(a[1]) for a in moves if a[0] == "grab"]
        if self.a.headless:
            return {"pictures": [g + ".png" for g in grabs], "window": shown}
        before = self.look("things", surface, s["x"], s["y"])
        self.act(moves)
        out = {"pictures": [g + ".png" for g in grabs], "window": shown, "before": before, "after": self.look("things", surface, s["x"], s["y"]),
               "state": self.zenith.ask(STATE),
               "said": self.look("said")}
        return out

    def moves(self, s: dict) -> list:
        """The step's actions with its places in the world where Zenith draws them."""
        acts = s["actions"]
        acts = [acts[k] for k in sorted(acts, key=int)] if isinstance(acts, dict) else acts
        acts = [list(a.values()) if isinstance(a, dict) else list(a) for a in acts]
        view, zoom = s.get("view"), s.get("zoom") or 1
        mid = (view["x"], view["y"]) if view else (s["x"], s["y"])
        world = [i for i, a in enumerate(acts) if a[0] == "move" and (s.get("world") or view and abs(a[1] - 960) < 400 and abs(a[2] - 540) < 300)]
        if world:
            at = [[mid[0] + (acts[i][1] - 960) / (32 * zoom), mid[1] + (acts[i][2] - 540) / (32 * zoom)] for i in world]
            for i, (x, y) in zip(world, self.zenith.ask(PROJECT, json.dumps(at))):
                acts[i] = ["move", min(1915, max(5, x)), min(1075, max(5, y))]
        return acts

    def act(self, moves: list) -> None:
        """The real mouse and keys over Zenith's window, brought to the front for it."""
        import hover
        import look_run
        if look_run.screen_locked():
            raise RuntimeError("the screen is locked: no mouse steps")
        self.zenith.ask(FRONT)
        try:
            tree = owner_game.tree(owner_game.processes(), self.zenith.proc.pid)  # (Godot's console program starts another one)
            window = next((w for w in map(hover.window_of, tree) if w), None)
            if window is None:
                raise RuntimeError("Zenith's window was not found")
            if self.hands.GetForegroundWindow() != window:
                hover.key(hover.VK["alt"])  # whose key was pressed last may bring its window to the front
                hover.focus(window)
                time.sleep(0.4)
            if hover.client_rect(window)[2:] != (hover.W, hover.H):
                raise RuntimeError(f"Zenith's window is {hover.client_rect(window)[2:]}, not {hover.W}x{hover.H}: this needs a screen of that size")
            for grabbed in hover.run_actions(window, moves, self.out):
                self.as_jpg(self.out / f"{grabbed}.png")
        finally:
            hover.let_go()
            self.hands.let_go()
            if self.zenith.proc.poll() is None and not self.hands.stopped.is_set():  # (stopped: the window is closed at once instead)
                self.zenith.ask(BACK)

    @staticmethod
    def as_jpg(path: pathlib.Path) -> None:
        from PIL import Image
        with Image.open(path) as im:
            im.convert("RGB").save(path.with_suffix(".jpg"), quality=92)
        path.unlink()


PAGE_KINDS = {"SpaceLocation": "planet", "Entity": "entity", "Item": "item", "Recipe": "recipe", "Fluid": "fluid", "Tile": "tile", "Technology": "technology"}


def screen_big_enough() -> bool:
    user = ctypes.windll.user32
    return user.GetSystemMetrics(0) >= 1920 and user.GetSystemMetrics(1) >= 1080
