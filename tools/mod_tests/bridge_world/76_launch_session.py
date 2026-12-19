# Bridge test slice 76_launch_session.py
# Launch-session overrides (launch_session.lua): the belt v1 launch file's `/f3d-bs launch <k> <v>` and
# `/f3d-perf launch <k> <v>` last only until the next `launch reset` (sent by Zenith at every join), so a world
# loaded later with the normal start runs as before the launcher; the player's own console choices persist.

fresh_world()


def ls_bs(param):
    F.commands["f3d-bs"](lua.table_from({"name": "f3d-bs", "parameter": param}))


def ls_perf(param):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": param}))


def ls_raw(store, key):
    t = g.storage[store]
    return None if t is None else t[key]


ls_opts = g.package.loaded["scripts.belt_sim_options"]
ls_perf_mod = g.package.loaded["scripts.perf"]

# 1. Reset with nothing recorded is a no-op.
ls_bs("launch reset")
ls_perf("launch reset")
check(g.storage.f3d_bs is None and g.storage.f3d_bs_launch is None, "launch: bs reset with nothing recorded is a no-op")
check(g.storage.f3d_perf is None and g.storage.f3d_perf_launch is None, "launch: perf reset with nothing recorded is a no-op")

# 2. The belt v1 launch file turns the default-on 0.3.3 keys off for its session; a key the player set off by console
# beforehand stays off after the reset.
ls_opts.read_options()
check(ls_opts.exp("cert_sched_034") is True and bool(ls_perf_mod.exp("obs_cache_034")) is True,
      "launch: the 0.3.3 optimizations are on by default")
ls_bs("anchor_034 off")  # the player's own choice, saved
ls_perf("map_inval_034 off")
ls_bs("launch opt_034_master off")
ls_bs("launch cert_sched_034 off")
ls_bs("launch anchor_034 off")
ls_perf("launch opt_034_master off")
ls_perf("launch obs_cache_034 off")
ls_perf("launch map_inval_034 off")
ls_opts.read_options()
check(ls_opts.exp("cert_sched_034") is False, "launch: bs launch pairs take effect")
check(bool(ls_perf_mod.on("obs_cache_034")) is False and bool(ls_perf_mod.on("opt_034_master")) is False,
      "launch: perf launch pairs take effect")
# A second launch of the same key (no reset between) keeps the first prior.
ls_bs("launch cert_sched_034 off")
ls_bs("launch reset")
ls_perf("launch reset")
ls_opts.read_options()
check(ls_raw("f3d_bs", "opt_034_master") is None and ls_raw("f3d_bs", "cert_sched_034") is None,
      "launch: reset puts default-on bs keys back to default")
check(ls_opts.O.opt_034_master == ls_opts.OPTIONS.opt_034_master and ls_opts.exp("cert_sched_034") is True,
      "launch: after reset the bs optimizations are on again (the defaults)")
check(ls_raw("f3d_bs", "anchor_034") is False, "launch: a bs key the player set off before stays off after reset")
check(ls_raw("f3d_perf", "obs_cache_034") is None and bool(ls_perf_mod.on("obs_cache_034")) is True,
      "launch: reset puts a default-on perf key back")
check(ls_raw("f3d_perf", "opt_034_master") is None and bool(ls_perf_mod.exp("obs_cache_034")) is True,
      "launch: perf master back to default, optimizations on after reset")
check(ls_raw("f3d_perf", "map_inval_034") is False, "launch: a perf key the player set off before stays off after reset")
check(g.storage.f3d_bs_launch is None and g.storage.f3d_perf_launch is None, "launch: reset forgets the records")

# 3. A console change while overridden wins over the recorded prior.
ls_bs("launch split_evid_034 off")
ls_bs("split_evid_034 on")  # player's choice during the session
ls_bs("launch lane_wake_034 off")
ls_bs("lane_wake_034 off")  # player keeps it off deliberately
ls_perf("launch lod_opt_034 off")
ls_perf("lod_opt_034 off")
ls_bs("launch reset")
ls_perf("launch reset")
check(ls_raw("f3d_bs", "split_evid_034") is True, "launch: console change during override (on) survives reset")
check(ls_raw("f3d_bs", "lane_wake_034") is False, "launch: console change during override (off) survives reset")
check(ls_raw("f3d_perf", "lod_opt_034") is False, "launch: perf console change during override survives reset")

# 4. Unknown keys refused softly, nothing recorded; plain commands unaffected by `launch` parsing.
ls_bs("launch no_such_key on")
ls_perf("launch no_such_key on")
check(g.storage.f3d_bs_launch is None and g.storage.f3d_perf_launch is None, "launch: unknown key records nothing")
ls_bs("launch reset")
check(ls_raw("f3d_bs", "split_evid_034") is True and ls_raw("f3d_bs", "anchor_034") is False,
      "launch: a second reset changes nothing")
