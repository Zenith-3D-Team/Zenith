# --- the schedule and a client that doesn't predict (`/f3d-bs sched_plain_reads`, belt_sim_sched.lua) ---------------
# The bridge's schedule (sched, sched_mach, sched_loader) took drills, machine chains and loaders off the polls and the
# belt watch for every client, so a client that doesn't predict them itself saw their puts later (a window test:
# drill-line 97.81% drawn / 1.55% phantoms -> 95.42% / 5.44%; the fake scene of belt/all2's slice 42: a loader's puts
# read up to 40 ticks after the put instead of 10, a chain's first put never read). Now it only looks on for such a
# client: one scene (a drill, a machine chain putting on a belt, a filling loader), run with every switch off and every
# switch on, for a client whose hello is plain (no ss), one that asks for the schedule (ss: looked on, sent ss / sv /
# sb), and ones that say they predict one kind (sp, spm, spl: only that kind taken off the polls). The plain client's
# `sl` reads (lane, tick, ids), drift checks (pc) and `bs` blocks must be exactly all off's, each put read no later;
# `sched_plain_reads off` gives the old reads back. Uses slices 34-36's Drill, PutChain, Line (their Lua helpers made
# again in each fresh world), and the put log (`/f3d-bs put_log`, belt_sim_putlog.lua) is checked against the scene.

PR_SW = ("sched", "sched_mach", "sched_loader", "sched_send")
PR_X, PR_Y = 400.5, 400.5
PR_HELLO = {"t": "hello", "v": 1, "sid": "plain", "w": 1, "z": 1, "bl": 1, "bs": 1}
PR_COUNTS = ("sched_checks", "sched_arms", "sched_polls_skipped", "sched_mach_polls_skipped", "sched_watch_skipped",
             "sched_loader_watch_skipped", "sm_checks", "sm_seek_read", "sld_hit", "sched_hit", "sm_hit")


def pr_scene(on, extra=None, n=1800, plain_reads=True, put_log=True, observe=True):
    """Fresh world, switches `on`, the scene, a client with hello PR_HELLO + extra. Returns a dict: reads [(tick, lane,
    tick field, ids)], pcs [(tick, pc)], blocks {key: count}, first {uid: the read tick of its first sl}, puts by kind ([drill],
    [chain], [loader] of (tick, uid)), counts (deltas), putlog (the put log's report or None)."""
    global ST, SM_ST, ld_lane_lua, sm_lane_lua
    fresh_world()
    ST = SM_ST = g.defines.entity_status
    ld_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                           "out[#out + 1] = {it.unique_id, it.position} end return out end")
    sm_lane_lua = lua.eval("function(e, ln) local out = {} for _, it in ipairs(e.get_transport_line(ln).get_detailed_contents()) do "
                           "out[#out + 1] = {it.unique_id, it.position} end return out end")
    g.settings["global"]["f3d-detail-interval"] = lua.table_from({"value": 6})
    g.settings["global"]["f3d-detail-radius"] = lua.table_from({"value": 64})
    for o in PR_SW:
        sc_opt(o + (" on" if o in on else " off"))
    sc_opt("mach_anchor off")
    sc_opt("sched_noread off")
    sc_opt("sched_observe " + ("on" if observe else "off"))
    sc_opt("sched_plain_reads " + ("on" if plain_reads else "off"))
    sc_opt("put_log " + ("on" if put_log else "off"))
    # (One sequence of unique ids for the three, as the game's: the put log counts an id above every one seen as new.)
    uid = 70000
    drills = [Drill(PR_X, PR_Y)]
    chains = [PutChain(PR_X + 8, PR_Y, 1 / 90)]
    lns = [Line(PR_X, PR_Y + 8, fill=True)]
    h = {**PR_HELLO, **(extra or {})}
    send({**h, "w": 0})
    send({"t": "focus", "x": fixed(PR_X), "y": fixed(PR_Y), "r": 64})
    send({"t": "bfar", "r": 0, "n": 48, "m": 0})
    bsm = g.package.loaded["scripts.belt_sim"]
    c0 = {k: int(bsm.counts[k] or 0) for k in PR_COUNTS}
    reads, pcs, blocks, first = [], [], {}, {}
    for _ in range(n):
        now = int(g.game.tick) + 1
        for obj in (*drills, *chains, *lns):
            cls = type(obj)
            cls.uid = uid
            obj.step(now)
            uid = cls.uid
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
                    first.setdefault(u, int(sl[i + 1]))
                i += 3 + 4 * cnt
            pc = m.get("pc", [])
            if pc:
                pcs.append((t, tuple(pc)))
    counts = {k: int(bsm.counts[k] or 0) - c0[k] for k in PR_COUNTS}
    log = None
    if put_log:
        log = json.loads(str(bsm.option_command("putlog")[1]))
    return {"reads": reads, "pcs": pcs, "blocks": blocks, "first": first, "counts": counts, "putlog": log,
            "puts": ([p for d in drills for p in d.puts], [p for c in chains for p in c.puts], [p for x in lns for p in x.puts])}


