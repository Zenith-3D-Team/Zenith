#!/usr/bin/env python3
"""A model pack's glTF clips on vehicles in real Factorio (client/tests/vehicle_clips_live.gd): numbers and pictures from a
muted 1920x1080 window placed off the screen. A new map each time, so no save is touched:

    python tools/look/vehicle_clips_live.py --out <dir> [--headless] [-- client arguments, such as --models-dir=... --vehicle-clips=off]

It makes a small pack: a car and a locomotive with an arm on the right side that the clip turns once every 12 tiles, and
wheels that the clip also lifts (they must keep rolling on the ground instead); a spidertron with an arm that turns once in
2 seconds. The game's own positions say how far each vehicle went; the client says how far its clip did."""
import argparse
import ctypes
import json
import math
import os
import pathlib
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path[:0] = [str(REPO / "tools"), str(REPO / "tools" / "models")]
import frame_cap  # noqa: E402
import glb_write  # noqa: E402
import owner_game  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

TILES_A_LOOP = 12.0  # period 4 at 3 tiles a second
CLOCK_PERIOD = 2.0
PUPPET = "package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get()"
COLOURS = {"body": (0.16, 0.30, 0.52), "arm": (0.95, 0.75, 0.05), "tyre": (0.05, 0.05, 0.05), "spoke": (0.95, 0.95, 0.95)}
# A paved strip with the car's lane at y 0, the rails at y -9 and the spidertron at (0, 9); each tick the speeds go
# towards their goals, faster when braking (the car's angle is kept here: the game rounds small turns of it away).
SETUP = """/sc local s=game.surfaces.nauvis s.request_to_generate_chunks({0,0},4) s.force_generate_chunk_requests()
local a={{-90,-30},{90,30}} for _,e in pairs(s.find_entities_filtered{area=a}) do if e.type~='character' then e.destroy() end end
local t={} for x=-90,89 do for y=-30,29 do t[#t+1]={name='refined-concrete',position={x,y}} end end s.set_tiles(t)
s.destroy_decoratives{area=a} s.always_day=true s.peaceful_mode=true local E=defines.direction.east
for i=-40,39 do s.create_entity{name='straight-rail',position={2*i+1,-9},direction=E,force='player'} end
VC={goal=0,v=0,turn=0,spin=0,at=0.25} VC.car=s.create_entity{name='car',position={-30,0},direction=E,force='player'}
VC.loco=s.create_entity{name='locomotive',position={-29,-9},direction=E,force='player'} VC.loco.train.manual_mode=true
VC.spider=s.create_entity{name='spidertron',position={0,9},force='player'}
script.on_nth_tick(1,function() local d=VC.goal-VC.v local r=(VC.goal==0) and 0.01 or 0.004
VC.v=VC.v+math.max(-r,math.min(r,d)) VC.spin=VC.spin+math.max(-0.0002,math.min(0.0002,VC.turn-VC.spin))
if VC.car.valid then VC.car.speed=VC.v if VC.spin~=0 then VC.at=(VC.at+VC.spin)%1 VC.car.orientation=VC.at end end
if VC.loco.valid then VC.loco.train.speed=VC.v end end)
rcon.print((VC.car and 1 or 0)..(VC.loco and 1 or 0)..(VC.spider and 1 or 0))"""
WHERE = "/sc rcon.print(VC.car.position.x..','..VC.car.position.y..','..VC.loco.position.x..','..game.tick)"


def block(model, name, lo, hi, material, origin=(0, 0, 0)):
    part = glb_write.Part(name, origin)
    (x0, y0, z0), (x1, y1, z1) = lo, hi
    for points in ([(x0, y0, z1), (x1, y0, z1), (x1, y1, z1), (x0, y1, z1)], [(x1, y0, z0), (x0, y0, z0), (x0, y1, z0), (x1, y1, z0)],
                   [(x1, y0, z1), (x1, y0, z0), (x1, y1, z0), (x1, y1, z1)], [(x0, y0, z0), (x0, y0, z1), (x0, y1, z1), (x0, y1, z0)],
                   [(x0, y1, z1), (x1, y1, z1), (x1, y1, z0), (x0, y1, z0)], [(x0, y0, z0), (x1, y0, z0), (x1, y0, z1), (x0, y0, z1)]):
        part.face(material, points, [(0, 0), (1, 0), (1, 1), (0, 1)])
    return model.add(part)


