#!/usr/bin/env python3
"""Train / Held-Out Evaluation Suite for Task G3 (splitters outprio + extra step).

Generates fresh held-out recordings on the isolated G3 scratch server (ports 38120-38121)
under art-src/belt-v2/G3/heldout/ (or reuses with --skip-gen) and evaluates:
  (a) Output-priority blocked-prio behavior: baseline vs candidate rules, both step-wise and free-running.
  (b) Empty-line extra-step behavior: baseline vs wake/active-order rules + exact uncertainty coverage.
"""
from __future__ import annotations

import argparse
import collections
import pathlib
import shutil
import sys
import time

HERE = pathlib.Path(__file__).resolve().parent
BELT_LIVE = HERE.parent
sys.path.insert(0, str(BELT_LIVE))
sys.path.insert(0, str(HERE))

import det  # noqa: E402
import g3_harness  # noqa: E402
import model  # noqa: E402
import predict  # noqa: E402
import topo  # noqa: E402


DIAMOND_LUA_TPL = """
{split_build}
for y = 0, 3 do run(0, y, 4, "e", "{belt}", "in" .. y) end
for y = 0, 3 do run(5, y, 2, "e", "{belt}") end
put("{belt}", 7, 0, "e")
put("{belt}", 7, 3, "e")
for y = 0, 3 do run(8, y, 2, "e", "{belt}") sink(10, y, "e", "infinity", {loader}) end
V.on = {{1,1,1,1,1,1,1,1}}
every(1, "for k = 1, 8 do if V.on[k] == 1 and rnd('f' .. k, 100) < {rate} then feed(E['in' .. math.floor((k - 1) / 2)], (k - 1) % 2 + 1, 'steam-engine') end end")
every(90, "for k = 1, 8 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
"""


SP2_BUILDREV_LUA = """
local belt, spl = "transport-belt", "splitter"
local function drain(y, name)
  local _, c = sink(15, y, "e", "chest", nil, name)
  c.get_inventory(defines.inventory.chest).set_bar(2)
end
drain(0, "box2")
drain(-1, "box1")
run(11, 0, 4, "e", belt)
run(11, -1, 4, "e", belt)
local sp = put(spl, 10.5, 0, "e", {centre = true, name = "sp"})
sp.splitter_output_priority = "right"
run(0, 0, 10, "e", belt, "ib")
run(0, -1, 10, "e", belt, "ia")
V.on = {1, 1, 1, 1}
every(1, "for k = 1, 4 do if V.on[k] == 1 and rnd('f' .. k, 100) < 18 then feed(k <= 2 and E.ia or E.ib, (k - 1) % 2 + 1, 'steam-engine') end end")
every(90, "for k = 1, 4 do if rnd('o', 4) == 0 then V.on[k] = 1 - V.on[k] end end")
every(15, "if rnd('c', 5) < 1 then E.box2.get_inventory(defines.inventory.chest).clear() end E.box1.get_inventory(defines.inventory.chest).clear()")
"""


def wait_done(so: pathlib.Path, name: str, secs: float):
    deadline = time.time() + secs
    while not (so / (name + ".done")).exists():
        if time.time() > deadline:
            raise SystemExit("no recording: " + name)
        time.sleep(0.25)


