#!/usr/bin/env python3
"""Test spatial invariance (dx, dy shifts) and save/load invariance of extra steps in net4."""
from __future__ import annotations

import pathlib
import sys

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE))
sys.path.insert(0, str(HERE))

import det  # noqa: E402
import g3_harness  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402


def make_net(dx: int = 0, dy: int = 0) -> str:
    ins = [f'run({dx}, {dy + y}, 4, "e", "transport-belt", "in{y}")' for y in range(4)]
    stages_cmds = []
    x = dx + 4
    for rows in [[0, 2], [1], [0, 2], [1]]:
        sc = []
        used = set()
        for y in rows:
            sc.append(f'put("splitter", {x + 0.5}, {dy + y + 1}, "e", {{centre = true}})')
            used.add(y)
            used.add(y + 1)
        for y in range(4):
            if y not in used:
                sc.append(f'put("transport-belt", {x}, {dy + y}, "e")')
        for y in range(4):
            sc.append(f'run({x + 1}, {dy + y}, 2, "e", "transport-belt")')
        stages_cmds.append("\n".join(sc))
        x += 3
    sinks = [f'sink({x}, {dy + y}, "e", "infinity")' for y in range(4)]
    tail = """
    V.on = {1,1,1,1,1,1,1,1}
    every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < 8 then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
    every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
    """
    return "\n".join(ins + stages_cmds + sinks) + "\n" + tail


def run_and_extract(s: det.Server, base: pathlib.Path, tag: str, dx: int, dy: int):
    p = s.scene(make_net(dx, dy), 2000, base / f"exp4c_{tag}.jsonl", warm=0)
    r = det.load(p)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    ex = []
    for i in range(1, len(r.rows)):
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                seg = M.segs[sg]
                if seg.end == "split":
                    exp_p = seg.length - 51 + (o[1] - seg.speed)
                    if pos == exp_p - seg.speed:
                        m = r.lanes[T.segs[sg].lanes[0] - 1]
                        ex.append((i, m[7][0] - dx * 256, m[7][1] - dy * 256))
    print(f"{tag:12s}: n={len(ex)} {ex}")


def main():
    base = g3_harness.G3_BASE / "probes"
    base.mkdir(parents=True, exist_ok=True)
    s = g3_harness.server()
    if not s.alive():
        s.start(fresh=True)
    for tag, dx, dy in [("dx0_dy0", 0, 0), ("dx0_dy1", 0, 1), ("dx32_dy32", 32, 32), ("dx0_dy10", 0, 10)]:
        run_and_extract(s, base, tag, dx, dy)


if __name__ == "__main__":
    main()
