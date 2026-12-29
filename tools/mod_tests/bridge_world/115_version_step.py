# Bridge test slice 115_version_step.py
# A save of bridge 0.3.3, the last one published before 0.3.4, made while a chunk, a map picture, a search, the far view and a blueprint's upload were half done,
# opened by the bridge as it is now (session.lua on_configuration_changed): the half-done work is gone, nothing fails in the
# ticks after it, a client gets everything afresh; what was explored, the character, its undo list and the switches stay.

fresh_world()
vs_version = json.loads((MOD / "info.json").read_text(encoding="utf-8"))["version"]
check([int(v) for v in vs_version.split(".")] > [0, 3, 3],
      f"the version is above 0.3.3's, or its half-done work would be taken over as it is: {vs_version}")
VS_HELLO = {"t": "hello", "v": 1, "w": 1, "z": 1, "lv": 1, "lod": 1, "dc": 1, "cx": 1, "tv": 1, "sk": 1, "skn": 1, "smk": 1, "spks": 1, "ha": 1,
            "mst": 1, "fzc": 1}


def vs_run(n, port=CLIENT_PORT):
    tick(n)
    return take_by_port().get(port, [])


# The world as 0.3.3 left it. (Its hello knew none of the newer flags.)
vs_asm = spawn("assembling-machine-1", 10.5, 10.5, force="player")
vs_tree = spawn("tree-01", 6.5, 6.5)
send({"t": "hello", "v": 1, "sid": "vs-old", "w": 1, "z": 1, "lv": 1, "lod": 1, "dc": 1})
vs_first = {m["t"] for m in vs_run(120)}
send({"t": "hello", "v": 1, "sid": "vs-old", "w": 1, "z": 1, "lv": 1, "lod": 1, "dc": 1})  # (heard just now, so the other port is another client)
send({"t": "hello", "v": 1, "sid": "vs-second", "w": 1}, port=PORT_B)
tick(10)
vs_me = g.storage.f3d.puppet
vs_unit = vs_me.unit_number
vs_me.get_main_inventory().insert(lua.table_from({"name": "iron-gear-wheel", "count": 30}))
send({"t": "qb_set", "i": 1, "item": "transport-belt"})
send({"t": "sub", "c": [[0, 0], [1, 0]]})
send({"t": "decon", "i": 0, "x1": fixed(5), "y1": fixed(5), "x2": fixed(8), "y2": fixed(8)})
vs_undo = of_type(vs_run(3), "hist")
check(len(vs_undo) == 1 and vs_tree.to_be_deconstructed(), f"(a tree is marked, and can be undone: {vs_undo})")
for vs_words in ("stickers off", "shots_radius 128"):
    F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": vs_words}))
vs_quickbar, vs_save_id = to_json(g.storage.f3d.quickbar), g.storage.f3d.save_id

# What 0.3.3 didn't write is not there, and its work is half done, in its shapes.
VS_NEWER = """area_jobs area_turn blast_tiles blast_whole blasts clear client_pick crp crp_due crp_job crp_on crp_q crp_wait frost goal goal_at gone
grids ground_new hull hull_at hull_said look_far look_near look_turn looks mst mst_left mst_power mst_slow mst_turn mst_worms perm_said
research_first smk_all smk_ld smk_w spks stuck tag tile_refused trail tree_ask tree_far tree_job tree_near tree_next tree_rest tree_sums tree_turn unc
unc_at wr_from""".split()
VS_NEWER_TABLES = ("f3d_banned", "f3d_crash_site", "f3d_deleted_by", "f3d_ending", "f3d_explore_late", "f3d_flares", "f3d_intro",
                   "f3d_lod_top", "f3d_muted", "f3d_said")
for vs_state in (g.storage.f3d, g.storage.f3d_extra[PORT_B]):
    for vs_key in VS_NEWER:
        vs_state[vs_key] = None
    for vs_key in ("cx", "tv", "sk", "skn", "smk", "spks", "ha", "mst", "fzc", "pm", "rl"):
        vs_state.client[vs_key] = None
for vs_key in VS_NEWER_TABLES:
    g.storage[vs_key] = None