def generate_heldout(s: det.Server, out_dir: pathlib.Path):
    out_dir.mkdir(parents=True, exist_ok=True)
    sp2_lua = (BELT_LIVE / "scenes" / "sp2.lua").read_text(encoding="utf-8")
    net4_lua = (BELT_LIVE / "scenes" / "net4.lua").read_text(encoding="utf-8")

    # (a) 7 direct sp2/variant heldout runs + 1 save/load heldout run
    a_specs = [
        ("ho_op_yellow_inprio_r", sp2_lua, "P = {rate=18, inprio='left', outprio='right', clear=1, seed=777}", 500, 5000),
        ("ho_op_yellow_mixed_clr", sp2_lua, "P = {rate=20, outprio='left', clear=1, seed=888}", 500, 5000),
        ("ho_op_fast_left_dense", sp2_lua, "P = {belt='fast-transport-belt', splitter='fast-splitter', loader='fast-loader', rate=28, outprio='left', seed=999}", 500, 4500),
        ("ho_op_express_left_clr", sp2_lua, "P = {belt='express-transport-belt', splitter='express-splitter', loader='express-loader', rate=32, outprio='left', clear=2, seed=111}", 500, 4500),
        ("ho_op_turbo_left", sp2_lua, "P = {belt='turbo-transport-belt', splitter='turbo-splitter', loader='turbo-loader', rate=40, outprio='left', seed=222}", 500, 4500),
        ("ho_op_yellow_stack2", sp2_lua, "P = {rate=14, stack=2, outprio='right', seed=333}", 500, 5000),
        ("ho_op_buildrev", SP2_BUILDREV_LUA, "P = {seed=444}", 500, 5000),
    ]
    for name, lua, pre, warm, ticks in a_specs:
        s.scene(lua, ticks, out_dir / f"{name}.jsonl", warm=warm, pre=pre)

    # Save/load heldout run for (a): save at warm+1500, reload, keep post-save ticks
    so = det.DATA / "script-output"
    sl_dir = out_dir / "_sl_tmp"
    sl_dir.mkdir(parents=True, exist_ok=True)
    s.lua("game.speed = 1")
    s.lua("surface(true)")
    s.lua(det.HELPERS)
    s.lua("P = {rate=18, outprio='right', clear=1, seed=555}")
    before, after = 1500, 3500
    t0 = int(s.lua(sp2_lua + f'\nlocal t0 = game.tick\nat(t0 + 500, [[record("ho_sl.jsonl", {before + after})]])\nat(t0 + 500 + {before}, [[game.server_save("hosl")]])\nreturn t0'))
    s.lua("game.speed = 40")
    s.wait_tick(t0 + 500 + before + 30)
    saves = sorted((det.DATA / "saves").glob("*hosl*.zip"), key=lambda p: p.stat().st_mtime)
    time.sleep(0.6)
    shutil.copyfile(saves[-1], sl_dir / "mid.zip")
    wait_done(so, "ho_sl.jsonl", 180)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    meta = (so / "ho_sl.jsonl").read_text(encoding="utf-8").splitlines()[0]
    (so / "ho_sl.jsonl").unlink()
    (so / "ho_sl.jsonl.done").unlink()
    s.stop()
    s = g3_harness.server()
    s.start(save=str(sl_dir / "mid.zip"))
    s.lua("game.speed = 40")
    wait_done(so, "ho_sl.jsonl", 180)
    s.lua("game.speed = 1")
    time.sleep(0.2)
    body = (so / "ho_sl.jsonl").read_text(encoding="utf-8")
    (out_dir / "ho_op_saveload_post.jsonl").write_text(meta + "\n" + body, encoding="utf-8")
    (so / "ho_sl.jsonl").unlink()
    (so / "ho_sl.jsonl.done").unlink()

    # (b) 5 fresh held-out extra-step runs
    diam_fwd = (
        'put("splitter", 4.5, 1, "e", {centre=true})\n'
        'put("splitter", 4.5, 3, "e", {centre=true})\n'
        'put("splitter", 7.5, 2, "e", {centre=true})\n'
    )
    diam_rev = (
        'put("splitter", 7.5, 2, "e", {centre=true})\n'
        'put("splitter", 4.5, 3, "e", {centre=true})\n'
        'put("splitter", 4.5, 1, "e", {centre=true})\n'
    )
    b_specs = [
        ("ho_ex_diamond_fast", DIAMOND_LUA_TPL.format(split_build=diam_fwd.replace('"splitter"', '"fast-splitter"'), belt="fast-transport-belt", loader="nil", rate=12), "P = {seed=314}", 0, 10000),
        ("ho_ex_diamond_rev", DIAMOND_LUA_TPL.format(split_build=diam_rev, belt="transport-belt", loader="nil", rate=8), "P = {seed=271}", 0, 12000),
        ("ho_ex_net4_sparse_s99", net4_lua, "P = {seed=99, rate=5}", 300, 4500),
        ("ho_ex_net4_backed_s77", net4_lua, "P = {seed=77, rate=18, slots=1, clear=2}", 300, 4500),
        ("ho_ex_net4_express_s55", net4_lua, "P = {belt='express-transport-belt', splitter='express-splitter', loader='express-loader', seed=55, rate=16}", 300, 4500),
    ]
    for name, lua, pre, warm, ticks in b_specs:
        s.scene(lua, ticks, out_dir / f"{name}.jsonl", warm=warm, pre=pre)


