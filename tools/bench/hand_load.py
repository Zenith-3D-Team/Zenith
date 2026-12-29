#!/usr/bin/env python3
"""Inserters by the hand (`/f3d-bs hand_puts`, belt_sim_hand.lua) under several players: a scratch headless server
with this checkout's bridge, either the belt truth track (tools/belt_truth_track.py, the players round station M, the
machine line) or a copy of a save (--save, never the save itself), and tools/bench/bridge_load.py's simulated players
(profile `average-nobuild`), once for each case:

    A  hand_puts off, the clients' hello says hp (today's reads)
    H  hand_puts on, the clients' hello says hp (a stand-in for a client that goes by the hand)
    P  hand_puts on, a plain hello (must be as A)

    python tools/bench/hand_load.py [--save <zip>] [--cases A,H] [--players 1,4,8] [--step-seconds 60] [--out <dir>]
        [--verify <ticks>] [--rcon "<command>"]

Per step: UPS (mean, lowest 5 s), the bridge's ms a tick (and belt_items'), lane reads a second by cause and bs KB/s a
client (`/f3d-bs bytes`), the hand's counters a tick (`/f3d-bs counts`: swings, takes, reads left out, reads made,
forecasts judged right / near / wrong, blocked, late), the `hsw` bytes a swing. A server of its own for each case (a save
starts from the same copy each time). Counters only, headless: nothing is drawn. Ports 36940-36942 on 127.0.0.1.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import shutil
import subprocess
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
sys.path.insert(0, str(ROOT / "tools"))
sys.path.insert(0, str(HERE))
import belt_truth_track as T  # noqa: E402
import scratch_server  # noqa: E402
import sched_load as SL  # noqa: E402

PORTS = (36940, 36941, 36942)
CASES = {
    "A": ("off", True, "hand_puts off (today)"),
    "H": ("on", True, "hand_puts on, hello hp"),
    "P": ("on", False, "hand_puts on, plain hello"),
}
KEEP = ("read", "checked", "actors", "acted", "ins_puts", "ins_takes", "ins_reads", "ins_belts", "ins_checks", "ins_told")


def digest(step):
    srv = step.get("server") or {}
    ups = srv.get("ups") or {}
    out = {"players": step.get("players"), "joined": step.get("joined"), "ups_mean": ups.get("mean"), "ups_low5": ups.get("low5"),
           "ups_median": ups.get("median"), "bridge_ms": srv.get("bridge_ms"), "modules_ms": dict(srv.get("modules") or {}),
           "governor": {k: v for k, v in (srv.get("gov") or {}).items() if k != "p_series"}}
    by = SL.said(step, "rcon_end", "/f3d-bs bytes")
    out["bytes_clients"] = [{"port": m.group(1), "kb_s": float(m.group(4)), "blocks_kb_s": SL.pairs(m.group(5)),
                             "reads_s": float(m.group(6)), "reads_by_cause": SL.pairs(m.group(7))}
                            for m in SL.BYTES_CLIENT.finditer(by)]
    t0, c0 = SL.counts_of(SL.said(step, "rcon_begin", "/f3d-bs counts"))
    t1, c1 = SL.counts_of(SL.said(step, "rcon_end", "/f3d-bs counts"))
    out["per_tick"], out["totals"] = {}, {}
    if t0 is not None and t1 is not None and t1 > t0:
        out["ticks"] = t1 - t0
        for k in c1:
            if k.startswith("hand_") or k in KEEP:
                d = c1.get(k, 0) - c0.get(k, 0)
                out["totals"][k] = d
                out["per_tick"][k] = round(d / (t1 - t0), 4)
    return out


def run_case(a, srv, ports, out, case):
    sw, hp, _ = CASES[case]
    for c in ["/f3d-bs hand_puts " + sw, "/f3d-bs bytes off"] + (["/f3d-bs hand_verify %d" % a.verify] if a.verify is not None else []) + a.rcon:
        print("  ", c, "->", srv.rcon(c, timeout=30).strip()[:160], flush=True)
    folder = out / case
    cmd = [sys.executable, str(HERE / "bridge_load.py"), "--port", str(ports[0]), "--rcon-port", str(ports[2]),
           "--rcon-password", srv.rcon_password, "--players", a.players, "--profile", a.profile,
           "--spread", str(a.spread), "--roam", str(a.roam), "--bfar", str(a.near),
           "--report-ups", "--step-seconds", str(a.step_seconds), "--warmup", str(a.warmup), "--out", str(folder),
           "--step-begin", "/f3d-bs bytes off", "--step-begin", "/f3d-bs bytes on", "--step-begin", "/f3d-bs counts",
           "--step-end", "/f3d-bs bytes", "--step-end", "/f3d-bs counts"]
    if a.home:
        cmd += ["--home=%g,%g" % a.home]
    if a.json:
        cmd.append("--json")
    if hp:
        cmd += ["--hello-extra", '{"hp": 1}']
    r = subprocess.run(cmd, capture_output=True, text=True)
    if folder.is_dir():
        (folder / "stdout.txt").write_text(r.stdout + "\n" + r.stderr[-4000:])
    summary = folder / "summary.json"
    if r.returncode != 0 or not summary.is_file():
        raise SystemExit("bridge_load failed (%s): %s" % (case, (r.stderr or r.stdout)[-800:]))
    return {"steps": [digest(st) for st in json.loads(summary.read_text())["steps"]]}


def line(case, st):
    bc = st["bytes_clients"]
    n = max(1, len(bc))
    cause = {}
    for c in bc:
        for k, v in c["reads_by_cause"].items():
            cause[k] = cause.get(k, 0) + v / n
    pt, tot = st["per_tick"], st["totals"]
    sw = tot.get("hand_swings", 0) + tot.get("hand_takes", 0)
    judged = tot.get("hand_v_right", 0) + tot.get("hand_v_near", 0) + tot.get("hand_v_wrong", 0)
    return {"case": case, "players": st["players"], "ups": "%s / %s" % (st["ups_mean"], st["ups_low5"]), "bridge_ms": st["bridge_ms"],
            "belt_items_ms": st["modules_ms"].get("belt_items"), "reads_s": round(sum(c["reads_s"] for c in bc) / n, 1),
            "reads_ins_s": round(cause.get("rw_ins", 0) + cause.get("ru_ins", 0), 1),
            "reads_tail_s": round(cause.get("rw_tail", 0) + cause.get("ru_tail", 0), 1),
            "bs_kb_s": round(sum(c["kb_s"] for c in bc) / n, 2),
            "hsw_kb_s": round(pt.get("hand_bytes", 0) * 60 / 1024 / max(1, st["players"]), 2),
            "swings_s": round((pt.get("hand_swings", 0) + pt.get("hand_takes", 0)) * 60 / max(1, st["players"]), 1),
            "bytes_a_record": round(tot.get("hand_bytes", 0) / max(1, tot.get("hand_records", 0)), 1),
            "left_out_s": round((pt.get("hand_skip_put", 0) + pt.get("hand_skip_take", 0)) * 60 / max(1, st["players"]), 1),
            "pressure_skips": tot.get("hand_skip_pressure", 0),
            "judged": "%d right, %d near, %d wrong, %d unseen" % (tot.get("hand_v_right", 0), tot.get("hand_v_near", 0),
                                                                  tot.get("hand_v_wrong", 0), tot.get("hand_v_unseen", 0)),
            "right_share": round(tot.get("hand_v_right", 0) / judged, 4) if judged else None,
            "on_time": tot.get("hand_on_time", 0), "blocked": tot.get("hand_blocked", 0), "late": tot.get("hand_late", 0),
            "early": tot.get("hand_early", 0), "missed": tot.get("hand_missed", 0), "unknown": tot.get("hand_put_unknown", 0),
            "governor_p": (st.get("governor") or {}).get("p_median"), "records": sw}


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--save", help="a save to copy and run (default: a fresh map with the belt truth track)")
    ap.add_argument("--cases", default="A,H")
    ap.add_argument("--players", default="1,4,8")
    ap.add_argument("--step-seconds", type=float, default=60.0)
    ap.add_argument("--warmup", type=float, default=20.0)
    ap.add_argument("--settle", type=float, default=45.0, help="seconds after the track is built (or the save is up) before the run")
    ap.add_argument("--home", type=lambda v: tuple(float(x) for x in v.split(",")), default=None,
                    help="X,Y the players stand round (default: station M on the track, the save's first character)")
    ap.add_argument("--spread", type=float, default=8.0)
    ap.add_argument("--roam", type=float, default=24.0)
    ap.add_argument("--near", type=int, default=64, help="the simulated square's half side (bfar n)")
    ap.add_argument("--profile", default="average-nobuild")
    ap.add_argument("--json", action="store_true", help="JSON text instead of binary frames")
    ap.add_argument("--verify", type=int, default=None, help="/f3d-bs hand_verify <ticks> for every case")
    ap.add_argument("--rcon", action="append", default=[], help="an RCON command before each case (repeatable)")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "hand-load"))
    ap.add_argument("--ports", default="%d,%d,%d" % PORTS)
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Inserter hands under several players", "hand_load", now=a.now, turn_wait=a.turn_wait)
    if a.home is None and not a.save:
        a.home = T.STATIONS["M"]
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    ports = [int(v) for v in a.ports.split(",")]
    cases = [c for c in a.cases.split(",") if c in CASES]
    results, rows = {}, []
    for case in cases:
        copy = None
        if a.save:
            copy = out / ("save-copy-%s.zip" % case)
            shutil.copy2(a.save, copy)
        srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2], save_path=copy)
        try:
            srv.start(wait_timeout=600.0 if a.save else 180.0)
            srv.rcon("/sc rcon.print(1)", timeout=60)
            print("  ", srv.all_ground(), flush=True)  # ground nobody explored is sent too, as before the switch: figures stay comparable
            if not a.save:
                for c in T.build_commands():
                    reply = srv.rcon(c, timeout=120)
                    if "rror" in reply:
                        raise SystemExit("the track did not build: " + reply[:400])
            time.sleep(a.settle)
            t0 = time.time()
            res = run_case(a, srv, ports, out, case)
            results[case] = res
            for st in res["steps"]:
                row = line(case, st)
                rows.append(row)
                print(json.dumps(row), flush=True)
            print("   case %s done (%.0f s)" % (case, time.time() - t0), flush=True)
        finally:
            srv.cleanup()
            if copy:
                copy.unlink(missing_ok=True)
        (out / "results.json").write_text(json.dumps({"args": {k: (list(v) if isinstance(v, tuple) else v) for k, v in vars(a).items()},
                                                      "rows": rows, "results": results}, indent=1))
    heads = ["case", "players", "ups", "bridge_ms", "belt_items_ms", "reads_s", "reads_ins_s", "reads_tail_s", "bs_kb_s", "hsw_kb_s",
             "swings_s", "left_out_s", "bytes_a_record", "judged", "blocked", "late", "early", "missed", "pressure_skips", "governor_p"]
    md = ["# hand_load: " + ", ".join("%s = %s" % (c, CASES[c][2]) for c in cases), "",
          "| " + " | ".join(heads) + " |", "|" + "---|" * len(heads)]
    for r in rows:
        md.append("| " + " | ".join(str(r.get(h)) for h in heads) + " |")
    (out / "results.md").write_text("\n".join(md) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
