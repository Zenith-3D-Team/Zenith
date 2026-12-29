#!/usr/bin/env python3
"""A walking player's belt state over time, with the schedule off and on: does a client ever stand among belts with
no lanes loaded? One scratch server on a copy of a save (never the save itself), tools/bench/bridge_load.py's one
player walking (the average-nobuild profile) once a run, and every few seconds, by RCON: the client's lanes, belts,
sources and actors (storage.f3d.bs), where its character is, and how many belts the world has within 24 tiles of it.

    python tools/bench/sched_walk_probe.py --save <save.zip> [--runs 6] [--cases A,C] [--seconds 70] [--out <dir>]

A sample with belts near the character and no lanes is "bare"; a run with bare samples in a row for --bare-seconds
is reported. Headless counters only. Ports 36950-36952.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import subprocess
import sys
import tempfile
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(HERE))
import sched_load  # noqa: E402
import scratch_server  # noqa: E402

PORTS = (36950, 36951, 36952)
MOD = "__factorio-3d-bridge__"
PROBE = (f"/c {MOD} local st = storage.f3d local b = st and st.bs local out = {{tick = game.tick}} "
         "if st and st.client then out.port = st.client.port end "
         "local c = st and st.puppet if c and c.valid then out.x = math.floor(c.position.x) out.y = math.floor(c.position.y) "
         "out.near = c.surface.count_entities_filtered({type = {'transport-belt', 'underground-belt', 'splitter'}, "
         "area = {{c.position.x - 24, c.position.y - 24}, {c.position.x + 24, c.position.y + 24}}}) end "
         "if b then local n = 0 for _ in pairs(b.lanes) do n = n + 1 end out.lanes = n out.count = b.count "
         "local nb = 0 for _ in pairs(b.belts) do nb = nb + 1 end out.belts = nb out.actors = #b.alist "
         "local ns = 0 for _ in pairs(b.src or {}) do ns = ns + 1 end out.sources = ns "
         "out.work = type(b.work) == 'number' and b.work or nil out.scan = b.scan and b.scan.n or nil "
         "else out.nobs = true end "
         "rcon.print(helpers.table_to_json(out))")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--save", required=True)
    ap.add_argument("--runs", type=int, default=6)
    ap.add_argument("--cases", default="A,C")
    ap.add_argument("--seconds", type=float, default=70.0)
    ap.add_argument("--every", type=float, default=3.0)
    ap.add_argument("--bare-seconds", type=float, default=9.0)
    ap.add_argument("--profile", default="average-nobuild")
    ap.add_argument("--home", default="", help="X,Y: the character is moved there at each run's start")
    ap.add_argument("--extra-rcon", action="append", default=[], help="an RCON command before every run (repeatable)")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "sched-walk-probe"))
    ap.add_argument("--ports", default="%d,%d,%d" % PORTS)
    a = ap.parse_args()
    import test_telemetry
    test_telemetry.refuse_if_locked()  # (and marks the run: its bridge_load asks for no turn of its own)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ports = [int(v) for v in a.ports.split(",")]
    tmp = pathlib.Path(tempfile.mkdtemp(prefix="zenith-walk-probe-"))
    copy = tmp / "copy.zip"
    shutil.copy2(a.save, copy)
    srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2], save_path=copy)
    results = []
    try:
        srv.start(wait_timeout=300.0)
        srv.rcon("/sc rcon.print(1)", timeout=60)
        for run in range(a.runs):
            for case in [c for c in a.cases.split(",") if c in sched_load.CASES]:
                for c in sched_load.CASES[case][0] + a.extra_rcon:
                    srv.rcon(c, timeout=30)
                folder = out / ("run%d-%s" % (run, case))
                cmd = [sys.executable, str(HERE / "bridge_load.py"), "--port", str(ports[0]), "--rcon-port", str(ports[2]),
                       "--rcon-password", srv.rcon_password, "--players", "1", "--profile", a.profile, "--no-mod-profile",
                       "--seed", str(run + 1), "--warmup", "2", "--step-seconds", str(a.seconds), "--out", str(folder)]
                if a.home:
                    cmd += ["--home=" + a.home]  # (each run from the same place: the character stays where the last one left it)
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                series = []
                t0 = time.time()
                while proc.poll() is None:
                    time.sleep(a.every)
                    try:
                        raw = srv.rcon(PROBE, timeout=20).strip()
                        s = json.loads(raw.splitlines()[-1] if raw else "{}")
                    except (ValueError, OSError):
                        s = {"error": raw[:300] if "raw" in dir() else "rcon"}
                    s["t"] = round(time.time() - t0, 1)
                    series.append(s)
                proc.communicate()
                seen = [s for s in series if s.get("port")]
                bare, worst, since = 0, 0.0, None
                for s in seen:
                    if (s.get("near") or 0) > 0 and not s.get("lanes"):
                        bare += 1
                        since = s["t"] if since is None else since
                        worst = max(worst, s["t"] - since)
                    else:
                        since = None
                res = {"run": run, "case": case, "samples": len(seen), "bare": bare, "longest_bare_s": round(worst, 1), "series": series}
                results.append(res)
                (out / "results.json").write_text(json.dumps(results, indent=1))
                print("run %d %s: %d samples, %d bare (belts near, no lanes), longest %.0f s%s; lanes %s; near %s; sources %s" % (
                    run, case, len(seen), bare, worst, "  <-- BARE" if worst >= a.bare_seconds else "",
                    [s.get("lanes") for s in seen][::2], [s.get("near") for s in seen][::2], [s.get("sources") for s in seen][::4]), flush=True)
                print("      path %s" % [(s.get("x"), s.get("y")) for s in seen][::3], flush=True)
                time.sleep(3)
    finally:
        srv.cleanup()
        shutil.rmtree(tmp, ignore_errors=True)


if __name__ == "__main__":
    main()