# -------------------- (a) Step-wise & Free-running Evaluator --------------------

def eval_outprio_stepwise(rec_path: pathlib.Path, variant: str) -> tuple[int, int, int, int]:
    """Evaluate step-wise blocked-prio decisions (ALT vs WAIT) on a single-splitter recording."""
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    sp = sps[0]
    if sp.out_prio is None:
        return 0, 0, 0, 0
    ph, ah = sp.out_prio, 1 - sp.out_prio
    out_segs = {sp.outs[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sd, h) for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    last_in = [0, 0]
    in_init = [False, False]
    ok = tot = fp = fn = 0

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        prev = T.items(r.rows[i - 1])
        gn = W[i]
        M.load(prev)
        tx_map = {}
        for u, (sg, _) in gn.items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sd, oh = out_segs[sg]
                ih = in_segs[o[0]][1]
                tx_map[(sd, ih)] = oh
        for sd in (0, 1):
            ps, als = sp.outs[ph][sd], sp.outs[ah][sd]
            M.step_seg(M.segs[ps.id], now, gn)
            M.step_seg(M.segs[als.id], now, gn)
            pp = M.segs[ps.id].items
            ap = M.segs[als.id].items
            f = sp.in_prio if sp.in_prio is not None else (1 - last_in[sd])
            ps_prev = prev.get(ps.id, [])
            ps_moved = bool(ps_prev and pp and pp[-1][0] < ps_prev[-1][0])
            in_f = {ih: (prev[sp.ins[ih][sd].id][0][0] if prev.get(sp.ins[ih][sd].id) else None) for ih in (0, 1)}
            for ih in (f, 1 - f):
                ins = sp.ins[ih][sd]
                its = prev.get(ins.id, [])
                if not its or its[0][0] >= ins.speed:
                    if its:
                        in_f[ih] = its[0][0] - ins.speed
                    continue
                old, uid, _, _ = its[0]
                new = old - ins.speed
                atp = max(ps.length - 51 + new, pp[-1][0] + 64) if pp else ps.length - 51 + new
                ata = max(als.length - 51 + new, ap[-1][0] + 64) if ap else als.length - 51 + new
                nxt = gn.get(uid)
                if atp >= ps.length and ata < als.length:
                    outc = "ALT" if nxt and nxt[0] == als.id else ("WAIT" if nxt and nxt[0] == ins.id else "PRIO")
                    if outc in ("ALT", "WAIT"):
                        g1 = its[1][0] - old if len(its) > 1 else None
                        oth_prev = prev.get(sp.ins[1 - ih][sd].id, [])
                        oth_after = in_f[1 - ih]
                        oth_chk = (
                            oth_after - (ins.speed if ih == f and oth_after is not None and not (oth_prev and oth_prev[0][0] < ins.speed) else 0)
                        ) if oth_after is not None else None
                        pp_over = (pp[-1][0] - (ps.length - 64)) if pp else -999

                        if variant == "baseline":
                            pred = "ALT" if (old == 0 and (g1 is None or g1 <= 64)) else "WAIT"
                        elif variant == "cand_2clause":
                            push = (g1 is None) or (g1 <= 64)
                            oth_push = oth_after is not None and oth_after <= ins.speed
                            pred = "ALT" if (push or oth_push) else "WAIT"
                        else:  # cand_refined
                            push = (g1 is None) or (g1 <= 64) or (len(its) == 2 and old == 0 and g1 < 64 + ins.speed)
                            oth_push = (oth_after is not None and oth_after <= ins.speed) or (
                                oth_chk is not None and (
                                    (ps_moved and oth_chk <= pp_over)
                                    or (pp and pp[-1][0] >= ps.length - 1 and oth_chk <= 64 + ins.speed)
                                )
                            )
                            pred = "ALT" if (push or oth_push) else "WAIT"

                        if in_init[sd]:
                            tot += 1
                            if pred == outc:
                                ok += 1
                            elif pred == "ALT":
                                fp += 1
                            else:
                                fn += 1
                    if outc == "ALT":
                        ap.append([ata, uid])
                        in_f[ih] = (its[1][0] - ins.speed) if len(its) > 1 else None
                    elif outc == "PRIO":
                        pp.append([atp, uid])
                        in_f[ih] = (its[1][0] - ins.speed) if len(its) > 1 else None
                    else:
                        in_f[ih] = 0
                else:
                    if nxt and nxt[0] == ps.id:
                        pp.append([atp, uid])
                        in_f[ih] = (its[1][0] - ins.speed) if len(its) > 1 else None
                    else:
                        in_f[ih] = 0
            for ih in (f, 1 - f):
                if (sd, ih) in tx_map:
                    last_in[sd] = ih
                    in_init[sd] = True
    return ok, tot, fp, fn


class CandSplitter(model.Splitter):
    """model.Splitter subclass evaluating baseline vs candidate outprio rules in closed-loop sim."""

    def __init__(self, unit, variant: str):
        super().__init__(unit)
        self.variant = variant
        self._tick_ps_prev_tail = {}  # (side, tick) -> tail before ps stepped
        self._tick_ps_moved = {}      # (side, tick) -> bool

    def cross(self, m, s, it, new, now):
        if self.variant == "baseline":
            return super().cross(m, s, it, new, now)
        _, half, side = s.split
        t = self.out_turn[side]
        if t is None:
            g = m.game_next.get(it[1]) if m.game_next else None
            t = 0
            for h in (0, 1):
                if g is not None and self.outs[h][side] is not None and g[0] == self.outs[h][side].id:
                    t = h
        tries = (t, 1 - t)
        if self.filter:
            fh = self.out_prio if self.out_prio is not None else 0
            tries = (fh,) if m.kind.get(it[1]) == self.filter else (1 - fh,)
        elif self.out_prio is not None:
            tries = (self.out_prio, 1 - self.out_prio)

        for n, h in enumerate(tries):
            o = self.outs[h][side]
            if o is None:
                continue
            if n == 1 and self.out_prio is not None and not self.filter:
                g1 = (s.items[1][0] - it[0]) if len(s.items) > 1 else None
                oth_seg = self.ins[1 - half][side]
                oth_its = oth_seg.items if oth_seg is not None else []
                oth_f = oth_its[0][0] if oth_its else None
                # Did other input step on this tick yet? If it was first_input, its items[0] already stepped!
                f = self.first_input(side, m)
                if half == f and oth_its:
                    oth_after = max(0, oth_f - oth_seg.speed)
                else:
                    oth_after = oth_f
                if self.variant == "cand_2clause":
                    push = (g1 is None) or (g1 <= model.GAP)
                    oth_push = oth_f is not None and oth_f <= s.speed
                    if not (push or oth_push):
                        break
                else:  # cand_refined
                    push = (g1 is None) or (g1 <= model.GAP) or (len(s.items) == 2 and it[0] == 0 and g1 < model.GAP + s.speed)
                    ps = self.outs[self.out_prio][side]
                    pp_tail = ps.items[-1][0] if ps.items else -999
                    pp_over = pp_tail - (ps.length - model.GAP)
                    ps_moved = self._tick_ps_moved.get((side, now), False)
                    oth_push = (oth_f is not None and oth_f <= s.speed) or (
                        oth_after is not None and (
                            (ps_moved and oth_after <= pp_over)
                            or (pp_tail >= ps.length - 1 and oth_after <= model.GAP + s.speed)
                        )
                    )
                    if not (push or oth_push):
                        break
            at = o.length - model.SPLIT_IN + new
            if o.items:
                at = max(at, o.items[-1][0] + model.GAP)
            if at >= o.length and self.in_prio == half and (not o.items or o.items[-1][0] < o.length - 1):
                at = o.length - 1
            if at < o.length:
                o.items.append([at, it[1], now, "split"])
                self.out_turn[side] = 1 - h
                self.last_in[side] = half
                self.log.append((now, side, half, h, it[1]))
                return True
        return False


def eval_outprio_freerun(rec_path: pathlib.Path, variant: str) -> tuple[int, int, int]:
    """Closed-loop free-running simulation comparing baseline vs candidate on (tick, out_half) per crossing."""
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    # Replace splitter objects with CandSplitter while preserving wiring
    new_sps = []
    for sp in sps:
        csp = CandSplitter(sp.unit, variant)
        csp.ins = sp.ins
        csp.outs = sp.outs
        csp.in_prio, csp.out_prio, csp.filter = sp.in_prio, sp.out_prio, sp.filter
        for h in (0, 1):
            for sd in (0, 1):
                if csp.ins[h][sd] is not None:
                    csp.ins[h][sd].split = (csp, h, sd)
        new_sps.append(csp)
    sps = new_sps
    for sp in sps:
        sp.out_turn = [None, None]
    order = predict.static_order(M)
    W = T.where()
    for row in r.rows:
        for its in row.values():
            for uid, _, _, nid in its:
                M.kind[uid] = r.names[nid - 1]
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}
    gx = collections.defaultdict(lambda: collections.defaultdict(list))
    ever = set()
    for i in range(1, len(r.rows)):
        for u, (sg, _) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                sp, sd, h = out_segs[sg]
                gx[i][(sp.unit, sd)].append((in_segs[o[0]][2], h))
                ever.add((sp.unit, sd))

    known = set()
    learned_at = None
    by_unit = {sp.unit: sp for sp in sps}
    game_x = {}
    M.load(T.items(r.rows[0]))

    for i in range(1, len(r.rows)):
        now = r.ticks[i]
        learning = known != ever
        if learning:
            M.load(T.items(r.rows[i - 1]))
        if not learning and learned_at is None:
            learned_at = i
            M.load(T.items(r.rows[i - 1]))
            for sp in sps:
                sp.log = []
            game_x.clear()
        gn = W[i]
        M.game_next = gn
        # Record pre-step ps tails for CandSplitter ps_moved check
        for sp in sps:
            if sp.out_prio is not None:
                for sd in (0, 1):
                    ps = sp.outs[sp.out_prio][sd]
                    sp._tick_ps_prev_tail[(sd, now)] = ps.items[-1][0] if ps and ps.items else None

        done = set()
        # Step output segments first so ps_moved and pp_tail reflect this tick (matching static_order downstream-first!)
        for s in order:
            if s.id in done:
                continue
            if s.end == "split":
                sp, _, sd = s.split
                # Update ps_moved once outs of sp have stepped
                if sp.out_prio is not None and (sd, now) not in sp._tick_ps_moved:
                    ps = sp.outs[sp.out_prio][sd]
                    pt = sp._tick_ps_prev_tail.get((sd, now))
                    ct = ps.items[-1][0] if ps and ps.items else None
                    sp._tick_ps_moved[(sd, now)] = (pt is not None and ct is not None and ct < pt)
                f = sp.first_input(sd, M)
                for hh in (f, 1 - f):
                    x = sp.ins[hh][sd]
                    if x is not None and x.id not in done:
                        done.add(x.id)
                        M.step_seg(x, now, gn)
                continue
            done.add(s.id)
            M.step_seg(s, now, gn)

        have = set()
        for s in M.segs.values():
            s.items.sort()
            for it in s.items:
                have.add(it[1])
        if learning:
            for (unit, sd), xs in gx[i].items():
                if len(xs) == 1:
                    sp = by_unit[unit]
                    sp.last_in[sd], sp.out_turn[sd] = xs[0][0], 1 - xs[0][1]
                    known.add((unit, sd))
        else:
            for u, (sg, _) in gn.items():
                o = W[i - 1].get(u)
                if o and o[0] != sg and sg in out_segs:
                    sp, sd, h = out_segs[sg]
                    game_x[(u, sp.unit)] = (now, sp.unit, sd, h)
        prev = W[i - 1]
        for u, (sg, p) in gn.items():
            if u not in prev and u not in have:
                M.segs[sg].items.append([p, u, -1])
                M.segs[sg].items.sort()

    mx = {(uid, sp.unit): (t, sp.unit, sd, oh) for sp in sps for t, sd, ih, oh, uid in sp.log}
    common = set(game_x) & set(mx)
    out_ok = sum(1 for k in common if game_x[k][3] == mx[k][3])
    tick_ok = sum(1 for k in common if game_x[k][0] == mx[k][0] and game_x[k][3] == mx[k][3])
    return tick_ok, out_ok, len(common)