def wheel(model, name, origin, radius):
    part = glb_write.Part(name, origin)
    rim = [(math.cos(i * math.tau / 20) * radius, math.sin(i * math.tau / 20) * radius) for i in range(20)]
    uv = [(0, 0)] * 20
    part.face("tyre", [(0.09, y, -z) for z, y in rim], uv)
    part.face("tyre", [(-0.09, y, z) for z, y in rim], uv)
    for (z0, y0), (z1, y1) in zip(rim, rim[1:] + rim[:1]):
        part.face("tyre", [(-0.09, y0, -z0), (0.09, y0, -z0), (0.09, y1, -z1), (-0.09, y1, -z1)], uv[:4])
    part.face("spoke", [(0.10, 0, 0.05), (0.10, 0, -0.05), (0.10, radius * 0.95, -0.05), (0.10, radius * 0.95, 0.05)], uv[:4])
    return model.add(part)


def vehicle(size, wheels, arm_at, arm):
    """A box `size` (wide, floor, tall, long) with `wheels` (name, x, z, radius) and an arm the clip turns forward."""
    wide, floor, tall, long = size
    m = glb_write.Model("tools/look/vehicle_clips_live.py")
    m.materials = {n: {"pbrMetallicRoughness": {"baseColorFactor": [*c, 1.0], "metallicFactor": 0.0, "roughnessFactor": 0.7}}
                   for n, c in COLOURS.items()}
    block(m, "body", (-wide / 2, floor, -long / 2), (wide / 2, tall, long / 2), "body")
    block(m, "Arm", (0, -0.08, -0.08), (0.12, arm, 0.08), "arm", arm_at)
    times = [i / 8 for i in range(9)]
    turn = [(-math.sin(t * math.pi), 0.0, 0.0, math.cos(t * math.pi)) for t in times]
    tracks = [("Arm", "rotation", times, turn)]
    for name, x, z, radius in wheels:
        wheel(m, name, (x, radius, z), radius)
        tracks.append((name, "translation", [0.0, 0.5, 1.0], [(x, radius, z), (x, radius + 1.0, z), (x, radius, z)]))
    m.animations = [{"name": "drive", "tracks": tracks}]
    return m


def make_pack(folder):
    folder.mkdir(parents=True, exist_ok=True)
    car = [("anim_wheel_front", 0.72, -0.8, 0.34), ("anim_wheel_front.001", -0.72, -0.8, 0.34),
           ("anim_wheel_rear", 0.72, 0.8, 0.34), ("anim_wheel_rear.001", -0.72, 0.8, 0.34)]
    rail = [("anim_wheel_rail" + (".%03d" % i if i else ""), 0.8, z, 0.4) for i, z in enumerate((-2.0, 0.0, 2.0))]
    vehicle((1.3, 0.35, 1.0, 2.6), car, (0.85, 0.95, 0.0), 0.8).save(folder / "car.glb")
    vehicle((1.6, 0.5, 1.8, 5.6), rail, (0.95, 1.7, 0.0), 1.1).save(folder / "locomotive.glb")
    vehicle((1.6, 1.0, 1.8, 1.6), [], (0.85, 1.5, 0.0), 1.0).save(folder / "spidertron.glb")
    baked = {"car": {"period": TILES_A_LOOP / 3}, "locomotive": {"period": TILES_A_LOOP / 3}, "spidertron": {"period": CLOCK_PERIOD}}
    (folder / "pack.json").write_text(json.dumps({"name": "Clip test", "shading": "pbr", "animations": {
        k: {"parts": {"baked": v}} for k, v in baked.items()}}, indent=1), encoding="utf-8")


def slow_down(cores):
    """This run and what it starts get the lowest priority and `cores` cores, beside whatever the PC is used for: the
    distances stay true."""
    if os.name == "nt":
        kernel = ctypes.WinDLL("kernel32")
        me = ctypes.c_void_p(kernel.GetCurrentProcess())
        kernel.SetProcessAffinityMask(me, ctypes.c_size_t((1 << cores) - 1 << max(0, os.cpu_count() - cores)))
        kernel.SetPriorityClass(me, 0x40)
    else:
        os.nice(19)
    print(f"lowest priority, {cores} cores", flush=True)


