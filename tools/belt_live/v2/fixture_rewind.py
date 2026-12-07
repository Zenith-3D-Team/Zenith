#!/usr/bin/env python3
"""Measure lane read tick lag (rewind window sizing) across all fixtures in art-src/belt-fixtures/.

Reports both:
1. Datagram arrival view (each lane read stamped `tick` vs `newest_tick` before/including that datagram, and vs `bs.k`).
2. Frame-end view (using `stream.bin.frames`: all datagrams routed in a Godot frame before stepping the belt model),
   split into full recording vs steady-state recorded window (`fixture.json["ticks"]`).

Usage:
    python tools/belt_live/v2/fixture_rewind.py [--json out.json]
"""
from __future__ import annotations

import argparse
import collections
import json
import pathlib
import struct
import sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import common  # noqa: E402

sys.path.insert(0, str(common.TOOLS))
import belt_truth_fixture as F  # noqa: E402
import protocol  # noqa: E402


def iter_datagrams(stream_path: pathlib.Path):
    """Yield (dg_index, usec, frame, raw_bytes) from stream.bin."""
    data = stream_path.read_bytes()
    o = 0
    idx = 0
    while o + 16 <= len(data):
        ln, usec, frame = struct.unpack_from("<IQI", data, o)
        if o + 16 + ln > len(data):
            break
        yield idx, usec, frame, data[o + 16 : o + 16 + ln]
        o += 16 + ln
        idx += 1


def extract_bs_lane_reads(msg: dict):
    """Return list of (kind, key_or_gid, read_tick) for all lane-read/check timestamps in a bs message."""
    reads = []
    sl = msg.get("sl")
    if sl:
        i = 0
        while i + 2 < len(sl):
            key = sl[i]
            tick = sl[i + 1]
            n = sl[i + 2]
            reads.append(("sl", key, tick))
            i += 3 + n * 4
    ew = msg.get("ew")
    if ew:
        for i in range(0, len(ew), 4):
            reads.append(("ew", ew[i], ew[i + 1]))
    sh = msg.get("sh")
    if sh:
        for i in range(0, len(sh), 2):
            reads.append(("sh", sh[i], sh[i + 1]))
    pc = msg.get("pc")
    if pc:
        for i in range(0, len(pc), 5):
            reads.append(("pc", pc[i], pc[i + 1]))
    gr = msg.get("gr")
    if gr:
        i = 0
        while i + 5 < len(gr):
            gid = gr[i]
            tick = gr[i + 1]
            n = gr[i + 5]
            reads.append(("gr", gid, tick))
            i += 6 + n * 4
    return reads


def percentile(sorted_vals: list[int], p: float) -> int | float:
    if not sorted_vals:
        return 0
    idx = (len(sorted_vals) - 1) * (p / 100.0)
    lo = int(idx)
    hi = min(lo + 1, len(sorted_vals) - 1)
    frac = idx - lo
    if lo == hi:
        return sorted_vals[lo]
    return sorted_vals[lo] + frac * (sorted_vals[hi] - sorted_vals[lo])


def summarize_lags(lags: list[int], total: int) -> dict:
    s = sorted(lags)
    stale = [x for x in s if x > 0]
    future = [x for x in s if x < 0]
    exact = total - len(stale) - len(future)

    def stats(vals):
        if not vals:
            return {"n": 0, "min": 0, "p50": 0, "p90": 0, "p99": 0, "max": 0}
        return {
            "n": len(vals),
            "min": vals[0],
            "p50": round(percentile(vals, 50), 2),
            "p90": round(percentile(vals, 90), 2),
            "p99": round(percentile(vals, 99), 2),
            "max": vals[-1],
        }

    return {
        "total": total,
        "stale": len(stale),
        "stale_pct": round(100.0 * len(stale) / total, 2) if total else 0.0,
        "exact_or_newer": exact,
        "newer_than_ref": len(future),
        "all_reads": stats([max(0, x) for x in s]),
        "stale_only": stats(stale),
        "hist_top": collections.Counter(stale).most_common(12),
    }