# -------------------- (b) Extra-Step Evaluator --------------------

def eval_extra_step(rec_path: pathlib.Path):
    r = det.load(rec_path)
    T = topo.Topo(r)
    M = model.Model(T)
    sps = predict.wire(T, M)
    W = T.where()
    out_segs = {sp.outs[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.outs[h][sd] is not None}
    in_segs = {sp.ins[h][sd].id: (sp, sd, h) for sp in sps for h in (0, 1) for sd in (0, 1) if sp.ins[h][sd] is not None}

    prev = T.items(r.rows[0])
    lw = {sg: (0 if prev.get(sg) else -1) for sg in M.segs}
    act_side = [(sp.unit, sd) for sp in sps for sd in (0, 1) if any(prev.get(sp.ins[h][sd].id) for h in (0, 1) if sp.ins[h][sd])]
    sp_by_u = {sp.unit: sp for sp in sps}

    all_cross = 0
    nonempty_ex = 0
    sink_empty = sink_ex = 0
    empty_split = extra_true = 0
    hit_always0 = hit_oth_non = hit_lw = hit_side_sap = 0

    for i in range(1, len(r.rows)):
        cur = T.items(r.rows[i])
        pos_side = {k: idx for idx, k in enumerate(act_side)}
        for u, (sg, pos) in W[i].items():
            o = W[i - 1].get(u)
            if o and o[0] != sg and sg in out_segs and o[0] in in_segs:
                all_cross += 1
                seg = M.segs[sg]
                entry_spd = r.lanes[T.segs[sg].lanes[-1] - 1][10]
                up_sp, up_sd, _ = out_segs[sg]
                exp_p = seg.length - 51 + (o[1] - entry_spd)
                ex = (pos == exp_p - entry_spd)
                if len(prev.get(sg, [])) > 0:
                    if ex:
                        nonempty_ex += 1
                    continue
                if seg.end != "split":
                    sink_empty += 1
                    if ex:
                        sink_ex += 1
                    continue

                dn_sp, dn_sd, dn_h = in_segs[sg]
                oth = dn_sp.ins[1 - dn_h][dn_sd]
                oth_non = bool(oth and prev.get(oth.id))
                empty_split += 1
                if ex:
                    extra_true += 1
                if not ex:
                    hit_always0 += 1
                if oth_non == ex:
                    hit_oth_non += 1
                p_lw = oth_non and (lw[oth.id] < lw[o[0]])
                if p_lw == ex:
                    hit_lw += 1
                uk, dk = (up_sp.unit, up_sd), (dn_sp.unit, dn_sd)
                p_sap = oth_non and (uk in pos_side and dk in pos_side and pos_side[dk] < pos_side[uk])
                if p_sap == ex:
                    hit_side_sap += 1

        for sg in M.segs:
            if not prev.get(sg) and cur.get(sg):
                lw[sg] = i
        # Update swap-and-pop side active list
        idx = 0
        while idx < len(act_side):
            uu, sd = act_side[idx]
            sp = sp_by_u[uu]
            if not any(cur.get(sp.ins[h][sd].id) for h in (0, 1) if sp.ins[h][sd]):
                act_side[idx] = act_side[-1]
                act_side.pop()
            else:
                idx += 1
        for sp in sps:
            for sd in (0, 1):
                k = (sp.unit, sd)
                if any(cur.get(sp.ins[h][sd].id) for h in (0, 1) if sp.ins[h][sd]) and k not in act_side:
                    act_side.append(k)
        prev = cur

    return {
        "all_cross": all_cross,
        "nonempty_ex": nonempty_ex,
        "sink_empty": sink_empty,
        "sink_ex": sink_ex,
        "empty_split": empty_split,
        "extra_true": extra_true,
        "always0": hit_always0,
        "oth_non": hit_oth_non,
        "lw": hit_lw,
        "side_sap": hit_side_sap,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-gen", action="store_true", help="Reuse existing heldout/ recordings")
    a = ap.parse_args()

    probes = g3_harness.G3_BASE / "probes"
    recs = g3_harness.G3_BASE / "recs"
    held = g3_harness.G3_BASE / "heldout"

    if not a.skip_gen:
        s = g3_harness.server()
        if not s.alive():
            s.start(fresh=True)
        generate_heldout(s, held)

    a_train = [
        ("tr_yellow_right", probes / "op2_yellow_right.jsonl"),
        ("tr_yellow_left", probes / "op2_yellow_left.jsonl"),
        ("tr_fast_right", probes / "op2_fast_right.jsonl"),
        ("tr_express_right", probes / "op2_express_right.jsonl"),
        ("tr_turbo_right", probes / "op2_turbo_right.jsonl"),
        ("tr_yellow_one_in", probes / "op2_yellow_one_in.jsonl"),
        ("tr_sp_outprio", recs / "sp_outprio.jsonl"),
    ]
    a_test = [(p.stem, p) for p in sorted(held.glob("ho_op_*.jsonl"))]

    print("\n================ (a) OUTPUT PRIORITY: STEP-WISE BLOCKED-PRIO (ALT vs WAIT) ================")
    for split_name, items in [("TRAIN", a_train), ("HELD-OUT", a_test)]:
        agg = {v: [0, 0, 0, 0] for v in ("baseline", "cand_2clause", "cand_refined")}
        print(f"--- {split_name} ---")
        for name, p in items:
            row = []
            for v in ("baseline", "cand_2clause", "cand_refined"):
                ok, tot, fp, fn = eval_outprio_stepwise(p, v)
                agg[v][0] += ok
                agg[v][1] += tot
                agg[v][2] += fp
                agg[v][3] += fn
                row.append(f"{v}={ok}/{tot}({100*ok/max(1,tot):5.2f}%,fp={fp},fn={fn})")
            print(f"  {name:24s}: " + " | ".join(row))
        for v in ("baseline", "cand_2clause", "cand_refined"):
            ok, tot, fp, fn = agg[v]
            print(f"  {split_name} TOTAL {v:13s}: {ok}/{tot} ({100*ok/max(1,tot):.2f}%) FP={fp} FN={fn}")

    print("\n================ (a) OUTPUT PRIORITY: FREE-RUNNING SIMULATION (TICK & OUTPUT) ================")
    for split_name, items in [("TRAIN", a_train), ("HELD-OUT", a_test)]:
        agg = {v: [0, 0, 0] for v in ("baseline", "cand_2clause", "cand_refined")}
        print(f"--- {split_name} ---")
        for name, p in items:
            row = []
            for v in ("baseline", "cand_2clause", "cand_refined"):
                tk, ok, n = eval_outprio_freerun(p, v)
                agg[v][0] += tk
                agg[v][1] += ok
                agg[v][2] += n
                row.append(f"{v}:tick={100*tk/max(1,n):5.2f}%,out={100*ok/max(1,n):5.2f}%({n})")
            print(f"  {name:24s}: " + " | ".join(row))
        for v in ("baseline", "cand_2clause", "cand_refined"):
            tk, ok, n = agg[v]
            print(f"  {split_name} TOTAL {v:13s}: tick={tk}/{n} ({100*tk/max(1,n):.2f}%) | out={ok}/{n} ({100*ok/max(1,n):.2f}%)")

    b_train = [
        ("tr_diamond_yellow", probes / "chain_2x2_diamond.jsonl"),
        ("tr_net4_yellow", probes / "exp4_net_fwd.jsonl"),
        ("tr_net4_fast", probes / "exp4_net_fast.jsonl"),
        ("tr_net4_express", probes / "exp4_net_express.jsonl"),
        ("tr_net4_turbo", probes / "exp4_net_turbo.jsonl"),
        ("tr_net_backed", recs / "net_backed.jsonl"),
        ("tr_net_sparse", recs / "net_sparse.jsonl"),
    ]
    b_test = [(p.stem, p) for p in sorted(held.glob("ho_ex_*.jsonl"))]

    print("\n================ (b) EXTRA STEP: EMPTY SPLITTER-LEADING CROSSINGS ================")
    for split_name, items in [("TRAIN", b_train), ("HELD-OUT", b_test)]:
        agg = collections.Counter()
        print(f"--- {split_name} ---")
        for name, p in items:
            st = eval_extra_step(p)
            for k, v in st.items():
                agg[k] += v
            es = st["empty_split"]
            print(
                f"  {name:24s}: all={st['all_cross']:4d} non_ex={st['nonempty_ex']} sink_e={st['sink_empty']}(ex={st['sink_ex']}) "
                f"| sp_empty={es:3d}(ex={st['extra_true']:2d}) | always0={100*st['always0']/max(1,es):5.1f}% "
                f"oth_non={100*st['oth_non']/max(1,es):5.1f}% lw={100*st['lw']/max(1,es):5.1f}% side_sap={100*st['side_sap']/max(1,es):5.1f}%"
            )
        es = agg["empty_split"]
        print(
            f"  {split_name} TOTAL: all={agg['all_cross']} non_ex={agg['nonempty_ex']} sink_e={agg['sink_empty']}(ex={agg['sink_ex']}) "
            f"sp_empty={es}(ex={agg['extra_true']}, {100*agg['extra_true']/max(1,es):.1f}%) | "
            f"always0={agg['always0']}/{es}({100*agg['always0']/max(1,es):.1f}%) "
            f"oth_non={agg['oth_non']}/{es}({100*agg['oth_non']/max(1,es):.1f}%) "
            f"lw={agg['lw']}/{es}({100*agg['lw']/max(1,es):.1f}%) "
            f"side_sap={agg['side_sap']}/{es}({100*agg['side_sap']/max(1,es):.1f}%)"
        )


if __name__ == "__main__":
    main()
