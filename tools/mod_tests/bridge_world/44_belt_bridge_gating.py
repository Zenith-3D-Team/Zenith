# --- every bridge belt switch on, a plain client: the same reads (belt/all2) ------------------------------------------
# The window test on belt/all2 drew worse with every bridge switch of the everything-on line on and every client switch
# off. Each of those switches is meant to act only for a client whose hello asks (`sp` / `spm` / `spl` for no-read, `vl`
# for grp_nopc / grp_norun, `gs` / `gr` for summaries and group reads), except the schedule itself (`sched`,
# `sched_mach`, `sched_loader`: the bridge's own way of looking at drills, machine chains and loaders, checks in place of
# polls and watches, for every client). One scene (a drill, a machine chain putting on a belt, a filling loader; their
# belts grouped by `grp`), a client whose hello is Zenith's with every client switch off (bs, lg, ss, sxp: no sp, spm,
# spl, vl, gs, gr), run with: every switch off; the capability-gated switches on (grp, grp_sum, grp_read, grp_sum_sched,
# grp_nopc, grp_norun, sched_send, sched_noread, all but the schedule); every switch on. The gated set must give exactly
# the reads (every `sl` lane, tick and ids, and every `pc`) and `bs` blocks of all off (no ss / sv / sb / gs / gr / lg
# beyond the lane groups its `lg` asks for), and with the schedule on the gated switches on top change no read either;
# and (main's sched_plain_reads) with every switch on, the schedule too, the same reads and drift checks as all off.
# Uses slices 34-36's Drill, PutChain, Line (their Lua helpers made again in each fresh world).

GATED = ("grp", "grp_sum", "grp_read", "grp_sum_sched", "grp_nopc", "grp_norun", "sched_send", "sched_noread")
SCHED = ("sched", "sched_mach", "sched_loader")
ALL_BS = GATED + SCHED
GX, GY = 400.5, 400.5


def gate_scene(on, n=1800):
    """Fresh world, switches `on`, the scene, a plain client: [reads [(tick, lane, line-field, ids)], pcs [(tick, ...)],
    bs blocks by key {key: count}, first tick each put was read {uid: tick}, puts [(tick, uid)]]."""
    global ST, SM_ST, ld_lane_lua, sm_lane_lua, drills, chains, lines
    fresh_world()
    ST = g.defines.entity_status
    SM_ST = g.defines.entity_status
    ld_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                           "out[#out + 1] = {it.unique_id, it.position} end return out end")
    sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                           "out[#out + 1] = {it.unique_id, it.position} end return out end")
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    for o in ALL_BS:
        sc_opt(o + (" on" if o in on else " off"))
    Drill.uid, PutChain.uid, Line.uid = 70000, 81000, 120000
    drills = [Drill(GX, GY)]
    chains = [PutChain(GX + 8, GY, 1 / 90)]
    lines = [Line(GX, GY + 8, fill=True)]
    h = {"t": "hello", "v": 1, "sid": "gate", "w": 1, "z": 1, "bl": 1, "bs": 1, "lg": 1, "ss": 1, "sxp": 1}
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(GX), "y": fixed(GY), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    reads, pcs, blocks, first = [], [], {}, {}
    for _ in range(n):
        now = int(g.game.tick) + 1
        for d in drills:
            d.step(now)
        for c in chains:
            c.step(now)
        for ln in lines:
            ln.step(now)
        if now % 100 == 0:
            send(h)
        tick(1)
        t = int(g.game.tick)
        for m in of_type(take(), "bs"):
            for k, v in m.items():
                if k in ("t", "k", "p", "part", "parts", "r", "dg"):
                    continue
                if isinstance(v, list) and v:
                    blocks[k] = blocks.get(k, 0) + 1
            sl, i = m.get("sl", []), 0
            while i + 2 < len(sl):
                cnt = sl[i + 2]
                ids = tuple(sl[i + 3 + 4 * j] for j in range(cnt))
                reads.append((t, sl[i], sl[i + 1], ids))
                for u in ids:
                    first.setdefault(u, t)
                i += 3 + 4 * cnt
            pc = m.get("pc", [])
            if pc:
                pcs.append((t, tuple(pc)))
    puts = [p for d in drills for p in d.puts] + [p for c in chains for p in c.puts] + [p for ln in lines for p in ln.puts]
    by_kind = ([p for d in drills for p in d.puts], [p for c in chains for p in c.puts], [p for ln in lines for p in ln.puts])
    return reads, pcs, blocks, first, puts, by_kind