PR_END = None


def pr_delays(res, kind):
    """Each put's ticks to its first sl read {uid: ticks} and the puts never read (the last 60 ticks' left out)."""
    d, never = {}, []
    for t, u in res["puts"][kind]:
        if u in res["first"]:
            d[u] = res["first"][u] - t
        elif t < PR_END - 60:
            never.append(u)
    return d, never


PR_KINDS = ((0, "drill"), (1, "chain"), (2, "loader"))


def pr_table(label, res, base=None):
    rows = []
    for kind, name in PR_KINDS:
        d, never = pr_delays(res, kind)
        v = sorted(d.values())
        mean = sum(v) / max(1, len(v))
        rows.append(f"{name} {len(v)} read, mean {mean:.1f}, max {max(v, default=0)}, never {len(never)}")
    print(f"  plain reads, {label}: " + "; ".join(rows))


pr_off = pr_scene(())
PR_END = int(g.game.tick)
check(len(pr_off["reads"]) > 50 and all(len(p) >= 8 for p in pr_off["puts"]),
      f"plain reads: the scene reads and puts ({len(pr_off['reads'])} reads, puts {[len(p) for p in pr_off['puts']]})")
pr_table("every switch off", pr_off)

# 1. A plain hello (no ss), every switch on: nothing armed, the reads, drift checks and blocks exactly all off's.
pr_plain = pr_scene(PR_SW)
pr_table("every switch on, plain hello", pr_plain)
check(pr_plain["reads"] == pr_off["reads"], f"plain reads: every switch on, a plain client: the same sl reads, lane, tick and ids ({len(pr_plain['reads'])} vs {len(pr_off['reads'])})")
check(pr_plain["pcs"] == pr_off["pcs"], f"plain reads: ... the same drift checks (pc {len(pr_plain['pcs'])} vs {len(pr_off['pcs'])})")
check(pr_plain["blocks"] == pr_off["blocks"], f"plain reads: ... the same bs blocks ({pr_plain['blocks']} vs {pr_off['blocks']})")
check(pr_plain["counts"]["sched_arms"] == 0 and pr_plain["counts"]["sched_checks"] == 0,
      f"plain reads: ... nothing armed, no check of the schedule's own: it costs nothing ({pr_plain['counts']})")
for kind, name in PR_KINDS:
    d0, n0 = pr_delays(pr_off, kind)
    d1, n1 = pr_delays(pr_plain, kind)
    check(d1 == d0 and n1 == n0, f"plain reads: ... every {name} put read on the same tick as all off")

# 2. A hello with ss (Zenith's today): looked on, sent ss / sv / sb; the reads and drift checks still all off's.
pr_ss = pr_scene(PR_SW, {"ss": 1})
pr_table("every switch on, hello ss", pr_ss)
check(pr_ss["reads"] == pr_off["reads"], f"plain reads: hello ss (observing): the same sl reads ({len(pr_ss['reads'])} vs {len(pr_off['reads'])})")
check(pr_ss["pcs"] == pr_off["pcs"], f"plain reads: ... the same drift checks (pc {len(pr_ss['pcs'])} vs {len(pr_off['pcs'])})")
pr_ssb = {k: v for k, v in pr_ss["blocks"].items() if k not in ("ss", "sv", "sb")}
check(pr_ssb == pr_off["blocks"], f"plain reads: ... the same bs blocks but ss / sv / sb ({pr_ss['blocks']} vs {pr_off['blocks']})")
check(pr_ss["blocks"].get("ss", 0) > 0 and pr_ss["blocks"].get("sv", 0) > 0, f"plain reads: ... and it is sent the schedule ({pr_ss['blocks']})")
pc_ss = pr_ss["counts"]
check(pc_ss["sched_hit"] > 0 and pc_ss["sm_hit"] > 0 and pc_ss["sld_hit"] > 0,
      f"plain reads: ... the schedule still learns every kind and counts its hits ({pc_ss})")
check(pc_ss["sched_polls_skipped"] == 0 and pc_ss["sched_mach_polls_skipped"] == 0 and pc_ss["sched_watch_skipped"] == 0
      and pc_ss["sched_loader_watch_skipped"] == 0, f"plain reads: ... and takes nothing off the polls or the watch ({pc_ss})")
print(f"  plain reads: observing (hello ss) costs the schedule's own checks: {pc_ss['sched_checks']} checks in "
      f"{len(pr_ss['reads'])} reads' time")

# 2b. Default sched_observe=false: a Belt v1 hello (`ss: 1` without `sp`/`spm`/`spl`) incurs zero ss/sv/sb and zero checks.
pr_v1 = pr_scene(PR_SW, {"ss": 1}, observe=False)
check(pr_v1["reads"] == pr_off["reads"], "plain reads: sched_observe=false, hello ss (no sp): reads identical to all off")
check(pr_v1["counts"]["sched_checks"] == 0 and pr_v1["counts"]["sched_arms"] == 0,
      f"plain reads: sched_observe=false, hello ss (no sp): zero schedule overhead ({pr_v1['counts']})")