def analyze_fixture(fx_dir: pathlib.Path) -> dict:
    stream = fx_dir / "stream.bin"
    frames_path = fx_dir / "stream.bin.frames"
    meta = json.loads((fx_dir / "fixture.json").read_text(encoding="utf-8"))
    win = [tuple(v) for v in (meta.get("ticks") or {}).values()]

    def in_win(k: int) -> bool:
        return any(a <= k <= b for a, b in win)

    newest_before_dg = -1
    newest_bs_k = -1
    total_dgs = 0
    ooo_dgs = 0
    ooo_bs = 0
    bs_msgs = 0
    bs_periods = collections.Counter()

    lags_vs_before_dg: dict[str, list[int]] = collections.defaultdict(list)
    lags_vs_incl_dg: dict[str, list[int]] = collections.defaultdict(list)
    lags_vs_msg_k: dict[str, list[int]] = collections.defaultdict(list)
    parsed_dgs: list[list[dict]] = []

    for _idx, _usec, _frame, raw in iter_datagrams(stream):
        total_dgs += 1
        msgs = protocol.split_datagram(raw)
        parsed_dgs.append(msgs)
        dg_k = max((int(m["k"]) for m in msgs if "k" in m), default=-1)
        if dg_k >= 0 and newest_before_dg >= 0:
            if dg_k < newest_before_dg - 3600:
                newest_before_dg = -1
                newest_bs_k = -1
            elif dg_k < newest_before_dg:
                ooo_dgs += 1

        newest_incl_dg = max(newest_before_dg, dg_k) if dg_k >= 0 else newest_before_dg

        for m in msgs:
            if m.get("t") != "bs":
                continue
            bs_msgs += 1
            bs_periods[m.get("p")] += 1
            mk = int(m["k"])
            if newest_bs_k >= 0 and mk < newest_bs_k:
                ooo_bs += 1
            newest_bs_k = max(newest_bs_k, mk)
            for kind, _key, rtick in extract_bs_lane_reads(m):
                if newest_before_dg >= 0:
                    lags_vs_before_dg[kind].append(newest_before_dg - rtick)
                else:
                    lags_vs_before_dg[kind].append(mk - rtick)
                lags_vs_incl_dg[kind].append(newest_incl_dg - rtick)
                lags_vs_msg_k[kind].append(mk - rtick)

        if dg_k >= 0 and dg_k > newest_before_dg:
            newest_before_dg = dg_k

    # Frame-end view using stream.bin.frames
    frame_rows = F.read_frames(frames_path)
    newest_frame = -1
    dg_cursor = 0
    sl_frame_full: list[int] = []
    sl_frame_steady: list[int] = []
    for _fr, _dt, n_routed in frame_rows:
        batch = parsed_dgs[dg_cursor : dg_cursor + n_routed]
        dg_cursor += n_routed
        for msgs in batch:
            for m in msgs:
                if "k" in m:
                    k = int(m["k"])
                    newest_frame = k if k < newest_frame - 3600 else max(newest_frame, k)
        for msgs in batch:
            for m in msgs:
                if m.get("t") != "bs":
                    continue
                mk = int(m["k"])
                for kind, _key, rtick in extract_bs_lane_reads(m):
                    if kind == "sl":
                        lag = newest_frame - rtick
                        sl_frame_full.append(lag)
                        if in_win(mk):
                            sl_frame_steady.append(lag)

    return {
        "name": fx_dir.name,
        "what": meta.get("what") or meta.get("kind"),
        "ups": meta.get("ups"),
        "frames": meta.get("frames"),
        "datagrams": total_dgs,
        "ooo_dgs": ooo_dgs,
        "bs_msgs": bs_msgs,
        "ooo_bs": ooo_bs,
        "bs_periods": dict(bs_periods),
        "sl_vs_incl_dg": summarize_lags(lags_vs_incl_dg["sl"], len(lags_vs_incl_dg["sl"])),
        "sl_vs_before_dg": summarize_lags(lags_vs_before_dg["sl"], len(lags_vs_before_dg["sl"])),
        "sl_vs_msg_k": summarize_lags(lags_vs_msg_k["sl"], len(lags_vs_msg_k["sl"])),
        "sl_vs_frame_full": summarize_lags(sl_frame_full, len(sl_frame_full)),
        "sl_vs_frame_steady": summarize_lags(sl_frame_steady, len(sl_frame_steady)),
        "all_types_vs_incl_dg": {
            k: summarize_lags(v, len(v)) for k, v in sorted(lags_vs_incl_dg.items())
        },
    }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--fixtures-dir", default=str(common.main_checkout() / "art-src" / "belt-fixtures"))
    ap.add_argument("--json", default="")
    args = ap.parse_args()

    fx_root = pathlib.Path(args.fixtures_dir)
    results = []
    for d in sorted(fx_root.iterdir()):
        if (d / "fixture.json").is_file() and (d / "stream.bin").is_file():
            res = analyze_fixture(d)
            results.append(res)
            print(f"=== {res['name']} (dgs={res['datagrams']}, bs={res['bs_msgs']}, periods={res['bs_periods']}, ooo_dg={res['ooo_dgs']}, ooo_bs={res['ooo_bs']}) ===")
            for label, key in [
                ("sl vs newest_incl_dg", "sl_vs_incl_dg"),
                ("sl vs newest_before_dg", "sl_vs_before_dg"),
                ("sl vs bs.k", "sl_vs_msg_k"),
                ("sl vs frame_end (full)", "sl_vs_frame_full"),
                ("sl vs frame_end (steady)", "sl_vs_frame_steady"),
            ]:
                s = res[key]
                st = s["stale_only"]
                print(
                    f"  {label:24s}: total={s['total']:6d} stale={s['stale']:6d} ({s['stale_pct']:5.2f}%) "
                    f"stale_only[p50={st['p50']} p90={st['p90']} p99={st['p99']} max={st['max']}]"
                )
            for kind, ks in res["all_types_vs_incl_dg"].items():
                if kind == "sl":
                    continue
                st = ks["stale_only"]
                print(
                    f"  {kind:24s}: total={ks['total']:6d} stale={ks['stale']:6d} ({ks['stale_pct']:5.2f}%) "
                    f"stale_only[p50={st['p50']} p90={st['p90']} p99={st['p99']} max={st['max']}]"
                )

    if args.json:
        pathlib.Path(args.json).write_text(json.dumps(results, indent=2), encoding="utf-8")


if __name__ == "__main__":
    main()
