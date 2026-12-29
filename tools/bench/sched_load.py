#!/usr/bin/env python3
"""The bridge's schedule (`/f3d-bs sched`, `sched_mach`, `sched_send`) under several players: a scratch headless
server with this checkout's bridge builds the belt truth track (tools/belt_truth_track.py; station D the drill line,
M the machine line), and tools/bench/bridge_load.py's simulated players join round the two stations, every one
with both in its simulated square, once for each case and wire (the track built anew before each, the players of
the `average-nobuild` profile: the average one's building would take the track's belts apart):

    A  all off (today)            B  sched on            C  sched + sched_mach on
    D  C, the clients saying hello `ss` and sched_send on (the schedule sent to each client)
    E  v2 sp+ef+cr + cert_reads on

    python tools/bench/sched_load.py [--cases A,B,C,D,E] [--wires json,binary] [--players 1,2,4,8]
        [--step-seconds 60] [--warmup 20] [--out <dir>] [--extra-drills N]

Per step it keeps what bridge_load.py measures (UPS median, mean and lowest 5 s, the bridge's ms a tick by module,
each client's messages waiting and rate level, the governor's line, losses, the knee) and adds the bridge's own
counters over the step: `/f3d-bs bytes` (bs KB/s by block and lane reads a second by cause, per client), `/f3d-bs
counts` at both ends (the schedule's checks, hits and misses a tick, all clients together), and every client's
sources. --extra-drills N builds N more drills on belts beside the track first (a bigger schedule).

Counters only, headless: nothing is drawn, so this says nothing about what a player sees. Ports 36930-36932 on
127.0.0.1 (--ports), a data folder of its own, never a save of the owner's. Results: <out>/results.json and
results.md, each run's own folder beside them.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import re
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_track as T  # noqa: E402
import scratch_server  # noqa: E402

PORTS = (36930, 36931, 36932)
CASES = {
    "A": (["/f3d-bs sched off", "/f3d-bs sched_send off", "/f3d-bs sched_mach off", "/f3d-bs cert_reads off"], None, "all off (today)"),
    "B": (["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach off", "/f3d-bs cert_reads off"], None, "sched on"),
    "C": (["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach on", "/f3d-bs cert_reads off"], None, "sched + sched_mach on"),
    "D": (["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs cert_reads off"], '{"ss": 1}', "C + hello ss, sched_send on"),
    "E": (["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs cert_reads on"], '{"sp":1,"ef":1,"cr":1}', "v2 sp+ef+cr + cert_reads on"),
}
MOD = "__factorio-3d-bridge__"
# Every client's belt state: its port, lanes, sources by kind and state, sources due this tick or later.
CLIENTS = (f"/c {MOD} local out = {{}} local function one(st, port) local b = st and st.bs if not b then return end "
           "local n, run, mach, lanes = 0, 0, 0, 0 for _, e in pairs(b.src or {}) do n = n + 1 if e.s == 0 then run = run + 1 end "
           "if e.k == 4 or e.k == 5 then mach = mach + 1 end end for _ in pairs(b.lanes or {}) do lanes = lanes + 1 end "
           "out[#out + 1] = {port = port, sources = n, running = run, machine = mach, lanes = lanes} end "
           "one(storage.f3d, storage.f3d.client and storage.f3d.client.port or 0) "
           "for port, st in pairs(storage.f3d_extra or {}) do one(st, port) end rcon.print(helpers.table_to_json(out))")
BYTES_CLIENT = re.compile(r"bs bytes client (\S+) over ([\d.]+) s: parts/s=([\d.]+) KB/s=([\d.]+) \(([^)]*)\); reads/s=([\d.]+) \(([^)]*)\)")
BYTES_ALL = re.compile(r"bs bytes all clients over ([\d.]+) s, a second: (.*?)(?: \(off\))?$", re.M)
COUNTS = re.compile(r"bs counts (\d+): (.*)")


def pairs(text):
    out = {}
    for part in text.split():
        k, _, v = part.partition("=")
        try:
            out[k] = float(v)
        except ValueError:
            pass
    return out


def said(step, which, start):
    for cmd, reply in step.get(which, []):
        if cmd.startswith(start):
            return reply
    return ""


def counts_of(reply):
    m = COUNTS.search(reply)
    if not m:
        return None, {}
    return int(m.group(1)), {k: v for k, v in pairs(m.group(2)).items()}


def digest(step):
    """One bridge_load step as the numbers this test is about."""
    srv = step.get("server") or {}
    ups = srv.get("ups") or {}
    out = {"players": step.get("players"), "joined": step.get("joined"), "ups_median": ups.get("median"), "ups_mean": ups.get("mean"),
           "ups_low5": ups.get("low5"), "ups_min": ups.get("min"), "bridge_ms": srv.get("bridge_ms"),
           "modules_ms": {k: v for k, v in (srv.get("modules") or {}).items()},
           "governor": {k: v for k, v in (srv.get("gov") or {}).items() if k != "p_series"},
           "clients": srv.get("clients"), "loss": step.get("datagrams"), "reliable": step.get("reliable"),
           "refused": step.get("refused"), "starved": step.get("starved"),
           "traffic": (step.get("traffic") or {}).get("per_player"),
           "latency": {k: {"p50": v.get("p50"), "p99": v.get("p99")} for k, v in (step.get("latency") or {}).items()}}
    by = said(step, "rcon_end", "/f3d-bs bytes")
    out["bytes_clients"] = [{"port": m.group(1), "seconds": float(m.group(2)), "parts_s": float(m.group(3)), "kb_s": float(m.group(4)),
                             "blocks_kb_s": pairs(m.group(5)), "reads_s": float(m.group(6)), "reads_by_cause": pairs(m.group(7))}
                            for m in BYTES_CLIENT.finditer(by)]
    m = BYTES_ALL.search(by)
    out["bytes_all_s"] = pairs(m.group(2)) if m else {}
    t0, c0 = counts_of(said(step, "rcon_begin", "/f3d-bs counts"))
    t1, c1 = counts_of(said(step, "rcon_end", "/f3d-bs counts"))
    if t0 is not None and t1 is not None and t1 > t0:
        out["ticks"] = t1 - t0
        out["per_tick"] = {k: round((c1.get(k, 0) - c0.get(k, 0)) / (t1 - t0), 4) for k in c1
                           if c1.get(k, 0) != c0.get(k, 0) and (
                               k.startswith("sched") or k.startswith("sm_") or k.startswith("cert_") or k in (
                                   "checks", "reads", "lanes_read", "sl", "pc", "polls", "actor_polls", "watched", "events"))}
    try:
        out["sources"] = json.loads(said(step, "rcon_end", "/c " + MOD + " local out") or "[]")
    except ValueError:
        out["sources"] = []
    out["sched_report"] = said(step, "rcon_end", "/f3d-bs sched")[:1500]
    out["cert_report"] = said(step, "rcon_end", "/f3d-bs cert")[:1500]
    return out


def run_case(a, srv, ports, out, wire, case):
    cmds, hello_extra, _ = CASES[case]
    for c in cmds + ["/f3d-bs bytes off"]:
        srv.rcon(c, timeout=30)
    folder = out / ("%s-%s" % (wire, case))
    cmd = [sys.executable, str(HERE / "bridge_load.py"), "--port", str(ports[0]), "--rcon-port", str(ports[2]),
           "--rcon-password", srv.rcon_password, "--players", a.players, "--profile", a.profile,
           "--home", "%g,%g" % a.home, "--spread", str(a.spread), "--roam", str(a.roam), "--bfar", str(a.near),
           "--report-ups", "--step-seconds", str(a.step_seconds), "--warmup", str(a.warmup), "--out", str(folder),
           "--step-begin", "/f3d-bs bytes off", "--step-begin", "/f3d-bs bytes on", "--step-begin", "/f3d-bs counts",
           "--step-end", "/f3d-bs bytes", "--step-end", "/f3d-bs counts", "--step-end", "/f3d-bs sched",
           "--step-end", "/f3d-bs cert", "--step-end", CLIENTS]
    if wire == "json":
        cmd.append("--json")
    if hello_extra:
        cmd += ["--hello-extra", hello_extra]
    r = subprocess.run(cmd, capture_output=True, text=True)
    (folder / "stdout.txt").write_text(r.stdout + "\n" + r.stderr[-4000:]) if folder.is_dir() else None
    summary = folder / "summary.json"
    if r.returncode != 0 or not summary.is_file():
        raise SystemExit("bridge_load failed (%s %s): %s" % (wire, case, (r.stderr or r.stdout)[-800:]))
    s = json.loads(summary.read_text())
    return {"knee": s.get("knee"), "steps": [digest(st) for st in s["steps"]],
            "status": srv.rcon(T.sc(T.STATUS_C_LUA), timeout=30).strip()}


def table(results, wire, cases):
    lines = ["| Case | Players | UPS mean / lowest 5 s | Bridge ms a tick | belt_items / bs.watch / transport ms | Lane reads /s a client | bs KB/s a client | Schedule checks a tick | Governor pressure median / max | Rate level max | Waiting max | Lost |",
             "|---|---|---|---|---|---|---|---|---|---|---|---|"]
    for case in cases:
        res = results.get("%s-%s" % (wire, case))
        if not res:
            continue
        for st in res["steps"]:
            mods = st["modules_ms"]
            bc = st["bytes_clients"]
            n = max(1, len(bc))
            gov = st.get("governor") or {}
            cl = st.get("clients") or {}
            wait = max([c.get("waiting_max", 0) for c in cl.values()] or [0])
            pt = st.get("per_tick") or {}
            invalid = st["players"] == 1 and (st["ups_low5"] or 0) < 59
            lines.append("| %s | %s | %s / %s%s | %s | %s / %s / %s | %.1f | %.2f | %s + %s | %s / %s | %s | %s | %s |" % (
                case, st["players"], st["ups_mean"], st["ups_low5"], " INVALID" if invalid else "", st["bridge_ms"],
                mods.get("belt_items", "-"), mods.get("bs.watch", "-"), mods.get("transport", "-"),
                sum(c["reads_s"] for c in bc) / n, sum(c["kb_s"] for c in bc) / n,
                pt.get("sched_checks", 0), pt.get("sm_checks", 0),
                gov.get("p_median", "-"), gov.get("p_max", "-"),
                max([c.get("rate_max", 0) for c in cl.values()] or [0]), wait, (st.get("loss") or {}).get("lost", "-")))
    return "\n".join(lines)


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--cases", default="A,B,C,D")
    ap.add_argument("--wires", default="json,binary")
    ap.add_argument("--players", default="1,2,4,8")
    ap.add_argument("--step-seconds", type=float, default=60.0)
    ap.add_argument("--warmup", type=float, default=20.0)
    ap.add_argument("--settle", type=float, default=45.0, help="seconds after the track is built before the first run")
    ap.add_argument("--home", type=lambda v: tuple(float(x) for x in v.split(",")), default=None,
                    help="X,Y the players stand round (default: between stations D and M)")
    ap.add_argument("--spread", type=float, default=8.0)
    ap.add_argument("--roam", type=float, default=24.0, help="how far a player strays from its start (tiles)")
    ap.add_argument("--near", type=int, default=64, help="the simulated square's half side (bfar n)")
    ap.add_argument("--extra-drills", type=int, default=0)
    ap.add_argument("--profile", default="average-nobuild", help="the players' profile (default average-nobuild: average.json "
                    "without building, which would take the track's belts apart)")
    ap.add_argument("--no-rebuild", action="store_true", help="don't build the track anew before each case")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "sched-load"))
    ap.add_argument("--ports", default="%d,%d,%d" % PORTS)
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Schedule under several players", "sched_load", now=a.now, turn_wait=a.turn_wait)
    if a.home is None:
        d, m = T.STATIONS["D"], T.STATIONS["M"]
        a.home = ((d[0] + m[0]) / 2, (d[1] + m[1]) / 2)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ports = [int(v) for v in a.ports.split(",")]
    cases = [c for c in a.cases.split(",") if c in CASES]
    wires = [w for w in a.wires.split(",") if w in ("json", "binary")]
    srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2])
    results = {}
    try:
        srv.start(wait_timeout=180.0)
        srv.rcon("/sc rcon.print(1)", timeout=30)
        print("  ", srv.all_ground(), flush=True)  # ground nobody explored is sent too, as before the switch: figures stay comparable

        def build():
            for c in T.build_commands():
                reply = srv.rcon(c, timeout=120)
                if "rror" in reply:
                    raise SystemExit("the track did not build: " + reply[:400])
            if a.extra_drills:
                import sched_scene
                print(srv.rcon(sched_scene.drills_command(a.extra_drills), timeout=300).strip()[:300], flush=True)
            time.sleep(a.settle)

        first = True
        for wire in wires:
            for case in cases:
                if first or not a.no_rebuild:
                    build()  # (every case starts from the same track, its belts as full as the settle time fills them)
                first = False
                t0 = time.time()
                res = run_case(a, srv, ports, out, wire, case)
                results["%s-%s" % (wire, case)] = res
                (out / "results.json").write_text(json.dumps({"args": vars(a) | {"home": list(a.home)}, "results": results}, indent=1))
                for st in res["steps"]:
                    pt = st.get("per_tick") or {}
                    bc = st["bytes_clients"]
                    n = max(1, len(bc))
                    print("%s %s, %s players: UPS mean %s lowest 5 s %s, bridge %s ms, reads/s a client %.1f, bs KB/s a client %.2f, "
                          "sched checks a tick %s + %s, sources %s" % (
                              wire, case, st["players"], st["ups_mean"], st["ups_low5"], st["bridge_ms"],
                              sum(c["reads_s"] for c in bc) / n, sum(c["kb_s"] for c in bc) / n,
                              pt.get("sched_checks", 0), pt.get("sm_checks", 0), [s.get("sources") for s in st["sources"]]), flush=True)
                print("   %s (%.0f s)" % (res["status"][:200], time.time() - t0), flush=True)
                time.sleep(5)
        md = ["# sched_load: %s" % ", ".join("%s = %s" % (c, CASES[c][2]) for c in cases), ""]
        for wire in wires:
            md += ["## %s" % wire, "", table(results, wire, cases), ""]
        (out / "results.md").write_text("\n".join(md))
    finally:
        srv.cleanup()


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
