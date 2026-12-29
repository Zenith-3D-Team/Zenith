#!/usr/bin/env python3
"""Splitters without reads (`/f3d-bs split_quiet`, belt_sim_splitq.lua) under several players: a scratch headless
server with this checkout's bridge, either a field of 144 splitters built for it (tools/belt_live/scenes/splitq.lua,
on the measuring mod's own surface) or a copy of a save (--save, never the save itself; the players stand where it has
most splitters), and tools/bench/bridge_load.py's simulated players (profile `average-nobuild`), once for each case:

    A  split_quiet off, the clients' hello says sq (today's reads)
    Q  split_quiet on, the clients' hello says sq (a stand-in for a client that carries settled sides on by the rule)

    python tools/bench/split_load.py [--save <zip>] [--cases A,Q] [--players 1,4,8] [--step-seconds 60] [--out <dir>]
        [--rcon "<command>"]

Per step: UPS (mean, lowest 5 s), the belt module's ms a tick, lane reads a second by cause and bs KB/s a client
(`/f3d-bs bytes`), the switch's counters (`/f3d-bs counts`: sides settled, windows, crossings seen and found right or
wrong, lanes passed over), the splitter sides settled of all at the step's end, hints a second. A server of its own for
each case. Counters only, headless: nothing is drawn. Ports 36950-36952 (the field) / 36960-36962 (a save)."""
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
sys.path.insert(0, str(ROOT / "tools" / "belt_live"))
sys.path.insert(0, str(HERE))
import scratch_server  # noqa: E402
import sched_load as SL  # noqa: E402
import det  # noqa: E402

CASES = {"A": ("off", "split_quiet off (today)"), "Q": ("on", "split_quiet on, hello sq")}
MOD = "__factorio-3d-bridge__"
KEEP = ("read", "checked", "sx", "sx_sides", "sides_crossed", "sx_hinted", "sx_packed", "sxp_rows", "pc")
# Every client's splitter sides: all, settled, held, with an output priority.
SIDES = (f"/c {MOD} local out = {{}} local function one(st, port) local b = st and st.bs if not b then return end "
         "local all, q, held, op, bk = 0, 0, 0, 0, 0 for u, r in pairs(b.belts or {}) do local t = r[14] if t == 'splitter' or t == 'lane-splitter' then "
         "local n = t == 'splitter' and 2 or 1 all = all + n for i = 1, n do local s = r.sq and r.sq[i] if s then if s.q then q = q + 1 end "
         "if s.h and s.h > game.tick then held = held + 1 end if s.op then op = op + 1 end if s.bk then bk = bk + 1 end end end end end "
         "out[#out + 1] = {port = port, sides = all, settled = q, held = held, outprio = op, backed = bk} end "
         "one(storage.f3d, storage.f3d.client and storage.f3d.client.port or 0) "
         "for port, st in pairs(storage.f3d_extra or {}) do one(st, port) end rcon.print(helpers.table_to_json(out))")
# The 128-tile square of the surface with most splitters (for a save): x, y of its centre.
BUSY = ("/sc local best, bx, by = -1, 0, 0 local s = game.surfaces[1] local cells = {} "
        "for _, e in pairs(s.find_entities_filtered({type = {'splitter', 'lane-splitter'}})) do local k = math.floor(e.position.x / 32) .. ',' .. "
        "math.floor(e.position.y / 32) cells[k] = (cells[k] or 0) + 1 end "
        "for k in pairs(cells) do local cx, cy = k:match('(-?%d+),(-?%d+)') cx, cy = tonumber(cx), tonumber(cy) local n = 0 "
        "for i = -2, 1 do for j = -2, 1 do n = n + (cells[(cx + i) .. ',' .. (cy + j)] or 0) end end "
        "if n > best then best, bx, by = n, cx * 32, cy * 32 end end rcon.print(bx .. ' ' .. by .. ' ' .. best)")


