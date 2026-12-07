#!/usr/bin/env python3
"""Save/load determinism check on sp2 (outprio), 3-splitter diamond, and net4 using G3 ports 38120-38121."""
from __future__ import annotations

import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE))
sys.path.insert(0, str(HERE))

import det  # noqa: E402
import g3_harness  # noqa: E402  (configures det globals)


DIAMOND_LUA = """
for y = 0, 3 do run(0, y, 4, "e", "transport-belt", "in" .. y) end
put("splitter", 4.5, 1, "e", {centre=true})
put("splitter", 4.5, 3, "e", {centre=true})
for y = 0, 3 do run(5, y, 2, "e") end
put("transport-belt", 7, 0, "e")
put("splitter", 7.5, 2, "e", {centre=true})
put("transport-belt", 7, 3, "e")
for y = 0, 3 do run(8, y, 2, "e") sink(10, y, "e", "infinity") end
V.on = {1,1,1,1,1,1,1,1}
every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
"""


def rows_by_rel(path: pathlib.Path, t0: int, ids: bool = False):
    r = det.load(path)
    out = {}
    for t, d in zip(r.ticks, r.rows):
        out[t - t0] = sorted(
            (j, pos, cnt, r.names[nid - 1]) + ((uid,) if ids else ())
            for j, its in d.items()
            for uid, pos, cnt, nid in its
        )
    return out, r


def wait_done(so: pathlib.Path, name: str, secs: float):
    deadline = time.time() + secs
    while not (so / (name + ".done")).exists():
        if time.time() > deadline:
            raise SystemExit("no recording: " + name)
        time.sleep(0.25)


def run_sl(label: str, scene_lua: str, pre: str = "", before: int = 1500, after: int = 2500):
    out = g3_harness.G3_BASE / "saveload" / label
    out.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    so = det.DATA / "script-output"
    total = before + after
    t0s = {}
    for run in ("A", "A0"):
        s.lua("game.speed = 1")
        s.lua("surface(true)")
        s.lua(det.HELPERS)
        if pre:
            s.lua(pre)
        # Align t0 + 1 cleanly (warm=0 for diamond, warm=300 for sp2/net4? Use warm=1 for clean alignment)
        tail = f'\nlocal t0 = game.tick\nat(t0 + 1, [[record("sl_{run}.jsonl", {total})]])\n'
        if run == "A":
            tail += f'at(t0 + 1 + {before}, [[game.server_save("g3sl")]])\n'
        tail += "return t0"
        t0s[run] = int(s.lua(scene_lua + tail))
        s.lua("game.speed = 40")
        if run == "A":
            s.wait_tick(t0s[run] + 1 + before + 30)
            saves = sorted((det.DATA / "saves").glob("*g3sl*.zip"), key=lambda p: p.stat().st_mtime)
            if not saves:
                raise SystemExit("no save written")
            time.sleep(0.8)
            shutil.copyfile(saves[-1], out / "mid.zip")
        wait_done(so, f"sl_{run}.jsonl", total / 60.0 * 3 + 120)
        s.lua("game.speed = 1")
        time.sleep(0.2)
        (out / f"{run}.jsonl").unlink(missing_ok=True)
        shutil.move(str(so / f"sl_{run}.jsonl"), str(out / f"{run}.jsonl"))
        (so / f"sl_{run}.jsonl.done").unlink()

    s.stop()
    s = g3_harness.server()
    s.start(save=str(out / "mid.zip"))
    s.lua("game.speed = 40")
    wait_done(so, "sl_A.jsonl", total / 60.0 * 3 + 120)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    meta = (out / "A.jsonl").read_text(encoding="utf-8").splitlines()[0]
    body = (so / "sl_A.jsonl").read_text(encoding="utf-8")
    (out / "B.jsonl").write_text(meta + "\n" + body, encoding="utf-8")
    (so / "sl_A.jsonl").unlink()
    (so / "sl_A.jsonl.done").unlink()

    a, _ = rows_by_rel(out / "A.jsonl", t0s["A"])
    a0, _ = rows_by_rel(out / "A0.jsonl", t0s["A0"])
    b, _ = rows_by_rel(out / "B.jsonl", t0s["A"])
    a_id, _ = rows_by_rel(out / "A.jsonl", t0s["A"], ids=True)
    b_id, _ = rows_by_rel(out / "B.jsonl", t0s["A"], ids=True)

    lo = before + 1
    before_ticks = sorted(t for t in set(a) & set(a0) if t <= lo)
    before_bad = [t for t in before_ticks if a[t] != a0[t]]
    print(f"\n=== Save/Load: {label} (before={before}, after={after}) ===")
    print(f"  before save A vs A0: {len(before_ticks)} ticks, {len(before_bad)} differ")
    for name, x, y in [("A vs A0 (save perturbs?)", a, a0), ("A vs B (load perturbs?)", a, b), ("A vs B (with uids)", a_id, b_id)]:
        ticks = sorted(t for t in set(x) & set(y) if t > lo)
        bad = [t for t in ticks if x[t] != y[t]]
        msg = "0 differ" if not bad else f"{len(bad)} differ (first at +{bad[0] - lo})"
        print(f"  {name:28s}: {len(ticks)} ticks compared, {msg}")


def main():
    sp2_lua = (BELT_LIVE / "scenes" / "sp2.lua").read_text(encoding="utf-8")
    net4_lua = (BELT_LIVE / "scenes" / "net4.lua").read_text(encoding="utf-8")
    run_sl("sp2_outprio", sp2_lua, pre='P = {rate = 14, outprio = "right"}', before=1500, after=2500)
    run_sl("diamond", DIAMOND_LUA, before=2000, after=3000)
    run_sl("net4_sparse", net4_lua, pre='P = {seed = 42, rate = 6}', before=1500, after=2500)


if __name__ == "__main__":
    main()