for k in ("ss", "sv", "sb"):
    check(pr_v1["blocks"].get(k, 0) == 0, f"plain reads: sched_observe=false, hello ss (no sp): no {k} sent")

# 3. A client that predicts one kind: only that kind taken off the polls / watch.
pr_sp = pr_scene(PR_SW, {"ss": 1, "sp": 1})
pr_spm = pr_scene(PR_SW, {"ss": 1, "spm": 1})
pr_spl = pr_scene(PR_SW, {"ss": 1, "spl": 1})
for res, name in ((pr_sp, "sp"), (pr_spm, "spm"), (pr_spl, "spl")):
    pr_table(f"every switch on, hello ss + {name}", res)
c = pr_sp["counts"]
check(c["sched_polls_skipped"] > 0 and c["sched_mach_polls_skipped"] == 0 and c["sched_loader_watch_skipped"] == 0,
      f"plain reads: hello sp: the drill retired, the chain and the loader not ({c})")
c = pr_spm["counts"]
check(c["sched_mach_polls_skipped"] > 0 and c["sched_polls_skipped"] == 0 and c["sched_watch_skipped"] == 0
      and c["sched_loader_watch_skipped"] == 0, f"plain reads: hello spm: the chain retired, the drill and the loader not ({c})")
c = pr_spl["counts"]
check(c["sched_loader_watch_skipped"] > 0 and c["sched_polls_skipped"] == 0 and c["sched_mach_polls_skipped"] == 0,
      f"plain reads: hello spl: the loader retired, the drill and the chain not ({c})")
for kind, name in PR_KINDS:
    res = (pr_sp, pr_spm, pr_spl)[kind]
    _, never = pr_delays(res, kind)
    check(never == [], f"plain reads: a client predicting {name}s: every {name} put still read ({never} never)")
# (The machine chain's first event a seek finds: read now, as any other; before, never.)
_, sm_never = pr_delays(pr_spm, 1)
check(pr_spm["counts"]["sm_seek_read"] >= 1 and sm_never == [],
      f"plain reads: hello spm: the chain's first put, found while seeking, read ({pr_spm['counts']['sm_seek_read']} seek reads)")

# 4. sched_plain_reads off: as before, every client's sources retired whatever its hello (the old reads).
pr_old = pr_scene(PR_SW, plain_reads=False)
pr_table("every switch on, plain hello, sched_plain_reads off (before)", pr_old)
c = pr_old["counts"]
check(c["sched_polls_skipped"] > 0 and c["sched_mach_polls_skipped"] > 0 and c["sched_loader_watch_skipped"] > 0,
      f"plain reads: sched_plain_reads off: every kind retired for a plain client, as before ({c})")
check(pr_old["reads"] != pr_off["reads"], f"plain reads: sched_plain_reads off: the old reads ({len(pr_old['reads'])} vs all off's {len(pr_off['reads'])})")
_, old_never = pr_delays(pr_old, 1)
check(len(old_never) == 1 and pr_old["counts"]["sm_seek_read"] == 0,
      f"plain reads: sched_plain_reads off: the chain's first put never read, as before ({old_never})")
d0, _ = pr_delays(pr_off, 2)
d1, _ = pr_delays(pr_old, 2)
check(max(d1.values(), default=0) > max(d0.values(), default=0),
      f"plain reads: sched_plain_reads off: a loader's puts read later than all off, as before (max {max(d1.values(), default=0)} vs {max(d0.values(), default=0)})")

# 5. The put log (`/f3d-bs put_log`): its count of puts and latencies by kind match the scene's own; it changes no read.
pl = pr_off["putlog"]
for kind, name, pk in ((0, "drill", "1"), (1, "chain", "4"), (2, "loader", "2")):
    d, never = pr_delays(pr_off, kind)
    got = pl.get(pk) or {}
    v = sorted(d.values())
    want_p50, want_mean = (v[(len(v) - 1) // 2] if v else -1), sum(v) / max(1, len(v))
    # (The put log also has the last ticks' puts whose read hadn't been sent yet when the scene stopped.)
    check(len(d) <= got.get("read", 0) <= len(d) + 4 and got.get("never", -1) == len(never)
          and abs(got.get("mean", -9) - want_mean) < 0.25,
          f"put log: {name} puts read {got.get('read')} (scene {len(d)}), never {got.get('never')} (scene {len(never)}), "
          f"mean latency {got.get('mean', -1):.2f} (scene {want_mean:.2f}), p50 {got.get('p50')} (scene {want_p50})")
pr_nolog = pr_scene((), put_log=False)
check(pr_nolog["reads"] == pr_off["reads"] and pr_nolog["blocks"] == pr_off["blocks"],
      "put log: on or off, the same reads and blocks (it only reads the game)")
for name in ("sched_observe", "mach_anchor", "sched_noread", "sched_plain_reads", "put_log", "sched", "sched_mach", "sched_loader", "sched_send"):
    sc_opt(name + " default")