F.charted, F.chart_asked, F.generate_requests = lua.table_from({}), lua.table_from({}), lua.table_from({})
lua.execute("""
local s, t, second = storage.f3d, game.tick, storage.f3d_extra[%d]
s.explored = { [1] = { [3] = { [3] = true } } }
second.explored = { [1] = { [-3] = { [3] = true } } }
s.snap = { k = "0,0", cx = 0, cy = 0, step = 1, strips = 4, count = 200, n = 200, si = 1, rev = 7, records = { "[1,2,3]" }, tiles = { 1, 512 }, text = true }
s.queue, s.queued = { "1,0" }, { ["1,0"] = true }
s.map = { queue = { { 1, 1, 0 }, { 2, 1, 1 } }, head = 1, res = 4, si = 1,
  job = { cx = 0, cy = 0, step = 2, strips = 4, started = t - 5, count = 200, px = { 1, 2 } } }
s.lod = { queue = { { 2, 2 }, { 3, 2 } }, head = 1, res = 8, si = 1, job = { si = 1, cx = 1, cy = 1, res = 8, step = 1, strips = 2, queued = t - 9 },
  map_job = { si = 1, q = 4, rows = { [0] = {} }, scanned = 900, idx = 1, rev_idx = 1 } }
s.msearch = { key = 1, q = 2, si = 1, text = "iron", ring = 3, i = 2, cells = {}, prod = {}, stops = {}, boxes = 1 }
s.bp_up = { id = 3, n = 4, got = 1, parts = { "0eN" } }
s.techs_job = { names = { "automation" }, block = 1, blocks = 3, sent = 1 }
s.craft_job = { i = 40, list = {}, parts = {} }
s.fp_job = { si = 1, step = 2 }
s.planets_life = { step = 2, n = 3 }
s.hs_stage = 4
second.snap = { k = "0,0", cx = 0, cy = 0, step = 0 }
second.map = { queue = {}, head = 1, res = 16, job = { cx = 0, cy = 0, step = 0 } }
""" % PORT_B)

# The name tag the bridge drew stays, and storage forgot it, as after 0.3.3 had the world in between.
vs_orphans = [t for t in F.texts.values() if t.valid]
check(len(vs_orphans) >= 1, "(a name label is left that nothing in storage knows)")
F.on_load()
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": "0.3.3", "new_version": vs_version}}}, recursive=True))
g.script.active_mods["factorio-3d-bridge"] = vs_version
check(not any(t.valid for t in vs_orphans), "a name label an older bridge forgot is taken away")
VS_JOBS = ("snap", "map", "lod", "msearch", "bp_up", "techs_job", "craft_job", "fp_job", "planets_life", "hs_stage", "client", "sent")
vs_left = [k for k in VS_JOBS if g.storage.f3d[k] is not None]
check(not vs_left, f"nothing half done is left: {vs_left}")
vs_said = [t for t in F.printed.values() if "dropping a client from an older bridge" in t]
check(not vs_said, f"and an older client's state is let go without an error: {vs_said}")
check(not any(len(list(g.storage.f3d[k].keys())) for k in ("subs", "queue", "queued", "outbox")), "nor what waited to be read or sent")
check(not len(list(g.storage.f3d_extra.keys())) and g.storage.f3d_parked["vs-second"].valid, "nor the second client, whose character waits for it")
take_by_port()
check(not vs_run(120), "with nobody connected the next two seconds pass, and nothing is sent")

# The client starts again.
F.commands["f3d-perf"](lua.table_from({"name": "f3d-perf", "parameter": "chart_gate on"}))
send({**VS_HELLO, "sid": "vs-new"})
vs_msgs = vs_run(120)
vs_kinds = {m["t"] for m in vs_msgs}
vs_states = of_type(vs_msgs, "mst")  # (told once, on a change)
vs_once = {str(k) for k, v in g.package.loaded["scripts.session"].BULK_KINDS.items() if not v}
check({"welcome", "protos", "iprotos", "ready"} <= vs_kinds and vs_first & vs_once <= vs_kinds,
      f"the client is told everything again that it was told first: missing {sorted(vs_first & vs_once - vs_kinds)}")
