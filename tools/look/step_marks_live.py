#!/usr/bin/env python3
"""Footprints and step effects in a real Factorio save, as pictures (client/tests/step_marks_live.gd), in a muted window
placed off the screen. The save and the settings are copied; the originals are only read:

    python tools/look/step_marks_live.py --save <save.zip> --out <dir> [--settings <settings.cfg>] [--states dry,rain]
        [--set 'section/key=value' ...] [-- client arguments, such as --addons=... --models-dir=...]

It takes the window lock, finds open ground of each kind near the start of the map, and moves only the copy's character."""
import argparse
import os
import pathlib
import re
import shutil
import subprocess
import sys
import time

REPO = pathlib.Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "tools"))
from belt_truth_run import WindowLock  # noqa: E402
import frame_cap  # noqa: E402
import owner_game  # noqa: E402
from scratch_server import ScratchServer  # noqa: E402

PUPPET = "package.loaded['__factorio-3d-bridge__/scripts/puppet.lua'].get()"
# Open strips: 16 tiles of one ground eastward with nothing built within 3 tiles.
FIND = """/sc __factorio-3d-bridge__ local s=game.surfaces.nauvis local out={}
for _,n in pairs({%s}) do local best for r=8,250,6 do if best then break end for _,t in pairs(s.find_tiles_filtered{name=n,
area={{-r-6,-r-6},{r+6,r+6}},limit=60000}) do local x,y=t.position.x,t.position.y if math.max(math.abs(x),math.abs(y))>=r and x%%2==0 and y%%2==0
and s.get_tile(x+8,y).name==n and s.get_tile(x+15,y).name==n and s.count_entities_filtered{area={{x-2,y-3},{x+18,y+4}},limit=1}==0 then local ok=true
for d=0,15 do if s.get_tile(x+d,y).name~=n or s.get_tile(x+d,y-1).name~=n then ok=false break end end
if ok then best={x+.5,y+.5} break end end end end if best then out[#out+1]=n..','..best[1]..','..best[2]..',4' end end rcon.print(table.concat(out,';'))"""


def settings_copy(src, dst, changes):
    text = pathlib.Path(src).read_text(encoding="utf-8") if src else ""
    for change in changes:
        where, value = change.split("=", 1)
        section, key = where.split("/", 1)
        line = f"{key}={value}"
        body = re.search(r"(?ms)^\[%s\]\n(.*?)(?=^\[|\Z)" % re.escape(section), text)
        if not body:
            text += f"\n[{section}]\n\n{line}\n"
        elif re.search(r"(?m)^%s=.*$" % re.escape(key), body[1]):
            text = text[:body.start(1)] + re.sub(r"(?m)^%s=.*$" % re.escape(key), lambda _m: line, body[1]) + text[body.end(1):]
        else:
            text = text[:body.start(1)] + "\n" + line + "\n" + text[body.start(1):]
    dst.write_text(text, encoding="utf-8", newline="\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--save", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--settings")
    ap.add_argument("--set", action="append", default=[])
    ap.add_argument("--states", default="dry,rain")
    ap.add_argument("--tiles", default="concrete,stone-path,grass-1,grass-2,dirt-6,sand-1")
    ap.add_argument("--port", type=int, default=35410)
    ap.add_argument("--godot", default=str(REPO.parents[2] / "art-src/godot-build/out/4.8-clang/godot_editor_x86_64.exe"))
    frame_cap.add_argument(ap, "look")
    a, rest = ap.parse_known_args()
    out = pathlib.Path(a.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    appdata = out / "appdata"
    appdata.mkdir(exist_ok=True)
    save = out / "copy.zip"
    shutil.copy2(a.save, save)
    settings_copy(a.settings, out / "settings.cfg", ['graphics/window_mode="windowed"', 'graphics/resolution="1920x1080"', *a.set])
    cap = frame_cap.choose("look", a.fps_cap, given=a.set)
    lock = pathlib.Path(os.environ.get("ZENITH_WINDOW_LOCK", REPO.parents[2] / "art-src/alt/runs/window.lock"))
    window = WindowLock(lock, owner="step-marks", wait=1200.0)
    owner_game.refuse()
    window.acquire()
    try:
        server = ScratchServer(save_path=save, udp_port=a.port, game_port=a.port + 1, rcon_port=a.port + 2)
        client = None
        try:
            server.start(wait_timeout=120)
            for _ in range(2):
                server.rcon("/sc rcon.print(1)")  # a save's first command only warns
            spots = server.rcon(FIND.replace("\n", " ") % ",".join(f"'{t}'" for t in a.tiles.split(",")), timeout=60).strip()
            print("spots:", spots, flush=True)
            where = {s.split(",")[0]: s.split(",")[1:3] for s in spots.split(";") if s}
            cmd = [a.godot, "--path", str(REPO / "client"), "--audio-driver", "Dummy", "--log-file", str(out / "godot.log"),
                   "--position", "20000,20000", "--resolution", "1920x1080", "-s", "res://tests/step_marks_live.gd", "--",
                   f"--factorio-port={a.port}", f"--port={a.port + 3}", "--no-menu", f"--settings-file={out / 'settings.cfg'}",
                   f"--live-spots={spots}", f"--live-to={out}", f"--live-states={a.states}", *[r for r in rest if r != "--"]]
            client = owner_game.open_window(cap.apply(cmd), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
                                      env=dict(os.environ, APPDATA=str(appdata)), creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
            t0, tick0, ups = 0.0, 0, []
            for line in client.stdout:
                if "step_marks_live:" in line or "SCRIPT ERROR" in line or "[profile]" in line:
                    print(line.rstrip()[:260], flush=True)
                if "step_marks_live: put " in line:
                    x, y = where[line.split("put ")[1].strip()]
                    server.rcon(f"/sc __factorio-3d-bridge__ local p={PUPPET} p.teleport({{{x},{y}}},'nauvis') "
                                "p.surface.always_day=true rcon.print(1)")
                    t0, tick0 = time.time(), int(server.rcon("/sc rcon.print(game.tick)"))
                elif ": walked " in line and t0:
                    ups.append((int(server.rcon("/sc rcon.print(game.tick)")) - tick0) / (time.time() - t0))
            code = client.wait()
            print("UPS on each walk: " + ", ".join("%.1f" % u for u in ups))
            print(cap.result(log=out / "godot.log", ups=min(ups) if ups else None))
            return code
        finally:
            if client is not None and client.poll() is None:
                client.kill()
            server.cleanup()
            save.unlink(missing_ok=True)
    finally:
        window.release()


if __name__ == "__main__":
    sys.exit(main())
