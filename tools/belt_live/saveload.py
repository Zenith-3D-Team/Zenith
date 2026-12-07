#!/usr/bin/env python3
"""Does saving, or loading a save, change what belts do next? One scene run three ways on the scratch server
(tools/belt_live/det.py): A saved in the middle and run on; A0 the same scene built again and never saved; B
the server restarted from A's save. Compared tick by tick from the save on (every lane's items' places and
kinds; unique ids too between A and B).

    python tools/belt_live/saveload.py <scene.lua> ["P = {...}"] [--before 1500] [--after 3000]
"""
from __future__ import annotations

import argparse
import pathlib
import shutil
import sys
import time

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import det  # noqa: E402


def rows_by_rel(path, t0, ids=False):
    r = det.load(path)
    out = {}
    for t, d in zip(r.ticks, r.rows):
        out[t - t0] = sorted((j, pos, cnt, r.names[nid - 1]) + ((uid,) if ids else ()) for j, its in d.items() for uid, pos, cnt, nid in its)
    return out, r


def wait_done(so, name, secs):
    deadline = time.time() + secs
    while not (so / (name + ".done")).exists():
        if time.time() > deadline:
            raise SystemExit("no recording: " + name)
        time.sleep(0.5)


def compare(x, y, label, lo):
    ticks = sorted(t for t in set(x) & set(y) if t > lo)
    bad = [t for t in ticks if x[t] != y[t]]
    print("%s: %d ticks compared after the save, %d differ%s" % (label, len(ticks), len(bad), "" if not bad else " (first at +%d after the save)" % (bad[0] - lo)))
    return bad


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("scene")
    ap.add_argument("pre", nargs="?", default="")
    ap.add_argument("--before", type=int, default=1500)
    ap.add_argument("--after", type=int, default=3000)
    ap.add_argument("--out", default=str(det.BASE / "saveload"))
    a = ap.parse_args()
    out = pathlib.Path(a.out)
    out.mkdir(parents=True, exist_ok=True)
    scene = pathlib.Path(a.scene).read_text()
    s = det.Server()
    so = det.DATA / "script-output"
    total = a.before + a.after
    t0s = {}
    for run in ("A", "A0"):
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        if a.pre:
            s.lua(a.pre)
        tail = '\nlocal t0 = game.tick\nat(t0 + 300, [[record("sl_%s.jsonl", %d)]])\n' % (run, total)
        if run == "A":
            tail += 'at(t0 + 300 + %d, [[game.server_save("detsave")]])\n' % a.before
        tail += "return t0"
        t0s[run] = int(s.lua(scene + tail))
        s.lua("game.speed = 40")
        if run == "A":
            # copy the save as soon as it is written (the game goes on recording)
            s.wait_tick(t0s[run] + 300 + a.before + 30)
            saves = sorted((det.DATA / "saves").glob("*detsave*.zip"), key=lambda p: p.stat().st_mtime)
            if not saves:
                raise SystemExit("no save written")
            time.sleep(1.0)
            shutil.copyfile(saves[-1], out / "mid.zip")
        wait_done(so, "sl_%s.jsonl" % run, total / 60.0 * 3 + 300)
        s.lua("game.speed = 1")
        time.sleep(0.3)
        (out / ("%s.jsonl" % run)).unlink(missing_ok=True)
        shutil.move(str(so / ("sl_%s.jsonl" % run)), str(out / ("%s.jsonl" % run)))
        (so / ("sl_%s.jsonl.done" % run)).unlink()
    # B: the server started again from the save; the mod goes on recording into the same file name
    s.stop()
    s = det.Server()
    s.start(save=str(out / "mid.zip"))
    s.lua("game.speed = 40")
    wait_done(so, "sl_A.jsonl", total / 60.0 * 3 + 300)
    s.lua("game.speed = 1")
    time.sleep(0.3)
    meta = (out / "A.jsonl").read_text().splitlines()[0]
    body = (so / "sl_A.jsonl").read_text()
    (out / "B.jsonl").write_text(meta + "\n" + body)
    (so / "sl_A.jsonl").unlink()
    (so / "sl_A.jsonl.done").unlink()
    save_rel = 300 + a.before
    A, _ = rows_by_rel(out / "A.jsonl", t0s["A"])
    A0, _ = rows_by_rel(out / "A0.jsonl", t0s["A0"])
    B, _ = rows_by_rel(out / "B.jsonl", t0s["A"])
    Ai, _ = rows_by_rel(out / "A.jsonl", t0s["A"], ids=True)
    Bi, _ = rows_by_rel(out / "B.jsonl", t0s["A"], ids=True)
    before = sorted(t for t in set(A) & set(A0) if t <= save_rel)
    print("before the save: A and A0 the same on %d of %d ticks" % (sum(1 for t in before if A[t] == A0[t]), len(before)))
    compare(A, A0, "saved and run on (A) against never saved (A0)", save_rel)
    compare(A, B, "saved and run on (A) against loaded from the save (B)", save_rel)
    compare(Ai, Bi, "the same with unique ids", save_rel)
    # back to a fresh map for whatever runs next
    s.stop()
    det.Server().start()


if __name__ == "__main__":
    main()
