#!/usr/bin/env python3
"""What a join costs with the bridge's schedule on: one stand-in player (tools/bench/bridge_load.py, the idle profile)
joins a scratch server whose map holds the belt truth track's stations D and M (180 sources with the machine chains,
108 without) and, with --drills, more drills beside them (tools/bench/sched_scene.py: two sources a drill), once for
each case:

    A  all off                                   C  sched + sched_mach on, nothing sent
    D  C, the hello saying `ss` and sched_send on (the schedule sent: the `ss` burst)

    python tools/bench/sched_join.py [--drills 0,410] [--cases A,C,D] [--seconds 14] [--out <dir>]

For each it keeps, over the seconds from just before the join: the belt traffic by block (`/f3d-bs bytes`: KB and
parts, the `ss` block among them), the schedule's counters (arms, checks, ss and sv records), the sources the client
ends with, the player's own traffic, and the bridge's time on every tick from `/f3d-profile trace` (the slowest
ticks and what ran in them). Headless counters only; nothing is drawn. Ports 36940-36942, a data folder of its own.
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
sys.path.insert(0, str(HERE))
import belt_truth_track as T  # noqa: E402
import sched_load  # noqa: E402
import sched_scene  # noqa: E402
import scratch_server  # noqa: E402

PORTS = (36940, 36941, 36942)
CASES = {"A": sched_load.CASES["A"], "C": sched_load.CASES["C"], "D": sched_load.CASES["D"]}
TRACE = re.compile(r"f3dtrace (\d+) (\S+) Duration: ([\d.]+) ?ms")


def trace_of(log, offset):
    """{tick: {module: ms}} from the server log's f3dtrace lines after `offset` bytes."""
    per = {}
    with open(log, "rb") as f:
        f.seek(offset)
        for raw in f:
            m = TRACE.search(raw.decode("utf-8", "replace"))
            if m:
                per.setdefault(int(m.group(1)), {})[m.group(2)] = float(m.group(3))
    return per