vs_welcome = of_type(vs_msgs, "welcome")[0]
check(vs_welcome["r"] == 1 and vs_welcome["mod"] == vs_version and vs_welcome["sid"] != vs_save_id and "intro" not in vs_welcome
      and g.storage.f3d_crash_site is False,
      f"it is counted from 1, the save has a new name, so no older copies of its chunks are taken, and the world isn't new: {vs_welcome}")
send({"t": "focus", "x": 0, "y": 0, "r": 40})
send({"t": "sub", "c": [[0, 0], [3, 3], [-3, 3], [3, -3]]})
send({"t": "map", "cx1": -1, "cy1": -1, "cx2": 1, "cy2": 1, "res": 4})
send({"t": "lod_sub", "si": 1, "act": "want", "res": 8, "c": [[0, 0]]})
send({"t": "bp_set", "q": 1, "i": 0, "id": 3, "part": 2, "parts": 4, "d": "x"})
check(g.storage.f3d.bp_up.got == 1, "the upload begins anew, not with the part from before")
vs_msgs = vs_run(150)
vs_chunks = {(m["cx"], m["cy"]): "none" if m.get("none") else "tiles" for m in of_type(vs_msgs, "chunk")}
check(vs_chunks.get((0, 0)) == "tiles" and {vs_asm.unit_number} <= {r[0] for m in of_type(vs_msgs, "ents") for r in m["e"]},
      f"a chunk comes whole, with what stands in it: {vs_chunks}")
check(vs_chunks.get((3, 3)) == "tiles" and vs_chunks.get((-3, 3)) == "tiles" and vs_chunks.get((3, -3)) == "none",
      f"what either client had explored is explored, and nothing else: {vs_chunks}")
check({(m["cx"], m["cy"]) for m in of_type(vs_msgs, "chart")} == {(x, y) for x in (-1, 0, 1) for y in (-1, 0, 1)}
      and any(m["n"] > 0 for m in of_type(vs_msgs, "chart") if (m["cx"], m["cy"]) == (0, 0)), "the map's pictures come, with what stands there")
check(of_type(vs_msgs, "lod") and any(vs_asm.unit_number in m["l"][::2] for m in vs_states + of_type(vs_msgs, "mst")),
      "so do the far view, and what a machine does, which 0.3.3 knew nothing of")

# What stays.
check(g.storage.f3d.puppet.unit_number == vs_unit and vs_me.get_main_inventory().get_item_count("iron-gear-wheel") == 30,
      "the client plays the same character, with its things")
check(to_json(g.storage.f3d.quickbar) == vs_quickbar, "its quickbar is as it was")
check(g.storage.f3d_perf.stickers is False and g.storage.f3d_perf_num.shots_radius == 128, "so are the switches set by hand")
send({"t": "undo", "h": vs_undo[0]["h"]})
vs_run(3)
check(not vs_tree.to_be_deconstructed(), "what was marked before can still be undone")

# A planner's drag over a big area (area_jobs.lua, newer than 0.3.3) goes with its client: the next version drops it too.
send({**VS_HELLO, "sid": "vs-new"})
g.package.loaded["scripts.map"].watch_radars(g.game.surfaces[1])
vs_run(30)
send({"t": "decon", "i": 0, "cancel": 0, "x1": fixed(-50), "y1": fixed(-50), "x2": fixed(50), "y2": fixed(50)})
vs_jobs = g.storage.f3d.area_jobs
check(vs_jobs is not None and len(list(vs_jobs.keys())) == 1, "a drag over a big area is still to be done")
vs_planner = vs_jobs[1].stack
F.on_config(lua.table_from({"mod_changes": {"factorio-3d-bridge": {"old_version": vs_version, "new_version": "9.0.0"}}}, recursive=True))
check(g.storage.f3d.area_jobs is None and not vs_planner.valid, "a new version drops it, and the planner it kept in the save")
take_by_port()
check(not vs_run(60) and not vs_tree.to_be_deconstructed(), "and nothing goes on for it")
send({**VS_HELLO, "sid": "vs-newer"})
check(of_type(vs_run(30), "ready"), "a client can start again")
