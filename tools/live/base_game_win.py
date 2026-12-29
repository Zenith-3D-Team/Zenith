#!/usr/bin/env python3
"""The base game's win, Space Age off: real Factorio makes a new map with a finished rocket in a powered silo beside the
character, Zenith opens the silo and presses its Launch button (client/tests/base_game_win_live.gd), and this asks both what
happened: did the rocket go, does Factorio count the game as won, does the game go on, and is Zenith told of it once (`won`)
and shows its win screen.

    python tools/live/base_game_win.py [--window --out <dir>] [--port 35800]

About a minute, on a scratch server and a map of its own. Without --window the client is headless: the last question is then
answered from the interface's texts, with no picture. With it: muted, off the screen, and pictures in --out."""
import argparse
import json
import os
import pathlib
import subprocess
import sys
import tempfile
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
from belt_truth_run import WindowLock  # noqa: E402
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
from check import godot_path  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

LUA = "/sc __factorio-3d-bridge__ "
OFF = ("space-age", "quality", "elevated-rails", "recycler")
PUPPET = "local c=package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get() "
SILO = """local s=c.surface local f=c.force local at=s.find_non_colliding_position('rocket-silo',{c.position.x+9,c.position.y},60,1)
local silo=s.create_entity{name='rocket-silo',position=at,force=f,raise_built=true}
local near=s.find_non_colliding_position('substation',{at.x,at.y+7},8,1) s.create_entity{name='substation',position=near,force=f,raise_built=true}
local src=s.find_non_colliding_position('electric-energy-interface',{near.x+3,near.y},8,1)
s.create_entity{name='electric-energy-interface',position=src,force=f,raise_built=true}
silo.rocket_parts=silo.prototype.rocket_parts_required
c.teleport(s.find_non_colliding_position('character',{at.x-6,at.y},6,0.5) or c.position) rcon.print(silo.unit_number)"""
STATE = """local silo=game.surfaces.nauvis.find_entities_filtered{name='rocket-silo'}[1] local n for k,v in pairs(defines.rocket_silo_status) do if v==silo.rocket_silo_status then n=k end end
rcon.print(helpers.table_to_json{tick=game.tick,silo=n,rockets=silo.force.rockets_launched,won=game.finished or false,going_on=game.finished_but_continuing or false})"""

results = []


def report(ok, what, detail=""):
    results.append(bool(ok))
    print(("PASS " if ok else "FAIL ") + what + (f"  ({detail})" if detail else ""), flush=True)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--port", type=int, default=35800)
    ap.add_argument("--window", action="store_true")
    ap.add_argument("--out", type=pathlib.Path)
    frame_cap.add_argument(ap, "logic")
    a = ap.parse_args()
    cap = frame_cap.choose("logic", a.fps_cap)
    if a.window:
        owner_game.refuse()
    out = (a.out or pathlib.Path(tempfile.mkdtemp(prefix="zenith-base-win-"))).resolve()
    (out / "appdata").mkdir(parents=True, exist_ok=True)
    (out / "go").unlink(missing_ok=True)
    (out / "settings.cfg").write_text('[graphics]\n\nresolution="1920x1080"\n', encoding="utf-8")
    window = WindowLock(pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", out / "window.lock")), owner="base-game-win", wait=600.0) \
        if a.window else None
    server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2, seed=7)
    server.mods_dir.mkdir(parents=True, exist_ok=True)
    (server.mods_dir / "mod-list.json").write_text(json.dumps({"mods": [{"name": "base", "enabled": True},
        {"name": "factorio-3d-bridge", "enabled": True}] + [{"name": n, "enabled": False} for n in OFF]}), encoding="utf-8")
    client = None

    def lua(code):
        said = server.rcon(LUA + "local ok,why=pcall(function() " + " ".join(code.split()) + " end) "
                           "if not ok then rcon.print('LUA: '..tostring(why)) end", timeout=20).strip()
        if said.startswith("LUA: "):
            raise RuntimeError(said)
        return said

    def state():
        return json.loads(lua(STATE))

    try:
        if window:
            window.acquire()
        server.start(wait_timeout=120)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a save's first command only warns
        report(lua("rcon.print(script.active_mods['space-age']==nil and script.active_mods.base)") not in ("", "false"),
               "Factorio runs without Space Age", lua("rcon.print(script.active_mods.base)"))
        cmd = [str(godot_path()), "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log")]
        cmd += ["--position", "20000,20000", "--resolution", "1920x1080"] if a.window else ["--headless"]
        cmd += ["-s", "res://tests/base_game_win_live.gd", "--", f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu",
                f"--settings-file={out / 'settings.cfg'}", f"--win-go={out / 'go'}"] + ([f"--win-to={out}"] if a.window else [])
        client = owner_game.open_window(cap.apply(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                  env=dict(os.environ, APPDATA=str(out / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        made, said, seen = False, {}, []
        for line in client.stdout:
            if "SCRIPT ERROR" in line:
                print(line.rstrip()[:260], flush=True)
            if not line.startswith("base_game_win: "):
                continue
            what, _, rest = line[15:].strip().partition(" ")
            said[what] = rest
            if what == "in":  # in the world: its silo, and its rocket at ten times the speed
                made = lua(PUPPET + SILO).isdigit()
                lua("game.speed=10 rcon.print(1)")
                end = time.time() + 40
                while state()["silo"] != "rocket_ready" and time.time() < end:
                    time.sleep(0.5)
                lua("game.speed=1 rcon.print(1)")
                (out / "go").write_text("", encoding="ascii")  # the client waits for it with the silo's window
                report(state()["silo"] == "rocket_ready", "a rocket stands ready in the silo", state()["silo"])
            elif what == "launch":
                report(rest == "pressed", "Zenith's silo window has a Launch button that can be pressed", rest)
            elif what == "watch":
                seen.append(state())
        client.wait()
        if not made:
            report(False, "Zenith got into the game", "see " + str(out / "godot.log"))
            return 1
        end = state()
        report(end["rockets"] == 1, "the rocket left", f"{end['rockets']} launched")
        report(end["won"] or end["going_on"], "Factorio counts the game as won", json.dumps(end))
        time.sleep(1.0)
        after = state()["tick"]
        report(after > end["tick"] + 30, "the game goes on after it", f"{after - end['tick']} ticks in the next second")
        won = json.loads(said.get("won") or "[]")
        report(len(won) == 1 and [won[0].get(k) for k in ("w", "sa", "lv")] == [1, 0, "freeplay"] and won[0].get("played", 0) > 0,
               "Zenith is told once that the game is won (`won`)", json.dumps(won))
        report(said.get("screen") == "open" and said.get("win", "none") != "none", "Zenith shows its win screen, and Continue closes it",
               said.get("win", "none"))
        print(cap.result(log=out / "godot.log", no_ups="not measured (the game runs at ten times its speed for a while)"))
        if a.window:
            print("pictures: " + str(out))
        return 0 if all(results) else 1
    finally:
        if client is not None and client.poll() is None:
            client.kill()
        server.cleanup()
        if window:
            window.release()


if __name__ == "__main__":
    sys.exit(main())
