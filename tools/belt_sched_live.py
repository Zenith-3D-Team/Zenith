#!/usr/bin/env python3
"""The drills' schedule (`/f3d-bs sched`), the machine chains' (`sched_mach`) and the loaders' (`sched_loader`) against
polling, on real Factorio, headless: a scratch server with the worktree's bridge builds the belt truth track
(tools/belt_truth_track.py; station D is the drill line, M the machine line, U the loader rows: sparse, stop-go and
loader-line), a stand-in client (tools/belt_bench.py, hello `bs` + `ss`) stands at the
station, and the same run is measured with the schedule off, then on (and sent).

    python tools/belt_sched_live.py [--seconds 60] [--warmup 30] [--station D] [--order off,on] [--out <dir>]
    python tools/belt_sched_live.py --station M --order off,mach      the machine chains (mach: sched + sched_mach on)
    python tools/belt_sched_live.py --station D --order send,noread   the drills' reads left out (belt-predict P8: sched +
        sched_send + sched_noread on, the stand-in's hello `sp` 1 as a predicting client's; send: the same, reads kept)
    python tools/belt_sched_live.py --station M --order machsend,machnoread   the chains' reads left out too (belt-predict
        P5 client half: machsend + sched_noread, the stand-in's hello `sp` and `spm` 1 as a client predicting the chains)
    python tools/belt_sched_live.py --station U --order off,loader    the loaders (loader: sched + sched_loader on)
    python tools/belt_sched_live.py --station U --order loadersend,loadernoread   the loaders' reads left out (belt-predict
        P4 client half: loadersend + sched_noread, the stand-in's hello `sp` and `spl` 1 as a client running the loaders)
    python tools/belt_sched_live.py --stations D,M,U --order off,all,old --putlog
        every kind on (all: sched, sched_mach, sched_loader, sched_send) against off and against the same with
        `/f3d-bs sched_plain_reads off` (old: every client's sources retired, as before); --putlog: per put the tick it
        was first read for the stand-in client, by kind (`/f3d-bs put_log`), over the measured seconds; --hello '{}'
        for a client that isn't sent the schedule (default '{"ss": 1}', Zenith's), '{"ss": 1, "sp": 1}' one that predicts

Counters only (the bridge's times by module, the game's UPS, average and lowest over 5 s: a phase under 59 is invalid, belt_sim's counts an update, the bytes by message,
`/f3d-bs sched`'s hits, misses and jitter, `/f3d-bs bytes`' reads by cause): nothing is drawn, so this says
nothing about what a player sees (that is tools/belt_truth.py, in a window). Ports 36910-36912 on 127.0.0.1 (--ports),
a data folder of its own, never a save of the owner's.
"""
from __future__ import annotations

import argparse
import json
import pathlib
import subprocess
import sys
import time

ROOT = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))
import belt_truth_track as T  # noqa: E402
import scratch_server  # noqa: E402