def digest(step):
    srv = step.get("server") or {}
    ups = srv.get("ups") or {}
    out = {"players": step.get("players"), "ups_mean": ups.get("mean"), "ups_low5": ups.get("low5"), "bridge_ms": srv.get("bridge_ms"),
           "modules_ms": dict(srv.get("modules") or {}), "governor": {k: v for k, v in (srv.get("gov") or {}).items() if k != "p_series"}}
    by = SL.said(step, "rcon_end", "/f3d-bs bytes")
    out["bytes_clients"] = [{"kb_s": float(m.group(4)), "blocks_kb_s": SL.pairs(m.group(5)), "reads_s": float(m.group(6)),
                             "reads_by_cause": SL.pairs(m.group(7))} for m in SL.BYTES_CLIENT.finditer(by)]
    t0, c0 = SL.counts_of(SL.said(step, "rcon_begin", "/f3d-bs counts"))
    t1, c1 = SL.counts_of(SL.said(step, "rcon_end", "/f3d-bs counts"))
    out["totals"], out["ticks"] = {}, 0
    if t0 is not None and t1 is not None and t1 > t0:
        out["ticks"] = t1 - t0
        for k in c1:
            if k.startswith("sq_") or k in KEEP:
                out["totals"][k] = c1.get(k, 0) - c0.get(k, 0)
    try:
        out["sides"] = json.loads(SL.said(step, "rcon_end", "/c " + MOD + " local out") or "[]")
    except ValueError:
        out["sides"] = []
    return out


def line(case, st):
    bc = st["bytes_clients"]
    n = max(1, len(bc))
    cause = {}
    for c in bc:
        for k, v in c["reads_by_cause"].items():
            cause[k] = cause.get(k, 0) + v / n
    tot, ticks, pl = st["totals"], max(1, st["ticks"]), max(1, st["players"])
    sides = st["sides"]
    all_s, set_s = sum(s.get("sides", 0) for s in sides), sum(s.get("settled", 0) for s in sides)
    return {"case": case, "players": st["players"], "ups": "%s / %s" % (st["ups_mean"], st["ups_low5"]), "bridge_ms": st["bridge_ms"],
            "belt_items_ms": round(st["modules_ms"].get("belt_items") or 0, 2), "splitq_ms": round(st["modules_ms"].get("bs.splitq") or 0, 3),
            "reads_s": round(sum(c["reads_s"] for c in bc) / n, 1), "reads_split_s": round(cause.get("split", 0), 1),
            "reads_watched_s": round(cause.get("rw_watched", 0) + cause.get("ru_watched", 0), 1),
            "bs_kb_s": round(sum(c["kb_s"] for c in bc) / n, 2),
            "sx_kb_s": round(sum(c["blocks_kb_s"].get("sx", 0) for c in bc) / n, 2),
            "hints_s": round(tot.get("sx", 0) * 60 / ticks / pl, 1),
            "sides_crossed_s": round(tot.get("sides_crossed", 0) * 60 / ticks / pl, 1),
            "settled": "%d of %d" % (set_s, all_s), "settled_share": round(set_s / all_s, 3) if all_s else None,
            "held": sum(s.get("held", 0) for s in sides), "outprio": sum(s.get("outprio", 0) for s in sides), "backed": sum(s.get("backed", 0) for s in sides),
            "windows": tot.get("sq_windows", 0), "v_ok": tot.get("sq_v_ok", 0), "v_idle": tot.get("sq_v_idle", 0), "v_miss": tot.get("sq_v_miss", 0),
            "crossings_seen": tot.get("sq_crossings", 0), "window_reads_s": round(tot.get("sq_reads", 0) * 60 / ticks / pl, 1),
            "lanes_skipped_s": round(tot.get("sq_lanes_skipped", 0) * 60 / ticks / pl, 1), "pressure_skips": tot.get("sq_skip_pressure", 0),
            "governor_p": (st.get("governor") or {}).get("p_median")}