def step(server, line, seen):
    """One of the client's cues: `cue <name> goal=<tiles a tick> turn=<turns a tick> [back]`; or its reading at rest."""
    words = line.split("vehicle_clips_live: ", 1)[1].split()
    if words[0] == "cue":
        given = dict(w.split("=") for w in words[2:] if "=" in w)
        back = "VC.car.teleport({-30,0}) VC.car.orientation=0.25 VC.at=0.25 VC.spin=0 " if "back" in words else ""
        server.rcon("/sc %sVC.goal=%s VC.turn=%s rcon.print(1)" % (back, given["goal"], given.get("turn", "0")))
    elif words[0] == "rest":
        x, y, train, tick = (float(v) for v in server.rcon(WHERE).split(","))
        got = {k: float(v) for k, v in (w.split("=") for w in words[2:])}
        seen.append((words[1], x, train, tick, got, time.time()))


def compare(seen):
    """From one rest to the next, straight ahead or back: the way in the game against the clip's and the wheels' turns."""
    bad = 0
    for a, b in zip(seen, seen[1:]):
        for who, at in (("car", 1), ("loco", 2)):
            way = b[at] - a[at]
            clip = (b[4][who] - a[4][who]) * TILES_A_LOOP
            wheel_way = b[4][who + "_wheel"] - a[4][who + "_wheel"]
            ok = abs(clip - way) < 0.15 and abs(wheel_way - way) < 0.15
            bad += not ok
            print("%-4s %-5s -> %-6s the game %8.2f tiles, clip %8.2f, wheels %8.2f  %s" % (
                who, a[0], b[0], way, clip, wheel_way, "ok" if ok else "WRONG"))
        ticks = (b[3] - a[3]) / (b[5] - a[5])
        print("     UPS %.1f" % ticks, "" if ticks > 58 else "(too slow to judge how it looks; the distances still count)")
    return bad


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=35430)
    ap.add_argument("--short", action="store_true", help="only ahead and stop, for the switch off")
    ap.add_argument("--headless", action="store_true", help="no window and no pictures: only the numbers")
    ap.add_argument("--godot", default=str(REPO.parents[2] / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    cap = frame_cap.choose("look", a.fps_cap)
    test_telemetry.refuse_if_locked()
    if a.headless:
        slow_down((test_telemetry.pace() or {}).get("cores") or max(1, (os.cpu_count() or 4) // 4))
    else:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    (out / "appdata").mkdir(parents=True, exist_ok=True)
    make_pack(out / "pack")
    (out / "settings.cfg").write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\n', encoding="utf-8", newline="\n")
    lock = pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", REPO.parents[2] / "art-src/alt/runs/window.lock"))
    window = WindowLock(lock, owner="vehicle-clips", wait=1200.0)
    window.acquire()
    server, client, seen, code = None, None, [], 1
    try:
        server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2)
        server.start(wait_timeout=180)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        made = server.rcon(SETUP.replace("\n", " "), timeout=60).strip()
        if made != "111":
            print("the vehicles weren't made:", made)
            return 1
        cmd = [a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log"),
               *(["--headless"] if a.headless else ["--position", "20000,20000", "--resolution", "1920x1080"]), "-s", "res://tests/vehicle_clips_live.gd", "--",
               f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu", f"--settings-file={out / 'settings.cfg'}",
               f"--models={out / 'pack'}", "--models-first", f"--live-to={out}", *(["--live-short"] if a.short else []),
               *[r for r in rest if r != "--"]]
        client = owner_game.open_window(cap.apply(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                  env=dict(os.environ, APPDATA=str(out / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        for line in client.stdout:
            if "vehicle_clips_live:" in line or "SCRIPT ERROR" in line or "[profile]" in line:
                print(line.rstrip()[:300], flush=True)
            if "vehicle_clips_live: here" in line:
                server.rcon(f"/sc __factorio-3d-bridge__ local p={PUPPET} p.teleport({{0,4}},'nauvis') rcon.print(1)")
            elif "vehicle_clips_live: " in line:
                step(server, line.rstrip(), seen)
        code = client.wait()
        if not a.headless:
            ups = [(b[3] - s[3]) / (b[5] - s[5]) for s, b in zip(seen, seen[1:])]
            print(cap.result(log=out / "godot.log", ups=min(ups) if ups else None))
        return 1 if compare(seen) and "--vehicle-clips=off" not in rest else code
    finally:
        if client is not None and client.poll() is None:
            client.kill()
        if server is not None:
            server.cleanup()
        window.release()


if __name__ == "__main__":
    sys.exit(main())
