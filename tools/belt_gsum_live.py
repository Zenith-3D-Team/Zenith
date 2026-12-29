#!/usr/bin/env python3
"""The lane groups' summaries (`/f3d-bs grp_sum`, belt-predict P6) against none, on real Factorio, headless: a scratch
server with the worktree's bridge builds the belt truth track (tools/belt_truth_track.py, every region), a stand-in
client (tools/belt_bench.py, hello `bs` + `lg` + `gs`) stands in the middle of it, and the same run is measured with
the groups off, the groups on, the summaries on, then with the drills' schedule and the summaries at its puts.

    python tools/belt_gsum_live.py [--seconds 40] [--warmup 20] [--at 0.5,36.5] [--out <dir>] [--order off,grp,sum]
    python tools/belt_gsum_live.py --client [--stations A,L,S,U,D,M] [--station-s 25] [--bridge sum|sched_sum]

--client: instead of the stand-in, the worktree's client, headless and muted (logic only: nothing drawn is looked at),
with --belt-verify-summary --belt-verify-summary-log=detail, the character taken to each station in turn; the game's
UPS is measured over each station (game ticks over wall time) and a station under 59 UPS is marked invalid; the
client's compares by region (tools/belt_gsum_regions.py) over the valid stations' lines.

Counters only (the bridge's ms a tick by module, the game's UPS, the KB/s by message, `/f3d-bs bytes`' gs block and
gs/s by cause, `/f3d-bs groups`' counts): nothing is drawn and the stand-in simulates nothing, so this says nothing
about whether the client's simulation agrees (that is the client's --belt-verify-summary-log, in tools/belt_truth.py).
Ports 37620-37622 on 127.0.0.1, a data folder of its own, never a save of the owner's; the shared window lock
(art-src/alt/runs/window.lock) is held while the server runs.
"""
from __future__ import annotations

import argparse
import json
import os
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_track as T  # noqa: E402
import scratch_server  # noqa: E402
from belt_truth_run import WindowLock  # noqa: E402

PORTS = (37620, 37621, 37622)
PHASES = {
    "off": ["/f3d-bs grp off", "/f3d-bs grp_sum off", "/f3d-bs sched off", "/f3d-bs grp_sum_sched off"],
    "grp": ["/f3d-bs grp on", "/f3d-bs grp_sum off", "/f3d-bs sched off", "/f3d-bs grp_sum_sched off"],
    "sum": ["/f3d-bs grp on", "/f3d-bs grp_sum on", "/f3d-bs sched off", "/f3d-bs grp_sum_sched off"],
    "sched": ["/f3d-bs grp on", "/f3d-bs grp_sum on", "/f3d-bs sched on", "/f3d-bs grp_sum_sched off"],
    "sched_sum": ["/f3d-bs grp on", "/f3d-bs grp_sum on", "/f3d-bs sched on", "/f3d-bs grp_sum_sched on"],
}
# (belt-predict P7) The light summary at most every N ticks a group (grp_sum_min): sum<N>, e.g. sum60; and the group
# reads answered (grp_read) for a client that asks (--client with --belt-verify-atomic).
for _n in (15, 30, 60, 120, 240):
    PHASES["sum%d" % _n] = PHASES["sum"] + ["/f3d-bs grp_sum_min %d" % _n]