off = gate_scene(())
gated = gate_scene(GATED)
sched = gate_scene(SCHED)
alls = gate_scene(ALL_BS)
check(len(off[0]) > 50 and len(off[4]) >= 30, f"gating: the scene reads and puts ({len(off[0])} reads, {len(off[4])} puts)")
# The gated switches without the schedule: exactly the reads, drift checks and blocks of all off (`lg`: the hello asks).
check(gated[0] == off[0], f"gating: every gated bridge switch on, a plain client: the same reads ({len(gated[0])} vs {len(off[0])})")
check(gated[1] == off[1], f"gating: ... the same drift checks (pc: {len(gated[1])} vs {len(off[1])})")
gb = {k: v for k, v in gated[2].items() if k != "lg"}
check(gb == off[2], f"gating: ... the same bs blocks but the lane groups the hello's lg asks for ({gated[2]} vs {off[2]})")
for k in ("gs", "gr", "ss", "sv", "sb"):
    check(k not in gated[2], f"gating: no `{k}` for a plain client with the gated switches on ({gated[2].get(k, 0)})")
# With the schedule on, the gated switches on top change no read either (sched_send's ss / sv / sb go to the hello's
# `ss`, nothing goes unread without `sp`, no summaries or group reads without `gs` / `gr`, no quiet lanes without `vl`).
check(alls[0] == sched[0], f"gating: schedule on, the gated switches on top: the same reads ({len(alls[0])} vs {len(sched[0])})")
check(alls[1] == sched[1], f"gating: ... the same drift checks ({len(alls[1])} vs {len(sched[1])})")
for k in ("gs", "gr"):
    check(k not in alls[2], f"gating: no `{k}` for a plain client with every switch on")


def delays(res, kind, end):
    """Ticks from each put of `kind` (0 drills, 1 chains, 2 loaders) to its first read, and the puts never read (the
    last 60 ticks' left out)."""
    first = res[3]
    puts = res[5][kind]
    d = [first[u] - t for t, u in puts if u in first]
    return d, sum(1 for t, u in puts if u not in first and t < end - 60)


end = int(g.game.tick)
mean = lambda xs: sum(xs) / max(1, len(xs))  # noqa: E731
for kind, name in ((0, "drills"), (1, "chains"), (2, "loaders")):
    d0, m0 = delays(off, kind, end)
    d1, m1 = delays(alls, kind, end)
    print(f"  gating, {name}: all off first read {mean(d0):.1f} ticks after the put (max {max(d0, default=0)}), every switch on "
          f"{mean(d1):.1f} (max {max(d1, default=0)}); never read {m0} / {m1}")
    check(m1 == 0, f"gating: every switch on, a plain client: every {name[:-1]} put read ({m1} never)")
# (sched_plain_reads, main: the schedule only looks on for a plain client: every read as with every switch off.)
check(alls[0] == off[0], f"gating: every bridge switch on, the schedule too, a plain client: the same reads ({len(alls[0])} vs {len(off[0])})")
check(alls[1] == off[1], f"gating: ... the same drift checks ({len(alls[1])} vs {len(off[1])})")
print(f"  gating: sl reads all off {len(off[0])}, gated {len(gated[0])}, schedule {len(sched[0])}, every switch on {len(alls[0])}")
