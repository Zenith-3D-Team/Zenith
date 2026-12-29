#!/usr/bin/env python3
"""Asteroid collectors' arms in real Factorio (client/tests/collector_arms_live.gd): pictures and numbers from a muted
1920x1080 window placed off the screen. A new map each time, so no save is touched:

    python tools/look/collector_arms_live.py --out <dir> [--headless] [-- client arguments, such as --collector-cache=off]

On a new platform stand five collectors of different quality (1, 3, 4 and 6 arms facing north, 6 arms facing west) that
take promethium chunks only, so nothing but this script's chunks is caught. The client's cues make chunks and switch the
power. At the end: contact sheets of the pictures (with Pillow), what each collector really caught, and the UPS. It doesn't
start while the owner plays, and stops when they start a game (tools/owner_game.py)."""
import argparse
import json
import os
import pathlib
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path[:0] = [str(REPO / "tools"), str(REPO / "tools" / "look")]
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
import test_profile  # noqa: E402
import test_telemetry  # noqa: E402
from belt_truth_run import WindowLock  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

SAY = "collector_arms_live: "
# quality, x, y, facing, arms (a tile past the platform's edge, or the game says `no_path` and the arms stay in)
COLLECTORS = [("normal", -10.5, -15.5, "north", 1), ("rare", -4.5, -15.5, "north", 3), ("legendary", 1.5, -15.5, "north", 6),
              ("epic", 7.5, -15.5, "north", 4), ("legendary", -12.5, -8.5, "west", 6)]
SETUP = """/sc local p=game.forces.player.platforms[%d] local s=p.surface local f=game.forces.player
local t={} for x=-13,11 do for y=-16,-6 do t[#t+1]={name='space-platform-foundation',position={x,y}} end end
for x=10,13 do for y=-24,-14 do t[#t+1]={name='space-platform-foundation',position={x,y}} end end s.set_tiles(t)
pcall(function() s.always_day=true end) CA={p=p,s=s,c={}}
CA.power=function(on) for _,e in pairs(s.find_entities_filtered{name='electric-energy-interface'}) do e.destroy() end
if on then s.create_entity{name='electric-energy-interface',position={3,-8},force=f} end end
s.create_entity{name='substation',position={-3,-10},force=f} CA.power(true)
for _,r in ipairs(helpers.json_to_table('%s')) do local e=s.create_entity{name='asteroid-collector',position={r[2],r[3]},
direction=defines.direction[r[4]],quality=r[1],force=f} if e then e.set_filter(1,'promethium-asteroid-chunk') CA.c[#CA.c+1]=e end end
CA.caught=0 CA.chunks=function(vy) local l={} for _,e in pairs(CA.c) do local i=e.get_inventory(defines.inventory.chest)
local n=i.get_item_count('promethium-asteroid-chunk') CA.caught=CA.caught+n CA.each=CA.each or {} CA.each[e.unit_number]=(CA.each[e.unit_number] or 0)+n i.clear() end
for x=-15,12,3 do for y=-27,-18,3 do l[#l+1]={name='promethium-asteroid-chunk',position={x+(y%%2)*1.3,y-(vy>0 and 6 or 0)},movement={0,vy}} end end
for x=-24,-15,3 do for y=-14,-3,3 do l[#l+1]={name='promethium-asteroid-chunk',position={x,y+(x%%2)*1.3},movement={0,0}} end end
p.create_asteroid_chunks(l) return #l end
rcon.print(#CA.c)"""
CUES = {"none": "rcon.print(0)", "still": "rcon.print(CA.chunks(0))", "drift": "rcon.print(CA.chunks(0.04))",
        "off": "CA.chunks(0) CA.off=game.tick+30 script.on_nth_tick(1,function() if CA.off and game.tick>=CA.off then CA.off=nil CA.power(false) end end) rcon.print(1)",
        "on": "CA.power(true) rcon.print(CA.chunks(0))"}