for _k in list(PHASES):
    if not _k[3:].isdigit():
        PHASES[_k] = PHASES[_k] + ["/f3d-bs grp_sum_min 0"]
    PHASES[_k] = PHASES[_k] + ["/f3d-bs grp_read on"]


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seconds", type=float, default=40.0)
    ap.add_argument("--warmup", type=float, default=20.0)
    ap.add_argument("--at", default="0.5,36.5", help="where the stand-in stands (the middle of the track: every region within 64)")
    ap.add_argument("--near", type=int, default=64)
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "belt-gsum-live"))
    ap.add_argument("--order", default="off,grp,sum,sched,sched_sum")
    ap.add_argument("--client", action="store_true", help="a headless client compares the summaries at each station")
    ap.add_argument("--stations", default="A,L,S,U,D,M")
    ap.add_argument("--station-s", type=float, default=25.0)
    ap.add_argument("--bridge", default="sum", help="--client: the bridge's phase (sum, sched_sum)")
    ap.add_argument("--godot", default="")
    ap.add_argument("--client-flags", default="--belt-verify-summary --belt-verify-summary-log=detail",
                    help="--client: the client's switches (P7: e.g. '--belt-verify-summary=hello --belt-verify-summary-log=detail'"
                         " for the before, '--belt-verify-summary --belt-verify-summary-log=detail --belt-verify-groups"
                         " --belt-verify-atomic' for the after)")
    ap.add_argument("--lock-owner", default="belt-gsum")
    ap.add_argument("--bridge-extra", default="", help="--client: more /f3d-bs commands, ';' between (e.g. 'grp_nopc on;grp_norun on')")
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Belt lane groups against none", "belt_gsum_live", now=a.now, turn_wait=a.turn_wait)
    if a.client:
        return client_run(a)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    results = {}
    lock = WindowLock(owner=a.lock_owner, wait=900.0)
    lock.acquire()
    try:
        srv = scratch_server.ScratchServer(udp_port=PORTS[0], game_port=PORTS[1], rcon_port=PORTS[2])
        try:
            srv.start(wait_timeout=180.0)
            srv.rcon("/sc rcon.print(1)", timeout=30)
            for c in T.build_commands():
                reply = srv.rcon(c, timeout=120)
                if "rror" in reply:
                    raise SystemExit("the track did not build: " + reply[:400])
            time.sleep(5)
            for name in [v for v in a.order.split(",") if v]:
                for c in PHASES[name] + ["/f3d-bs bytes off", "/f3d-bs bytes on"]:
                    srv.rcon(c, timeout=30)
                js = out / ("%s.jsonl" % name)
                js.unlink(missing_ok=True)
                cmd = [sys.executable, str(ROOT / "tools" / "belt_bench.py"), "--udp-port", str(PORTS[0]),
                       "--rcon-port", str(PORTS[2]), "--password-file", str(srv.password_file), "--teleport", a.at, "--bs",
                       "--hello-extra", '{"lg": 1, "gs": 1, "ss": 1}', "--near", str(a.near), "--seconds", str(a.seconds),
                       "--warmup", str(a.warmup), "--json", str(js), "--label", name]
                proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
                time.sleep(max(1.0, a.warmup + a.seconds - 3))
                groups = srv.rcon("/f3d-bs groups", timeout=30).strip()
                byts = srv.rcon("/f3d-bs bytes", timeout=30).strip()
                so, se = proc.communicate()
                if proc.returncode != 0 or not js.is_file():
                    raise SystemExit("belt_bench failed: " + (se or so)[-600:])
                res = json.loads(js.read_text().splitlines()[-1])
                res["groups_report"], res["bytes_report"] = groups, byts
                results[name] = res
                (out / "results.json").write_text(json.dumps(results, indent=1))
                mods = {k: v for k, v in sorted(res["modules_ms"].items(), key=lambda kv: -kv[1])[:6]}
                print("== %s: UPS %.1f, bridge ms a tick by module %s" % (name, res["ups"], mods))
                print("   kB/s %s (total %.1f)" % (res["kb_per_s"], res["kb_per_s_total"]))
                print("   " + groups[:600])
                print("   " + byts[:1400], flush=True)
        finally:
            srv.cleanup()
    finally:
        lock.release()


def game_tick(srv):
    try:
        return int(srv.rcon("/sc rcon.print(game.tick)", timeout=10).strip())
    except (ValueError, OSError):
        return -1