PORTS = (36910, 36911, 36912)
SOURCES = ("/c __factorio-3d-bridge__ local b = storage.f3d.bs local out = {} if b and b.src then for sid, e in pairs(b.src) do "
           "local a = b.actors[e.u] or b.belts[e.u] local ent = a and a[1] if ent and ent.valid then out[#out + 1] = {e.k, math.floor(ent.position.x), "
           "math.floor(ent.position.y), e.seq, e.s, e.kk or 0, e.rq or 0, e.nh or 0, e.nmi or 0, e.nnr or 0, e.nrd or 0, e.pol and 1 or 0, e.rs or 0, e.ro or 0, e.ru or 0, e.oo or 0, ent.name} "
           "end end end rcon.print(helpers.table_to_json(out))")


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--seconds", type=float, default=60.0)
    ap.add_argument("--warmup", type=float, default=30.0)
    ap.add_argument("--station", default="D")
    ap.add_argument("--stations", default="", help="several stations in one server, e.g. D,M,U (overrides --station)")
    ap.add_argument("--putlog", action="store_true", help="the put log: per put its first read's latency, by kind")
    ap.add_argument("--hello", default='{"ss": 1}', help="the stand-in client's hello extras (JSON)")
    ap.add_argument("--out", default=str(ROOT / "art-src" / "bench" / "belt-sched-live"))
    ap.add_argument("--order", default="off,on", help="the phases in order (off, on, send, mach, machsend, noread, machnoread, loader, loadersend, loadernoread)")
    ap.add_argument("--ports", default="%d,%d,%d" % PORTS, help="UDP, game and RCON ports")
    import test_telemetry
    test_telemetry.add_turn_arguments(ap)
    a = ap.parse_args()
    test_telemetry.refuse_if_locked()
    test_telemetry.perf_turn("Belt schedule against polling", "belt_sched_live", now=a.now, turn_wait=a.turn_wait)
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    stations = [v for v in (a.stations or a.station).split(",") if v]
    plain = ["/f3d-bs sched_plain_reads on"]
    phases = {
        "off": ["/f3d-bs sched off", "/f3d-bs sched_send off", "/f3d-bs sched_mach off", "/f3d-bs sched_loader off"] + plain,
        "on": ["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach off", "/f3d-bs sched_loader off"] + plain,
        "send": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach off", "/f3d-bs sched_loader off"] + plain,
        "mach": ["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach on", "/f3d-bs sched_loader off"] + plain,
        "machsend": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs sched_loader off"] + plain,
        "loader": ["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach off", "/f3d-bs sched_loader on"] + plain,
        "loadersend": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach off", "/f3d-bs sched_loader on"] + plain,
        "all": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs sched_loader on"] + plain,
        "allquiet": ["/f3d-bs sched on", "/f3d-bs sched_send off", "/f3d-bs sched_mach on", "/f3d-bs sched_loader on"] + plain,
        "old": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs sched_loader on",
                "/f3d-bs sched_plain_reads off"],
        "noread": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach off", "/f3d-bs sched_loader off"] + plain,
        "machnoread": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach on", "/f3d-bs sched_loader off"] + plain,
        "loadernoread": ["/f3d-bs sched on", "/f3d-bs sched_send on", "/f3d-bs sched_mach off", "/f3d-bs sched_loader on"] + plain,
    }
    # (sched_noread, belt-predict P8: only the noread phases have it on, their stand-in saying `sp` (and `spm`, P5) as a
    # predicting client)
    for k in phases:
        phases[k].append("/f3d-bs sched_noread %s" % ("on" if k in ("noread", "machnoread", "loadernoread") else "off"))
    extra = {k: a.hello for k in phases}  # (--hello: the stand-in's extras; the noread phases say their own)
    extra["noread"] = '{"ss": 1, "sp": 1}'
    extra["machnoread"] = '{"ss": 1, "sp": 1, "spm": 1}'
    # (belt-predict P4 client half: the stand-in says `spl` too, as a client running the loaders itself)
    extra["loadernoread"] = '{"ss": 1, "sp": 1, "spl": 1}'
    ports = [int(v) for v in a.ports.split(",")]
    srv = scratch_server.ScratchServer(udp_port=ports[0], game_port=ports[1], rcon_port=ports[2])
    results = {}
    try:
        srv.start(wait_timeout=180.0)
        srv.rcon("/sc rcon.print(1)", timeout=30)
        for c in T.build_commands():
            reply = srv.rcon(c, timeout=120)
            if "rror" in reply:
                raise SystemExit("the track did not build: " + reply[:400])
        time.sleep(5)
        runs = [(st, name) for st in stations for name in [v for v in a.order.split(",") if v]]
        for st, name0 in runs:
            st_x, st_y = T.STATIONS[st]
            name = name0 if len(stations) == 1 else "%s-%s" % (st, name0)
            for c in phases[name0] + ["/f3d-bs bytes off", "/f3d-bs bytes on"] + (["/f3d-bs put_log on"] if a.putlog else []):
                srv.rcon(c, timeout=30)
            js = out / ("%s.jsonl" % name)
            js.unlink(missing_ok=True)
            cmd = [sys.executable, str(ROOT / "tools" / "belt_bench.py"), "--udp-port", str(ports[0]), "--rcon-port", str(ports[2]),
                   "--password-file", str(srv.password_file), "--teleport", "%g,%g" % (st_x, st_y), "--bs", "--hello-extra", extra[name0],
                   "--near", "64", "--seconds", str(a.seconds), "--warmup", str(a.warmup), "--json", str(js), "--label", name]
            proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
            # near the end, while the client is still there: every source's re-bases (seq), by drill
            if a.putlog:
                # (the warm-up's puts forgotten: the log covers the measured seconds)
                time.sleep(max(1.0, a.warmup))
                srv.rcon("/f3d-bs putlog", timeout=30)
                time.sleep(max(1.0, a.seconds - 4))
                try:
                    putlog = json.loads(srv.rcon("/f3d-bs putlog", timeout=30).strip() or "{}")
                except ValueError:
                    putlog = {}
                srv.rcon("/f3d-bs put_log off", timeout=30)
            else:
                time.sleep(max(1.0, a.warmup + a.seconds - 4))
            sources = []
            try:
                sources = json.loads(srv.rcon(SOURCES, timeout=30).strip() or "[]")
            except (ValueError, OSError):
                pass
            so, se = proc.communicate()
            if proc.returncode != 0 or not js.is_file():
                raise SystemExit("belt_bench failed: " + (se or so)[-600:])
            res = json.loads(js.read_text().splitlines()[-1])
            res["sources"] = sources
            res["station"] = st
            if a.putlog:
                res["putlog"] = putlog
            if isinstance(sources, list) and sources:
                rows = {}
                kinds = {1: "drill", 6: "productivity", 4: "machine put", 5: "machine take", 2: "loader fill", 3: "loader drain"}
                for rec in sources:
                    kind, sx_, y, seq, state, kk, rq = rec[:7]
                    nh, nmi, nnr, nrd, pol, rs, ro, ru, oo = (list(rec[7:16]) + [0] * 9)[:9]
                    ins = rec[16] if len(rec) > 16 else ""
                    # (rows by y, kind and inserter; the rate left out of the key: a chain's changes as it re-plans)
                    key = (y, kinds.get(kind, str(kind)) + (" " + ins if ins else ""))
                    d = rows.setdefault(key, [0, 0, 0, 0, 0, 0, 0, 0, [], 0, 0, 0, 0])
                    d[0] += 1
                    d[1] += seq
                    d[2] += 1 if state == 0 else 0
                    d[3] += nh
                    d[4] += nmi
                    d[5] += nnr
                    d[6] += nrd
                    d[7] += pol
                    if rq:
                        d[8].append(round(2 ** 24 / rq))
                    d[9] += rs
                    d[10] += ro
                    d[11] += ru
                    d[12] += oo
                res["rows"] = {"%d %s" % k: d[:8] + [sorted(set(d[8]))[:4]] + d[9:] for k, d in rows.items()}
                for key in sorted(rows):
                    d = rows[key]
                    print("   sources at y %d, %s (ticks an event %s): %d sources, %d running, %d polled, new parameters (seq) %.1f a source; "
                          "hits %d misses %d, events unread %d read %d%s" % (
                              key[0], key[1], sorted(set(d[8]))[:4], d[0], d[2], d[7], d[1] / d[0], d[3], d[4], d[5], d[6],
                              "; take rule same %d other %d unsure %d (first rule other %d)" % (d[9], d[10], d[11], d[12])
                              if d[9] + d[10] + d[11] else ""))
            res["sched_report"] = srv.rcon("/f3d-bs sched", timeout=30).strip()
            res["status_c"] = srv.rcon(T.sc(T.STATUS_C_LUA), timeout=30).strip()
            res["bytes_report"] = srv.rcon("/f3d-bs bytes", timeout=30).strip()
            results[name] = res
            (out / "results.json").write_text(json.dumps(results, indent=1))
            pu = res["per_update"]
            res["valid"] = res.get("ups_min", res["ups"]) >= 59
            print("== %s: UPS %.1f average, %.1f lowest (5 s)%s, bridge ms a tick by module %s" % (
                name, res["ups"], res.get("ups_min", 0), "" if res["valid"] else " INVALID (under 59: nothing of this phase counts)",
                {k: v for k, v in sorted(res["modules_ms"].items(), key=lambda kv: -kv[1])[:6]}))
            print("   an update: %s" % {k: v for k, v in pu.items() if v and (k.startswith("sched") or k.startswith("sm_") or k.startswith("sld_") or k in ("checks", "reads", "events", "lanes_read", "sl", "watched", "polls", "actor_polls", "actors", "acted", "ins_takes", "ins_puts", "units"))})
            print("   " + res["status_c"][:300])
            print("   kB/s %s (total %.1f)" % (res["kb_per_s"], res["kb_per_s_total"]))
            print("   " + res["sched_report"][:2600])
            print("   " + res["bytes_report"][:1200], flush=True)
            if a.putlog:
                for k, kn in (("1", "drill"), ("4", "machine put"), ("2", "loader fill")):
                    r = putlog.get(k)
                    if r:
                        hist = r.get("hist") or {}
                        top = ", ".join("%s:%d" % (h, hist[h]) for h in sorted(hist, key=lambda v: (len(v), v))[:24])
                        print("   puts, %s: %d, read %d, never %d; first read after the put: mean %.2f, p50 %s, p90 %s, p99 %s, "
                              "max %s ticks; ticks:count %s" % (kn, r["n"], r["read"], r["never"], r["mean"], r["p50"], r["p90"],
                                                                r["p99"], r["max"], top), flush=True)
    finally:
        srv.cleanup()


if __name__ == "__main__":
    import test_telemetry
    test_telemetry.run_main(main)