def run_players(a, rcon, udp, rcon_port, password, folder, home):
    cmd = [sys.executable, str(HERE / "bridge_load.py"), "--port", str(udp), "--rcon-port", str(rcon_port),
           "--rcon-password", password, "--players", a.players, "--profile", a.profile,
           "--spread", str(a.spread), "--roam", str(a.roam), "--bfar", str(a.near), "--home=%g,%g" % home,
           "--report-ups", "--step-seconds", str(a.step_seconds), "--warmup", str(a.warmup), "--out", str(folder),
           "--hello-extra", '{"sq": 1}',
           "--step-begin", "/f3d-bs bytes off", "--step-begin", "/f3d-bs bytes on", "--step-begin", "/f3d-bs counts",
           "--step-end", "/f3d-bs bytes", "--step-end", "/f3d-bs counts", "--step-end", SIDES]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if folder.is_dir():
        (folder / "stdout.txt").write_text(r.stdout + "\n" + r.stderr[-4000:])
    summary = folder / "summary.json"
    if r.returncode != 0 or not summary.is_file():
        raise SystemExit("bridge_load failed: %s" % (r.stderr or r.stdout)[-800:])
    return [digest(st) for st in json.loads(summary.read_text())["steps"]]


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--save", help="a save to copy and run (default: the field of splitters)")
    ap.add_argument("--cases", default="A,Q")
    ap.add_argument("--players", default="1,4,8")
    ap.add_argument("--step-seconds", type=float, default=60.0)
    ap.add_argument("--warmup", type=float, default=20.0)
    ap.add_argument("--settle", type=float, default=30.0)
    ap.add_argument("--home", type=lambda v: tuple(float(x) for x in v.split(",")), default=None)
    ap.add_argument("--spread", type=float, default=8.0)
    ap.add_argument("--roam", type=float, default=16.0)
    ap.add_argument("--near", type=int, default=64)
    ap.add_argument("--profile", default="average-nobuild")
    ap.add_argument("--rcon", action="append", default=[], help="an RCON command before each case (repeatable)")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "split-load"))
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Splitters under several players", "split_load", now=a.now, turn_wait=a.turn_wait)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    cases = [c for c in a.cases.split(",") if c in CASES]
    rows, results = [], {}
    for case in cases:
        sw = CASES[case][0]
        pre = ["/f3d-bs split_quiet " + sw, "/f3d-bs bytes off"] + a.rcon
        t0 = time.time()
        if a.save:
            copy = out / ("save-copy-%s.zip" % case)
            shutil.copy2(a.save, copy)
            ports = (36960, 36961, 36962)
            srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2], save_path=copy)
            try:
                srv.start(wait_timeout=600.0)
                srv.rcon("/sc rcon.print(1)", timeout=60)
                print("  ", srv.all_ground(), flush=True)  # ground nobody explored is sent too, as before the switch: figures stay comparable
                home = a.home
                if home is None:
                    x, y, n = srv.rcon(BUSY, timeout=120).split()[-3:]
                    home = (float(x), float(y))
                    print("   most splitters round (%s, %s): %s in 128 x 128 tiles" % (x, y, n), flush=True)
                for c in pre:
                    print("  ", c, "->", srv.rcon(c, timeout=30).strip()[:100], flush=True)
                time.sleep(a.settle)
                steps = run_players(a, srv.rcon, ports[0], ports[2], srv.rcon_password, out / case, home)
            finally:
                srv.cleanup()
                copy.unlink(missing_ok=True)
        else:
            det.GAME_PORT, det.RCON_PORT, det.BRIDGE_UDP = 36951, 36952, 36950
            det.BASE = ROOT / "art-src" / "split-quiet" / "det"
            det.DATA = det.BASE / "data"
            det.STATE = det.BASE / "server.json"
            s = det.Server()
            try:
                s.start(fresh=True)
                s.lua("game.speed = 1")
                s.lua("surface(true)")
                s.lua(det.HELPERS)
                s.lua("P = {}")
                info = json.loads(s.lua((ROOT / "tools" / "belt_live" / "scenes" / "splitq.lua").read_text(encoding="utf-8")))
                s.cmd('/sc %s settings.global["f3d-surface"] = {value = "det"}' % MOD)
                home = a.home or tuple(info["centre"])
                print("   the field: %d splitters, players round (%g, %g)" % (info["splitters"], home[0], home[1]), flush=True)
                for c in pre:
                    print("  ", c, "->", s.cmd(c).strip()[:100], flush=True)
                time.sleep(a.settle)
                steps = run_players(a, s.cmd, det.BRIDGE_UDP, det.RCON_PORT, s.state["password"], out / case, home)
            finally:
                s.stop()
        results[case] = steps
        for st in steps:
            row = line(case, st)
            rows.append(row)
            print(json.dumps(row), flush=True)
        print("   case %s done (%.0f s)" % (case, time.time() - t0), flush=True)
        (out / "results.json").write_text(json.dumps({"rows": rows, "results": results}, indent=1))
    heads = ["case", "players", "ups", "belt_items_ms", "reads_s", "reads_split_s", "reads_watched_s", "bs_kb_s", "sx_kb_s", "hints_s",
             "sides_crossed_s", "settled", "windows", "v_ok", "v_idle", "v_miss", "crossings_seen", "window_reads_s", "pressure_skips", "governor_p"]
    md = ["# split_load: " + ", ".join("%s = %s" % (c, CASES[c][1]) for c in cases), "", "| " + " | ".join(heads) + " |", "|" + "---|" * len(heads)]
    for r in rows:
        md.append("| " + " | ".join(str(r.get(h)) for h in heads) + " |")
    (out / "results.md").write_text("\n".join(md) + "\n")
    print("\n".join(md))


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