def client_run(a):
    import belt_gsum_regions as G
    import belt_truth_run as BT
    out = pathlib.Path(a.out) / "client"
    out.mkdir(parents=True, exist_ok=True)
    log = out / "godot.log"
    lock = WindowLock(owner=a.lock_owner, wait=1800.0)
    lock.acquire()
    stations = {}
    try:
        srv = scratch_server.ScratchServer(udp_port=PORTS[0], game_port=PORTS[1], rcon_port=PORTS[2])
        client = None
        try:
            srv.start(wait_timeout=180.0)
            srv.rcon("/sc rcon.print(1)", timeout=30)
            for c in T.build_commands():
                reply = srv.rcon(c, timeout=120)
                if "rror" in reply:
                    raise SystemExit("the track did not build: " + reply[:400])
            extra = ["/f3d-bs " + x.strip() for x in a.bridge_extra.split(";") if x.strip()]
            for c in PHASES[a.bridge] + extra + ["/f3d-bs bytes off", "/f3d-bs bytes on"]:
                srv.rcon(c, timeout=30)
            # (The bridge's ms a tick by module: /f3d-profile toggles, so it is turned on here once and read with
            # /f3d-status at the end, as belt_bench.py does.)
            if "off" in srv.rcon("/f3d-profile", timeout=30):
                srv.rcon("/f3d-profile", timeout=30)
            args = [BT.godot_exe(a.godot), "--headless", "--audio-driver", "Dummy", "--path", str(ROOT / "client"),
                    "--log-file", str(log.resolve()), "--", "--factorio-port=%d" % PORTS[0], "--port=%d" % PORTS[2],
                    "--server-first=off"] + a.client_flags.split()
            client = subprocess.Popen(args, cwd=str(ROOT), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                      stdin=subprocess.DEVNULL)
            t1 = time.time()
            while "client on port %d" % PORTS[2] not in srv.rcon("/f3d-status", timeout=10):
                if client.poll() is not None or time.time() - t1 > 300:
                    raise SystemExit("the client didn't join")
                time.sleep(1)
            for st in [s for s in a.stations.split(",") if s]:
                x, y = T.STATIONS[st]
                srv.rcon("/c __factorio-3d-bridge__ local p = %s; if p then p.teleport({%f, %f}) end" % (BT.PUPPET, x, y))
                time.sleep(8)
                mark = log.stat().st_size if log.exists() else 0
                g0, w0 = game_tick(srv), time.time()
                time.sleep(a.station_s)
                g1, w1 = game_tick(srv), time.time()
                ups = (g1 - g0) / (w1 - w0)
                stations[st] = {"ups": round(ups, 1), "valid": ups >= 59.0, "from": mark, "to": log.stat().st_size}
                print("station %s: UPS %.1f%s" % (st, ups, "" if ups >= 59.0 else " INVALID (under 59)"), flush=True)
            stations["bytes"] = srv.rcon("/f3d-bs groups", timeout=30).strip()
            stations["bytes_report"] = srv.rcon("/f3d-bs bytes", timeout=30).strip()
            stations["profile"] = srv.rcon("/f3d-status", timeout=30).strip()
        finally:
            if client and client.poll() is None:
                client.kill()
            srv.cleanup()
    finally:
        lock.release()
    text = log.read_bytes()
    valid = out / "valid.log"
    with open(valid, "wb") as f:
        for st, s in stations.items():
            if isinstance(s, dict) and s["valid"]:
                f.write(text[s["from"]:s["to"]])
    t = G.tally([valid])
    (out / "stations.json").write_text(json.dumps({"stations": stations, "regions": t}, indent=1))
    sys.argv = ["belt_gsum_regions.py", str(valid)]
    G.main()
    print(stations.get("bytes", ""))
    print(stations.get("bytes_report", "")[:2000])
    import re as _re
    mods = {}
    for line in stations.get("profile", "").splitlines():
        m = _re.match(r"\[Zenith\]\s*([\w\-./:]+):\s*Duration:\s*([\d.]+)\s*ms", line)
        if m:
            mods[m.group(1)] = float(m.group(2))
    top = sorted(mods.items(), key=lambda kv: -kv[1])[:10]
    print("bridge ms a tick by module (the whole run): " + ", ".join("%s %.3f" % kv for kv in top))
    # (Per station: the client's [belt-verify] counts summed over its lines there, a second.)
    full = text.decode("utf-8", "replace") if isinstance(text, bytes) else text
    per = {}
    for st, s in stations.items():
        if not isinstance(s, dict) or "from" not in s:
            continue
        seg = text[s["from"]:s["to"]].decode("utf-8", "replace")
        tot = {}
        for ln in seg.splitlines():
            if ln.startswith("[belt-verify] "):
                w = ln[len("[belt-verify] "):].split(" unsettled ")[0].split()
                for i in range(0, len(w) - 1, 2):
                    try:
                        tot[w[i]] = tot.get(w[i], 0) + int(w[i + 1])
                    except ValueError:
                        pass
        per[st] = {k: round(v / a.station_s, 1) for k, v in tot.items()}
    keys = ["read_applied", "rw_all", "rw_untouched", "skip_read", "skip_check", "remap", "mismatch", "reads_asked",
            "reads_held", "group_applied"]
    if any(per.values()):
        print("per station, a second: " + " ".join(keys))
        for st, d in per.items():
            print("  %s: %s" % (st, " ".join(str(d.get(k, 0)) for k in keys)))
    # (Per region: the client's per-lane counts, [belt-vl] blocks (=detail, every 10 s, since its start); the last block
    # less the first, by the lane's region, a second.)
    blocks, cur = [], None
    for ln in full.splitlines():
        if ln.startswith("[belt-vl-begin] "):
            cur = {"msec": int(ln.split()[1]), "lanes": {}}
            blocks.append(cur)
        elif ln.startswith("[belt-vl] ") and cur is not None:
            w = ln.split()
            try:
                cur["lanes"][int(w[1])] = (float(w[2]), float(w[3]), [int(v) for v in w[4:11]])
            except (ValueError, IndexError):
                pass
    regions = {}
    if len(blocks) >= 2:
        b0, b1 = blocks[0], blocks[-1]
        secs = max(1.0, (b1["msec"] - b0["msec"]) / 1000.0)
        names = ["rewrites", "untouched", "agreeing", "by_count", "by_kind", "by_place", "place_sum"]
        for key, (x, y, v) in b1["lanes"].items():
            v0 = b0["lanes"].get(key, (0, 0, [0] * 7))[2]
            r = regions.setdefault(G.region_of(x, y), [0] * 7)
            for i in range(7):
                r[i] += v[i] - v0[i]
        print("per region, a second over %.0f s: %s (place: mean place difference of those, sim - game, 1/256)" % (secs, " ".join(names[:6])))
        for reg in sorted(regions):
            r = regions[reg]
            print("  %-16s %s place %s" % (reg, " ".join("%.1f" % (r[i] / secs) for i in range(6)),
                                          ("%.0f" % (r[6] / r[5])) if r[5] else "-"))
    (out / "per_station.json").write_text(json.dumps({"per": per, "modules_ms": mods, "regions": regions}, indent=1))
    # (P7) The client's own verify counts, the last [belt-verify] line's totals over the run.
    last = [ln for ln in text.decode("utf-8", "replace").splitlines() if ln.startswith("[belt-verify] ")]
    if last:
        print("client verify totals:", last[-1].split("| total ", 1)[-1])
    ups = [s["ups"] for s in stations.values() if isinstance(s, dict) and "ups" in s]
    if ups:
        print("UPS by station: average %.1f, lowest %.1f" % (sum(ups) / len(ups), min(ups)))
    return 0


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