def join_once(a, srv, ports, out, n_drills, case):
    cmds, ss, _ = CASES[case]
    for c in cmds + ["/f3d-bs bytes off"]:
        srv.rcon(c, timeout=30)
    time.sleep(2)
    log = srv.data_dir / "factorio-current.log"
    offset = log.stat().st_size
    srv.rcon("/f3d-bs bytes on", timeout=30)
    _, c0 = sched_load.counts_of(srv.rcon("/f3d-bs counts", timeout=30))
    srv.rcon("/f3d-profile trace %d" % int((a.seconds + 12) * 60), timeout=30)
    folder = out / ("join-%s-%d-%s" % (a.wire, n_drills, case))
    cmd = [sys.executable, str(HERE / "bridge_load.py"), "--port", str(ports[0]), "--rcon-port", str(ports[2]),
           "--rcon-password", srv.rcon_password, "--players", "1", "--profile", "idle", "--no-mod-profile",
           "--home", "%g,%g" % a.home, "--bfar", str(a.near), "--warmup", "0", "--step-seconds", str(a.seconds),
           "--out", str(folder), "--step-end", "/f3d-bs bytes", "--step-end", "/f3d-bs counts",
           "--step-end", "/f3d-bs sched", "--step-end", sched_load.CLIENTS]
    if ss:
        cmd += ["--hello-extra", '{"ss": 1}']
    if a.wire == "json":
        cmd.append("--json")
    r = subprocess.run(cmd, capture_output=True, text=True)
    summary = folder / "summary.json"
    if r.returncode != 0 or not summary.is_file():
        raise SystemExit("bridge_load failed (join %d %s): %s" % (n_drills, case, (r.stderr or r.stdout)[-800:]))
    srv.rcon("/f3d-profile trace 0", timeout=30)
    step = json.loads(summary.read_text())["steps"][0]
    d = sched_load.digest(step)
    _, c1 = sched_load.counts_of(sched_load.said(step, "rcon_end", "/f3d-bs counts"))
    counts = {k: int(c1.get(k, 0) - c0.get(k, 0)) for k in c1 if c1.get(k, 0) != c0.get(k, 0) and (
        k.startswith("sched") or k.startswith("sm_") or k in ("read", "pc", "actors", "sl", "lm", "loaded"))}
    bc = d["bytes_clients"][0] if d["bytes_clients"] else None
    res = {"drills": n_drills, "case": case, "wire": a.wire, "counts": counts, "sources": d["sources"], "traffic": d["traffic"],
           "sched_report": d["sched_report"]}
    if bc:
        res["bs_seconds"] = bc["seconds"]
        res["bs_kb"] = round(bc["kb_s"] * bc["seconds"], 1)
        res["bs_parts"] = round(bc["parts_s"] * bc["seconds"])
        res["bs_kb_by_block"] = {k: round(v * bc["seconds"], 2) for k, v in bc["blocks_kb_s"].items() if v * bc["seconds"] >= 0.01}
        res["reads"] = round(bc["reads_s"] * bc["seconds"])
        res["reads_by_cause"] = {k: round(v * bc["seconds"]) for k, v in bc["reads_by_cause"].items() if v * bc["seconds"] >= 1}
    per = trace_of(log, offset)
    if per:
        ticks = sorted(per)
        total = [(per[t].get("TOTAL", sum(v for k, v in per[t].items() if "." not in k)), t) for t in ticks]
        worst = sorted(total, reverse=True)[:5]
        ms = sorted(v for v, _ in total)
        res["trace"] = {"ticks": len(ticks), "mean_ms": round(sum(ms) / len(ms), 3), "p99_ms": round(ms[int(len(ms) * 0.99)], 3),
                        "worst": [{"tick": t, "after_first": t - ticks[0], "total_ms": round(v, 3),
                                   "top": dict(sorted(((k, round(x, 3)) for k, x in per[t].items() if k != "TOTAL"),
                                                      key=lambda kv: -kv[1])[:6])} for v, t in worst]}
    return res


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--drills", default="0,410", help="extra drills, a list: one map each (0 = the track alone)")
    ap.add_argument("--cases", default="A,C,D")
    ap.add_argument("--seconds", type=float, default=14.0)
    ap.add_argument("--wire", default="binary", choices=("binary", "json"), help="binary frames (the default) or JSON: `/f3d-bs "
                    "bytes` counts the ss / sv / sb blocks only on the JSON wire (the binary writer adds its sizes up before them)")
    ap.add_argument("--settle", type=float, default=45.0)
    ap.add_argument("--near", type=int, default=72)
    ap.add_argument("--home", type=lambda v: tuple(float(x) for x in v.split(",")), default=None)
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "sched-join"))
    ap.add_argument("--ports", default="%d,%d,%d" % PORTS)
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Cost of a join with the schedule", "sched_join", now=a.now, turn_wait=a.turn_wait)
    if a.home is None:
        d, m = T.STATIONS["D"], T.STATIONS["M"]
        a.home = ((d[0] + m[0]) / 2, (d[1] + m[1]) / 2)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ports = [int(v) for v in a.ports.split(",")]
    srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2])
    results = []
    try:
        srv.start(wait_timeout=180.0)
        srv.rcon("/sc rcon.print(1)", timeout=30)
        srv.rcon("/f3d-profile", timeout=30)
        for n in [int(v) for v in a.drills.split(",") if v != ""]:
            for c in T.build_commands():
                reply = srv.rcon(c, timeout=120)
                if "rror" in reply:
                    raise SystemExit("the track did not build: " + reply[:400])
            if n:
                print(srv.rcon(sched_scene.drills_command(n), timeout=600).strip()[:300], flush=True)
            time.sleep(a.settle)
            if n:
                print("  " + srv.rcon(sched_scene.working_command(), timeout=60).strip()[:200], flush=True)
            for case in [c for c in a.cases.split(",") if c in CASES]:
                res = join_once(a, srv, ports, out, n, case)
                results.append(res)
                (out / "results.json").write_text(json.dumps(results, indent=1))
                tr = res.get("trace") or {}
                w = (tr.get("worst") or [{}])[0]
                print("join, %d extra drills, case %s: sources %s, bs %s KB in %s parts over %s s (by block %s), reads %s; "
                      "counters %s; bridge ms a tick mean %s p99 %s, slowest tick %s ms (%s ticks after the trace's first: %s)" % (
                          n, case, [s.get("sources") for s in res["sources"]], res.get("bs_kb"), res.get("bs_parts"),
                          res.get("bs_seconds"), res.get("bs_kb_by_block"), res.get("reads"),
                          {k: v for k, v in res["counts"].items() if k in ("sched_arms", "sched_checks", "sched_ss", "sched_sv", "sm_arms", "sm_checks")},
                          tr.get("mean_ms"), tr.get("p99_ms"), w.get("total_ms"), w.get("after_first"), w.get("top")), flush=True)
                time.sleep(4)
    finally:
        srv.cleanup()


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