def sheets(out):
    """One picture per step with all its shots in order."""
    try:
        from PIL import Image, ImageDraw
    except ImportError:
        print("no contact sheets: Pillow isn't installed")
        return
    steps = {}
    for shot in sorted(out.glob("*.jpg")):
        if not shot.name.startswith("sheet-"):
            steps.setdefault("away" if shot.name.startswith("away") else shot.stem.rsplit("-", 1)[0], []).append(shot)
    for name, shots in steps.items():
        wide, tall, across = 640, 360, 4
        page = Image.new("RGB", (wide * across, tall * -(-len(shots) // across)))
        for i, shot in enumerate(shots):
            with Image.open(shot) as im:
                page.paste(im.resize((wide, tall)), (i % across * wide, i // across * tall))
            ImageDraw.Draw(page).text((i % across * wide + 8, i // across * tall + 6), shot.stem, fill="yellow")
        page.save(out / f"sheet-{name}.jpg", quality=88)
    print("contact sheets:", ", ".join(steps))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--out", required=True)
    ap.add_argument("--port", type=int, default=35450)
    ap.add_argument("--headless", action="store_true", help="no window and no pictures: only the numbers, at the lowest priority")
    ap.add_argument("--godot", default=str(test_telemetry.main_checkout() / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    cap = frame_cap.choose("look", a.fps_cap)
    test_telemetry.refuse_if_locked()
    if a.headless:
        from vehicle_clips_live import slow_down
        slow_down((test_telemetry.pace() or {}).get("cores") or max(1, (os.cpu_count() or 4) // 4))
    else:
        owner_game.refuse()
    out = pathlib.Path(a.out).resolve()
    (out / "appdata").mkdir(parents=True, exist_ok=True)
    for old in out.glob("*.jpg"):
        old.unlink()
    (out / "settings.cfg").write_text('[graphics]\n\nwindow_mode="windowed"\nresolution="1920x1080"\n',
                                      encoding="utf-8", newline="\n")
    profile = test_profile.for_tool("bare", REPO)
    window = None
    if not a.headless:
        window = WindowLock(test_telemetry.main_checkout() / "art-src/alt/runs/window.lock", owner="collector-arms-look", wait=300.0)
        window.acquire()
    server, client, bad, ticks, result = None, None, 0, None, ""
    try:
        server = ScratchServer(udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2)
        server.start(wait_timeout=180)
        for _ in range(2):
            server.rcon("/sc rcon.print(1)")  # a map's first command only warns
        cmd = [a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log"),
               *(["--headless"] if a.headless else ["--position", "20000,20000", "--resolution", "1920x1080"]),
               "-s", "res://tests/collector_arms_live.gd", "--", f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu",
               f"--settings-file={out / 'settings.cfg'}", *profile["args"], f"--live-to={out}",
               "--live-arms=" + ",".join(str(c[4]) for c in COLLECTORS), *[r for r in rest if r != "--"]]
        client = owner_game.open_window(cap.apply(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                  env=dict(os.environ, APPDATA=str(out / "appdata")), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        for line in client.stdout:
            line = line.rstrip()
            bad += "SCRIPT ERROR" in line
            if SAY in line or "SCRIPT ERROR" in line or "[profile]" in line:
                print(line[:300], flush=True)
            if SAY not in line:
                continue
            words = line.split(SAY, 1)[1].split()
            if words[0] == "here":
                told = server.rcon("/f3d-platform new", timeout=30)
                index = int(told.split("platform ")[1].split(" ")[0])
                made = server.rcon((SETUP % (index, json.dumps([c[:4] for c in COLLECTORS]))).replace("\n", " "), timeout=60).strip()
                print("collectors made:", made, "|", server.rcon(f"/f3d-platform board {index}").strip(), flush=True)
                bad += made != str(len(COLLECTORS))
                ticks = (int(server.rcon("/sc rcon.print(game.tick)")), time.time())
            elif words[0] == "cue":
                if words[1] != "none":
                    print("   chunks:", server.rcon("/sc " + CUES[words[1]]).strip(), flush=True)
            elif words[0] == "result":
                result = line
        code = client.wait()
        each = server.rcon("/sc local o={} for _,e in pairs(CA.c) do o[#o+1]=(CA.each or {})[e.unit_number] or 0 end rcon.print(table.concat(o,' '))").split()
        print("chunks each collector caught before the last cue:", *each)
        bad += len(each) != len(COLLECTORS) or "0" in each
        caught = int(server.rcon("/sc for _,e in pairs(CA.c) do CA.caught=CA.caught+e.get_inventory(defines.inventory.chest)"
                                 ".get_item_count('promethium-asteroid-chunk') end rcon.print(CA.caught)"))
        ups = (int(server.rcon("/sc rcon.print(game.tick)")) - ticks[0]) / (time.time() - ticks[1])
        print("the game caught %d chunks; UPS %.1f%s" % (caught, ups, "" if ups >= 59 else " (too slow to judge how it looks)"))
        seen = dict(w.split("=") for w in result.split() if "=" in w)
        bad += not seen or int(seen["jumps"]) > 0 or float(seen["held_off"]) > 1.5 or int(seen["most_out"]) < 10 or caught < 20
        if not a.headless:
            sheets(out)
            print(cap.result(log=out / "godot.log", ups=ups))
        slow = ups < frame_cap.UPS_MIN
        print("collector_arms_live:", "FAILED (exit %d, %d wrong)" % (code, bad) if bad or code else
              "INVALID (the game ran too slowly; the pictures show shapes, not movement)" if slow else "OK")
        return 1 if bad else code or (2 if slow else 0)
    finally:
        if client is not None and client.poll() is None:
            client.kill()
        if server is not None:
            server.cleanup()
        if window is not None:
            window.release()


if __name__ == "__main__":
    sys.exit(main())
