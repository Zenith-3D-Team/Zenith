extends SceneTree
## (belt-all) Every new belt switch on at once, both twins (belt_sim.gd and BeltSimNative): a smoke test, not a proof.
## The recorded small scene (tests/data/belt_sim_small.json: straight belts, curves, undergrounds, a side-load and two
## splitters) replayed with the walk, the side-load rule and limit, the splitters' state (belt/walk), group summaries,
## lines as groups, verified lane reads and whole group reads (belt/p7-verify), predicted drill puts with the checks
## placing them (belt/p3-predict, belt/p8-noread) and a machine chain's predicted take and put back (belt/p5-mach-client)
## all on together, with the bridge's crossing hints and splitter reads every 6 ticks (main's), a correction (a lane
## read moved by a step) now and then, and the item change list's `gone_why` (belt/p9-ease). Checks: no crash or
## script error, the twins equal every tick (items, change lists, verify counters), no item on the belts twice, and
## every item that left the belts is in the change list's `gone` (nothing goes silently). Then the Belt verification
## section's live switches: each set live and taken by a belt job (the menu's boxes themselves: debug_menu_tools_test).
## The draw side's ease and keep (belt/p9-ease) are only toggled here (their own test: belt_verify_ease_test).
## Exits 1 on a failure.
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_all_switches_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltLattice := preload("res://scripts/world/belt_lattice.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const SwitchesScript := preload("res://scripts/switches.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")
const Switches := preload("res://scripts/switches.gd")
const Replay := preload("res://tests/belt_sim_replay.gd")
const REC := "res://tests/data/belt_sim_small.json"
const P0 := BeltSim.PRED_UID0
const CHANGE_KEYS := ["uid", "item", "stack", "key", "pos", "tick", "gone", "gone_tick", "gone_at", "gone_why", "mismatch"]
## The C++ twin's switches set on (instance properties there; BeltSim's statics set apart).
const NAT_ON := ["gap_walk", "side_rule", "side_limit", "split_state", "walk_fix", "verify_summary", "verify_lane", "verify_groups",
	"verify_stats_on", "pred_sv_place", "drop_hold", "walk_handover"]
const G1A_SIM_PROPS := ["read_age_safe", "pull_fill", "split_balance"]
const G1A_DRAW_PROPS := ["ask_starving_splitters", "cut_guard"]
const G1A_LIVE_IDS := ["read_age_safe", "pull_fill", "split_balance", "cut_guard"]
const G3_DRAW_PROPS := ["sim_no_bre", "cap_fast"]
const G3_MV_PROPS := ["dirty_range"]
const G3_LIVE_IDS := ["sim_no_bre", "cap_fast", "mv_dirty_range"]
const G4_SIM_PROPS := ["hand_dedup", "verify_hand", "split_quiet"]
const G4_LIVE_IDS := ["hand_dedup", "verify_hand", "drill_drift", "split_quiet"]
const G1_ROOT_SIM_PROPS := ["split_pack_fix", "packed_stabilize"]
const G1_ROOT_LIVE_IDS := ["split_pack_fix", "packed_stabilize"]

var gd: RefCounted
var nat: RefCounted
var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func both(method: String, args: Array = []) -> void:
	gd.callv(method, args)
	nat.callv(method, args)


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative"):
		printerr("FAIL: the C++ library (BeltSimNative) isn't loaded")
		quit(1)
		return
	var props := {}
	for p: Dictionary in ClassDB.class_get_property_list("BeltSimNative"):
		props[str(p.get("name", ""))] = true
	var missing: Array = []
	for n: String in NAT_ON:
		if not props.has(n):
			missing.append(n)
	for m: String in ["pred_put_at", "pred_take_at", "add_claim", "load_group", "loader_set", "pred_take_sure", "take_exact_gre"]:
		if not ClassDB.class_has_method("BeltSimNative", m):
			missing.append(m)
	for np: String in ["verify_exact", "exact_gre"]:
		if not props.has(np):
			missing.append(np)
	var draw_props := {}
	for p: Dictionary in ClassDB.class_get_property_list("BeltDrawNative", true):
		draw_props[str(p.get("name", ""))] = true
	if not draw_props.has("walk_handover"):
		missing.append("BeltDrawNative.walk_handover")
	if not missing.is_empty():
		printerr("FAIL: the C++ library lacks %s: rebuild it (client/native/belt_sim/build.bat)" % [missing])
		quit(1)
		return
	var keep := [BeltSim.gap_walk, BeltSim.side_rule, BeltSim.side_limit, BeltSim.split_state, BeltSim.walk_fix, BeltSim.drop_hold,
		BeltSim.pred_sv_place]
	_replay()
	_adopt_case()
	_take_case()
	_walk_put_case()
	_loader_case()
	_exact_verify_case()
	BeltSim.gap_walk = keep[0]
	BeltSim.side_rule = keep[1]
	BeltSim.side_limit = keep[2]
	BeltSim.split_state = keep[3]
	BeltSim.walk_fix = keep[4]
	BeltSim.drop_hold = keep[5]
	BeltSim.pred_sv_place = keep[6]
	_menu()
	_g1a_switches()
	_g1_root_switches()
	_g3_switches()
	_g4_switches()
	_g5_cert_switches()
	var now := [BeltSim.gap_walk, BeltSim.side_rule, BeltSim.side_limit, BeltSim.split_state, BeltSim.walk_fix, BeltSim.drop_hold,
		BeltSim.pred_sv_place]
	check(now == keep, "walk switches restored after test: %s vs %s" % [now, keep])
	BeltSim.gap_walk = keep[0]
	BeltSim.side_rule = keep[1]
	BeltSim.side_limit = keep[2]
	BeltSim.split_state = keep[3]
	BeltSim.walk_fix = keep[4]
	BeltSim.drop_hold = keep[5]
	BeltSim.pred_sv_place = keep[6]
	print("belt_all_switches_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)


func _fresh() -> void:
	gd = BeltSim.new()
	nat = ClassDB.instantiate("BeltSimNative")
	for s: RefCounted in [gd, nat]:
		s.edge_mode = BeltSim.EDGE_ORACLE
		s.ask_on_link = true
	BeltSim.gap_walk = true
	BeltSim.side_rule = true
	BeltSim.side_limit = true
	BeltSim.split_state = true
	BeltSim.walk_fix = true
	BeltSim.drop_hold = true
	BeltSim.pred_sv_place = true
	for n: String in NAT_ON:
		nat.set(n, true)
	for n: String in ["verify_summary", "verify_lane", "verify_groups", "verify_stats_on"]:
		gd.set(n, true)


## The game's items of `row` on lane `key`: [uid, item, pos, stack] x n, front first.
func _lane_of(row: Array, keys: PackedInt64Array, key: int) -> PackedInt64Array:
	var its: Array = []
	for i in range(1, row.size(), 5):
		if keys[int(row[i])] == key:
			its.append([int(row[i + 2]), int(row[i + 1]), int(row[i + 4]), int(row[i + 3])])
	its.sort()
	var flat := PackedInt64Array()
	for e: Array in its:
		flat.append_array([int(e[1]), int(e[2]), int(e[0]), int(e[3])])
	return flat


func _compare(where: String) -> bool:
	var a: Array = gd.items_state()
	var b: Array = nat.items_state()
	if a != b:
		check(false, "%s: items_state differ: %d items against %d" % [where, (a[0] as PackedInt64Array).size(), (b[0] as PackedInt64Array).size()])
		return false
	var seen := {}
	for u in a[0]:
		if seen.has(u):
			check(false, "%s: item %d on the belts twice" % [where, u])
			return false
		seen[u] = true
	var ca: Dictionary = gd.take_changes()
	var cb: Dictionary = nat.take_changes()
	for k: String in CHANGE_KEYS:
		if ca.get(k) != cb.get(k):
			check(false, "%s: take_changes %s: %s against %s" % [where, k, str(ca.get(k)).left(160), str(cb.get(k)).left(160)])
			return false
	var gone: PackedInt64Array = ca["gone"]
	check((ca["gone_why"] as PackedInt32Array).size() == gone.size(), "%s: a why for every gone" % where)
	_last_changes = ca
	var sa: Dictionary = gd.verify_stats(false)
	var sb: Dictionary = nat.verify_stats(false)
	if sa != sb:
		check(false, "%s: verify counters %s against %s" % [where, sa, sb])
		return false
	checks += 1
	return true


## (belt-all interactions) An id change is not a drop: a predicted put adopted by a read naming the game's item, and a
## grouped lane's agreeing read taking the game's ids (--belt-verify-lane), give the old id `gone_why` 1, so
## --belt-verify-keep never draws it on beside the new one. With the walk on, a predicted put holds nothing (the walk
## makes the item behind stand). Both twins, everything on.
func _adopt_case() -> void:
	for tw in 2:
		_fresh()
		var s: RefCounted = gd if tw == 0 else nat
		var nm := "gd" if tw == 0 else "native"
		s.step_to(0)
		s.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 921)
		s.set_lane(921, BeltSim.STRAIGHT, 4096, 8, Vector2i(-4096, 0), Vector2i(-2048, 0), Vector2i(0, 0), 0, 0)
		s.load_lane(929, 1, PackedInt64Array())
		s.step_to(2)
		s.take_changes()
		s.pred_put_at(100, 929, P0 + 1, 120, 1, 120)
		s.step_to(100)
		s.load_lane(929, 100, PackedInt64Array([5001, 120, 120, 1]))
		s.step_to(101)
		var ch: Dictionary = s.take_changes()
		var gone: PackedInt64Array = ch["gone"]
		var why: PackedInt32Array = ch["gone_why"]
		var at := gone.find(P0 + 1)
		check(at >= 0 and why[at] == 1, "%s: the adopted prediction's id leaves as an id change (why 1): %s %s" % [nm, gone, why])
		# The same lane in a group of its own, verified: a read with other ids that agrees takes them, why 1.
		s.set_lane_group(929, 929, 0)
		var li: PackedInt64Array = s.lane_items(929)
		if li.size() >= 4:
			s.load_lane(929, 102, PackedInt64Array([5002, 120, li[3] - 8, 1]))
			s.step_to(102)
			ch = s.take_changes()
			gone = ch["gone"]
			why = ch["gone_why"]
			at = gone.find(5001)
			var st: Dictionary = s.verify_stats(false)
			if int(st.get("remap", 0)) > 0:
				check(at >= 0 and why[at] == 1, "%s: a verified read's rename leaves as an id change (why 1): %s %s" % [nm, gone, why])
			else:
				check(false, "%s: the agreeing read wasn't taken as ids only: %s %s" % [nm, st, s.lane_items(929)])


## (belt-all interactions) A machine chain's predicted take is unconfirmed (`gone_why` 0, so --belt-verify-keep draws it
## on and a wrong take's put back is seen as nothing moving) until its check names the item (pred_take_sure: gone again,
## `gone_why` 1); a put back makes nothing confirmed. Both twins.
func _take_case() -> void:
	for tw in 2:
		_fresh()
		var s: RefCounted = gd if tw == 0 else nat
		var nm := "gd" if tw == 0 else "native"
		s.step_to(0)
		s.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		s.load_lane(929, 1, PackedInt64Array([11, 120, 0, 1, 12, 120, 80, 1, 13, 120, 160, 1]))
		s.step_to(2)
		s.take_changes()
		s.pred_take_at(10, 929, P0 + 50, 120)
		s.step_to(10)
		var ch: Dictionary = s.take_changes()
		var gone: PackedInt64Array = ch["gone"]
		var why: PackedInt32Array = ch["gone_why"]
		check(gone.size() == 1 and why[0] == 0, "%s: a predicted take goes unconfirmed (why 0): %s %s" % [nm, gone, why])
		var took := gone[0] if gone.size() == 1 else -1
		s.pred_take_sure(took)
		ch = s.take_changes()
		gone = ch["gone"]
		why = ch["gone_why"]
		check(gone == PackedInt64Array([took]) and why[0] == 1, "%s: its check confirms it (why 1): %s %s" % [nm, gone, why])
		# The same take put back by its check (another item named, none here): nothing confirmed for ours.
		_fresh()
		s = gd if tw == 0 else nat
		s.step_to(0)
		s.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
		s.load_lane(929, 1, PackedInt64Array([11, 120, 0, 1, 12, 120, 80, 1, 13, 120, 160, 1]))
		s.step_to(2)
		s.pred_take_at(10, 929, P0 + 51, 120)
		s.step_to(10)
		var t2: PackedInt64Array = (s.take_changes() as Dictionary)["gone"]
		s.pred_untake_at(11, P0 + 51, 0)
		s.step_to(11)
		s.take_changes()
		s.pred_take_sure(t2[0] if t2.size() > 0 else -1)
		ch = s.take_changes()
		check(t2.size() == 1 and (ch["gone"] as PackedInt64Array).is_empty(),
			"%s: a take put back is not confirmed gone: %s then %s" % [nm, t2, ch["gone"]])


## (belt-all interactions) With the walk on, a predicted put's squeeze is the walk's (the item behind stands till a gap
## apart), not drop_hold's: the same items with drop_hold on and off. Both twins.
func _walk_put_case() -> void:
	for tw in 2:
		var res: Array = []
		for hold: bool in [true, false]:
			_fresh()
			BeltSim.drop_hold = hold
			nat.set("drop_hold", hold)
			var s: RefCounted = gd if tw == 0 else nat
			s.step_to(0)
			s.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 921)
			s.set_lane(921, BeltSim.STRAIGHT, 4096, 8, Vector2i(-4096, 0), Vector2i(-2048, 0), Vector2i(0, 0), 0, 0)
			s.load_lane(929, 1, PackedInt64Array([11, 120, 150, 1, 12, 120, 210, 1]))
			s.step_to(2)
			s.pred_put_at(5, 929, P0 + 70, 120, 1, 150)
			var seq: Array = []
			for t in range(5, 30):
				s.step_to(t)
				seq.append(s.items_state())
			res.append(seq)
		check(res.size() == 2 and str(res[0]) == str(res[1]), "%s: with the walk, drop_hold changes nothing after a predicted put" %
			("gd" if tw == 0 else "native"))
	BeltSim.drop_hold = true


## (belt-all2) A filling loader (belt/p4-loader-client) with everything on: its belt's lanes grouped and verified, a read of
## the belt naming the game's ids for the loader's items (taken before the verify, as predicted puts' are), its check;
## both twins equal every tick, nothing gone without a `gone`, no item twice.
func _loader_case() -> void:
	_fresh()
	var l1 := 517 * 8 + 1
	var b1 := 518 * 8 + 1
	for ln in 2:
		both("set_lane", [l1 + ln, BeltSim.LOADER, 128, 8, Vector2i(0, ln * 64), Vector2i(64, ln * 64), Vector2i(128, ln * 64), 0, b1 + ln])
		both("set_lane", [b1 + ln, BeltSim.STRAIGHT, 4096, 8, Vector2i(-4096, ln * 64), Vector2i(-2048, ln * 64), Vector2i(0, ln * 64), 0, 0])
		both("set_lane_group", [b1 + ln, b1 + ln, 0])
	both("step_to", [0])
	for k in [l1, l1 + 1, b1, b1 + 1]:
		both("load_lane", [k, 1, PackedInt64Array()])
	both("step_to", [2])
	if not _compare("loader set-up"):
		return
	both("loader_set", [l1, 2, 120, true])
	for t in range(3, 80):
		if t == 40:
			# The game's read of the belt's lane 1 now: the loader's items there with the game's ids.
			var li: PackedInt64Array = gd.lane_items(b1)
			var rd := PackedInt64Array()
			var stride := 3
			for k in range(1, li.size(), stride):
				rd.append_array([9000 + k, li[k + 1], li[k + 2], 1])
			both("load_lane", [b1, 40, rd])
		if t == 50:
			both("loader_sv_at", [50, l1, 6, 0, 0])
		var st0: Array = gd.items_state()
		var before := {}
		for u in st0[0]:
			before[u] = true
		both("step_to", [t])
		if not _compare("loader tick %d" % t):
			return
		_lost(before, "loader tick %d" % t)
	var ls: PackedInt64Array = gd.loader_stats()
	check(ls == (nat.loader_stats() as PackedInt64Array) and ls[0] > 0, "the loader put in both twins alike: %s / %s" % [ls, nat.loader_stats()])


var _last_changes := {}


## Items on the belts before a step that are neither on them after it nor in its `gone`: lost silently.
func _lost(before: Dictionary, where: String) -> void:
	var st: Array = gd.items_state()
	var now := {}
	for u in st[0]:
		now[u] = true
	var gone := {}
	for u in (_last_changes.get("gone", PackedInt64Array()) as PackedInt64Array):
		gone[u] = true
	var lost: Array = []
	for u: int in before:
		if not now.has(u) and not gone.has(u):
			lost.append(u)
	check(lost.is_empty(), "%s: items gone without a gone: %s" % [where, lost.slice(0, 8)])


func _replay() -> void:
	_fresh()
	var d: Dictionary = JSON.parse_string(FileAccess.get_file_as_string(REC))
	var metas: Array = d["lanes"]
	var names: Array = d.get("names", [])
	var ticks: Array = d["ticks"]
	var keys := PackedInt64Array([0])
	var kinds := PackedInt32Array([0])
	var lens := {}
	for m: Array in metas:
		var key := int(m[0]) * 8 + int(m[5])
		var kind := Replay.kind_of(m)
		keys.append(key)
		kinds.append(kind)
		lens[key] = int(m[6])
		var extra := 0
		if m.size() > 12 and m[12] is Array and (m[12] as Array).size() >= 2:
			extra = Replay.prio(m[12][0]) + 3 * Replay.prio(m[12][1])
			if (m[12] as Array).size() >= 3 and str(m[12][2]) != "":
				extra += 9 * (names.find(str(m[12][2])) + 1)
		var next_key := 0
		if str(m[2]) == "underground-belt" and str(m[3]) == "input" and int(m[5]) <= 2:
			next_key = key + 2
		var e: Array = m[7]
		var mid: Array = m[8]
		var en: Array = m[9]
		both("set_lane", [key, kind, int(m[6]), int(m[10]), Vector2i(int(e[0]), int(e[1])),
			Vector2i(int(mid[0]), int(mid[1])), Vector2i(int(en[0]), int(en[1])), extra, next_key])
	# Straight lanes each a group of their own (the bridge's `lg`: lines cut there, reads verified, claims, group reads).
	var grouped: Array = []
	for j in range(1, keys.size()):
		if kinds[j] == BeltSim.STRAIGHT:
			grouped.append(keys[j])
			both("set_lane_group", [keys[j], keys[j], 0])
	check(grouped.size() >= 4, "the scene has straight lanes to group: %d" % grouped.size())
	var first: Array = ticks[0]
	both("step_to", [int(first[0])])
	for i in range(1, first.size(), 5):
		both("put_item", [keys[int(first[i])], int(first[i + 1]), int(first[i + 4]), int(first[i + 3]), int(first[i + 2])])
	both("mark_split_holds")
	if not _compare("set-up"):
		return
	var sides := Replay.split_sides(metas)
	var sig := {}
	var n_ticks := ticks.size()
	var t0 := int(first[0])
	var drop: int = grouped[0]
	for g: int in grouped:
		if int(lens.get(g, 0)) >= 256:
			drop = g
			break
	var made := {"claims": 0, "groups": 0, "puts": 0, "takes": 0, "moved": 0}
	for t in range(n_ticks - 1):
		var row: Array = ticks[t + 1]
		var now := int(row[0])
		if t % 6 == 0 and t + 6 < n_ticks:
			var ahead: Array = ticks[t + 6]
			var recs := Replay.side_hints(ahead, kinds, sides, sig)
			for r in range(0, recs.size(), 7):
				both("add_split_hint", [recs[r], recs[r + 1], recs[r + 2], recs[r + 3], recs[r + 4], recs[r + 5], recs[r + 6]])
			for j in range(1, keys.size()):
				if kinds[j] == 5 or kinds[j] == 6:
					both("load_lane", [keys[j], int(ahead[0]), _lane_of(ahead, keys, keys[j])])
		var g: int = grouped[t % grouped.size()]
		if t % 10 == 3:
			# A light summary of a group as the simulation has it now, checked two ticks on (agrees or is pending).
			var r: PackedInt64Array = gd.group_summary(PackedInt64Array([g]), false)
			var rn: PackedInt64Array = nat.group_summary(PackedInt64Array([g]), false)
			check(r == rn, "tick %d: the twins' summaries of %d: %s / %s" % [now, g, r, rn])
			if r.size() >= 4:
				both("add_claim", [now + 2, g, r[0], r[2], r[3], PackedInt64Array([g])])
				made["claims"] += 1
		if t % 25 == 7 and t + 2 < n_ticks:
			# A whole group read of the game's lane two ticks on.
			var gr: Array = ticks[t + 2]
			var lane := _lane_of(gr, keys, g)
			var flat := PackedInt64Array([g, lane.size() / 4])
			flat.append_array(lane)
			both("load_group", [int(gr[0]), g, flat])
			made["groups"] += 1
		if t % 40 == 5:
			# A drill's predicted put onto the drop lane three ticks on; its check five ticks after: a miss every other
			# time, else naming no item (both: the prediction removed or confirmed absent).
			var u := P0 + 1 + t
			both("pred_put_at", [now + 3, drop, u, 9001, 1, mini(120, int(lens[drop]) - 1)])
			both("pred_sv_at", [now + 8, u, 0, -1])
			made["puts"] += 1
		if t % 40 == 21:
			# A machine chain's predicted take off a grouped lane, put back by its check naming nothing.
			both("pred_take_at", [now + 2, g, 700 + t, 0])
			both("pred_untake_at", [now + 6, 700 + t, 0])
			made["takes"] += 1
		if t % 30 == 11 and t + 1 < n_ticks:
			# A correction: the game's lane one tick on, its items three steps further back (a read the simulation must move).
			var nx: Array = ticks[t + 1]
			var lane2 := _lane_of(nx, keys, g)
			for k in range(0, lane2.size(), 4):
				lane2[k + 2] = mini(lane2[k + 2] + 24, int(lens[g]) - 1)
			both("load_lane", [g, int(nx[0]), lane2])
			made["moved"] += 1
		var game := {}
		for i in range(1, row.size(), 5):
			game[int(row[i + 1])] = [keys[int(row[i])], int(row[i + 2]), kinds[int(row[i])], int(row[i + 4]), int(row[i + 3])]
		gd.oracle = game
		nat.oracle = game
		var st0: Array = gd.items_state()
		var before := {}
		for u in st0[0]:
			before[u] = true
		both("step_to", [now])
		if not _compare("tick %d" % now):
			return
		_lost(before, "tick %d" % now)
		var st: Array = gd.items_state()
		var where := {}
		for u in st[0]:
			where[u] = true
		for u in st[0]:
			if u < P0 and not game.has(u):
				both("take_item", [u, false])
		for u in game:
			if not where.has(u):
				var gg: Array = game[u]
				both("put_item", [int(gg[0]), u, int(gg[3]), int(gg[4]), int(gg[1])])
		if not _compare("tick %d synced" % now):
			return
	var vs: Dictionary = gd.verify_stats(false)
	print("belt_all_switches_test: %d ticks from %d, made %s, verify %s" % [n_ticks - 1, t0, made, vs])
	check(int(made["claims"]) > 0 and int(made["groups"]) > 0 and int(made["puts"]) > 0 and int(made["takes"]) > 0,
		"every kind of fed data happened: %s" % [made])
	check(int(vs.get("group_applied", 0)) > 0, "group reads applied: %s" % [vs])


## The Belt verification section's live switches headless: every one set live and taken by a belt job (live_in_use
## follows), then back as they were.
func _menu() -> void:
	var layer: Node = BeltItems.new()  # (not in the tree: only its _take_live, as a belt job's start calls it)
	var start := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		start[str(l[0])] = BeltItems.live_in_use(str(l[0]))
	for on: bool in [true, false]:
		for l: Array in BeltItems.LIVE_VERIFY:
			BeltItems.set_live(str(l[0]), on)
		layer.call("_take_live")
		for l: Array in BeltItems.LIVE_VERIFY:
			var id := str(l[0])
			if id == "lattice_step":
				continue  # (also needs the lattice's creep off: its own test)
			check(BeltItems.live_in_use(id) == on, "live switch %s %s after a job" % [id, "on" if on else "off"])
	for id: String in start:
		BeltItems.set_live(id, bool(start[id]))
	layer.call("_take_live")
	layer.free()


## (G1b --belt-verify-exact) Smoke check with verify_exact + exact_gre + walk/predict switches together on BeltSimNative.
func _exact_verify_case() -> void:
	var s: RefCounted = ClassDB.instantiate("BeltSimNative")
	s.edge_mode = BeltSim.EDGE_STOP
	s.verify_exact = true
	s.exact_gre = true
	s.verify_groups = true
	s.gap_walk = true
	s.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	s.set_lane_group(929, 929, 0)
	s.step_to(100)
	s.load_lane(929, 100, PackedInt64Array([11, 120, 64, 1]))
	s.step_to(101)
	s.verify_stats(true)
	s.load_lane(929, 101, PackedInt64Array([21, 120, 57, 1]))
	s.step_to(101)
	var st: Dictionary = s.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 1 and int(st["read_applied"]) == 0 and (s.lane_items(929) as PackedInt64Array)[1] == 21,
		"exact_verify_case: 1/256 match took id with 0 rewrites: %s" % [st])
	s.load_lane(929, 102, PackedInt64Array([31, 120, 56, 1]))
	s.step_to(102)
	st = s.verify_stats(true)
	check(int(st["verify_exact_mismatch"]) == 1 and (s.lane_items(929) as PackedInt64Array) == PackedInt64Array([1, 31, 1, 56]),
		"exact_verify_case: 8/256 drift rebuilt 1-lane line: %s %s" % [st, s.lane_items(929)])


func _g1a_switches() -> void:
	var s_check: RefCounted = ClassDB.instantiate("BeltSimNative")
	for p: String in G1A_SIM_PROPS:
		check(s_check.get(p) == false, "BeltSimNative.%s defaults false" % p)
	if ClassDB.class_exists("BeltDrawNative"):
		var d_check: RefCounted = ClassDB.instantiate("BeltDrawNative")
		for p: String in G1A_DRAW_PROPS:
			check(d_check.get(p) == false, "BeltDrawNative.%s defaults false" % p)
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	for id: String in G1A_LIVE_IDS:
		check(live_ids.has(id), "LIVE_VERIFY has %s" % id)
	var prev := [BeltItems.Job.read_age_safe, BeltItems.Job.pull_fill, BeltItems.Job.split_balance, BeltItems.Job.cut_guard]
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-read-age-safe=on",
		"--belt-sim-pull-fill=on",
		"--belt-sim-split-balance=on",
		"--belt-draw-cut-guard=on",
	]))
	check(BeltItems.Job.read_age_safe and BeltItems.Job.pull_fill and BeltItems.Job.split_balance and BeltItems.Job.cut_guard,
		"read_flags enables all 4 G1a switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-read-age-safe=off",
		"--belt-sim-pull-fill=off",
		"--belt-sim-split-balance=off",
		"--belt-draw-cut-guard=off",
	]))
	check(not BeltItems.Job.read_age_safe and not BeltItems.Job.pull_fill and not BeltItems.Job.split_balance and not BeltItems.Job.cut_guard,
		"read_flags disables all 4 G1a switches")
	BeltItems.Job.read_age_safe = prev[0]
	BeltItems.Job.pull_fill = prev[1]
	BeltItems.Job.split_balance = prev[2]
	BeltItems.Job.cut_guard = prev[3]


func _g3_switches() -> void:
	if ClassDB.class_exists("BeltDrawNative"):
		var d_check: RefCounted = ClassDB.instantiate("BeltDrawNative")
		for p: String in G3_DRAW_PROPS:
			check(d_check.get(p) == false, "BeltDrawNative.%s defaults false" % p)
	if ClassDB.class_exists("BeltMvNative"):
		var m_check: RefCounted = ClassDB.instantiate("BeltMvNative")
		for p: String in G3_MV_PROPS:
			check(m_check.get(p) == false, "BeltMvNative.%s defaults false" % p)
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	for id: String in G3_LIVE_IDS:
		check(live_ids.has(id), "LIVE_VERIFY has %s" % id)
	var prev := [BeltItems.Job.sim_no_bre, BeltItems.Job.cap_fast, BeltItems.Job.mv_dirty_range]
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre=on",
		"--belt-draw-cap-fast=on",
		"--belt-mv-dirty-range=on",
	]))
	check(BeltItems.Job.sim_no_bre and BeltItems.Job.cap_fast and BeltItems.Job.mv_dirty_range,
		"read_flags enables all 3 G3 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre=off",
		"--belt-draw-cap-fast=off",
		"--belt-mv-dirty-range=off",
	]))
	check(not BeltItems.Job.sim_no_bre and not BeltItems.Job.cap_fast and not BeltItems.Job.mv_dirty_range,
		"read_flags disables all 3 G3 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre=" + ("on" if prev[0] else "off"),
		"--belt-draw-cap-fast=" + ("on" if prev[1] else "off"),
		"--belt-mv-dirty-range=" + ("on" if prev[2] else "off"),
	]))


func _g4_switches() -> void:
	var s_check: RefCounted = ClassDB.instantiate("BeltSimNative")
	for p: String in G4_SIM_PROPS:
		check(s_check.get(p) == false, "BeltSimNative.%s defaults false" % p)
	check(ClassDB.class_has_method("BeltSimNative", "lane_count_front"), "BeltSimNative has lane_count_front")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	for id: String in G4_LIVE_IDS:
		check(live_ids.has(id), "LIVE_VERIFY has %s" % id)
	check("hand_dedup" in BeltItems.LIVE_SIM, "LIVE_SIM has hand_dedup")
	check("verify_hand" in BeltItems.LIVE_SIM, "LIVE_SIM has verify_hand")
	check("split_quiet" in BeltItems.LIVE_SIM, "LIVE_SIM has split_quiet")
	check(not ("split_quiet" in BeltItems.NATIVE_ONLY), "split_quiet is not NATIVE_ONLY")
	var gd_check := BeltSim.new()
	check(gd_check.split_quiet == false, "BeltSim.split_quiet defaults false")
	var prev := [BeltItems.Job.hand_dedup, BeltItems.Job.verify_hand, BeltItems.Job.drill_drift, BeltItems.Job.split_quiet]
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-hand-dedup=on",
		"--belt-verify-hand=on",
		"--belt-verify-drill-drift=on",
		"--belt-verify-split-quiet=on",
	]))
	check(BeltItems.Job.hand_dedup and BeltItems.Job.verify_hand and BeltItems.Job.drill_drift and BeltItems.Job.split_quiet,
		"read_flags enables G4 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-hand-dedup=off",
		"--belt-verify-hand=off",
		"--belt-verify-drill-drift=off",
		"--belt-verify-split-quiet=off",
	]))
	check(not BeltItems.Job.hand_dedup and not BeltItems.Job.verify_hand and not BeltItems.Job.drill_drift and not BeltItems.Job.split_quiet,
		"read_flags disables G4 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-hand-dedup=" + ("on" if prev[0] else "off"),
		"--belt-verify-hand=" + ("on" if prev[1] else "off"),
		"--belt-verify-drill-drift=" + ("on" if prev[2] else "off"),
		"--belt-verify-split-quiet=" + ("on" if prev[3] else "off"),
	]))
	if ClassDB.class_exists("BeltLatticeNative"):
		var l_check: RefCounted = ClassDB.instantiate("BeltLatticeNative")
		check(l_check.get("unfreeze") == false, "BeltLatticeNative.unfreeze defaults false")
	check(BeltLattice.unfreeze == false, "BeltLattice.unfreeze defaults false")
	check(live_ids.has("lattice_unfreeze"), "LIVE_VERIFY has lattice_unfreeze")
	var prev_uf := BeltLattice.unfreeze
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze=on"]))
	check(BeltLattice.unfreeze == true, "read_flags enables --belt-draw-lattice-unfreeze")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze=off"]))
	check(BeltLattice.unfreeze == false, "read_flags disables --belt-draw-lattice-unfreeze")
	BeltItems.read_flags(PackedStringArray(["--belt-draw-lattice-unfreeze=" + ("on" if prev_uf else "off")]))


func _g1_root_switches() -> void:
	var nat_check: RefCounted = ClassDB.instantiate("BeltSimNative")
	var gd_check := BeltSim.new()
	for p: String in G1_ROOT_SIM_PROPS:
		check(nat_check.get(p) == false, "BeltSimNative.%s defaults false" % p)
		check(gd_check.get(p) == false, "BeltSim.%s defaults false" % p)
	check(BeltItems.Job.split_pack_fix == false and BeltItems.Job.packed_stabilize == false,
		"Job.split_pack_fix and Job.packed_stabilize default false")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	for id: String in G1_ROOT_LIVE_IDS:
		check(live_ids.has(id), "LIVE_VERIFY has %s" % id)
		check(id in BeltItems.LIVE_SIM, "LIVE_SIM has %s" % id)
	for flag: String in ["--belt-sim-split-pack-fix", "--belt-sim-packed-stabilize"]:
		check(not (flag in BeltItems.NATIVE_ONLY), "%s is not in NATIVE_ONLY" % flag)
		check(Switches.REGISTRY.has(flag), "Switches.REGISTRY has %s" % flag)
	var prev := [BeltItems.Job.split_pack_fix, BeltItems.Job.packed_stabilize]
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-split-pack-fix=on",
		"--belt-sim-packed-stabilize=on",
	]))
	check(BeltItems.Job.split_pack_fix and BeltItems.Job.packed_stabilize,
		"read_flags enables G1 root switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-split-pack-fix=off",
		"--belt-sim-packed-stabilize=off",
	]))
	check(not BeltItems.Job.split_pack_fix and not BeltItems.Job.packed_stabilize,
		"read_flags disables G1 root switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-split-pack-fix=" + ("on" if prev[0] else "off"),
		"--belt-sim-packed-stabilize=" + ("on" if prev[1] else "off"),
	]))
	var dm_src: String = FileAccess.get_file_as_string("res://scripts/ui/factorio/debug_menu.gd")
	check("\"sxp_fix\"" in dm_src, "debug_menu.gd BS_VERIFY has sxp_fix")
	check("\"hand_puts\"" in dm_src and "\"split_quiet\"" in dm_src and "Sim_cert_reads" in dm_src,
		"debug_menu.gd exposes sxp_fix, hand_puts, split_quiet, and Sim_cert_reads together")


func _g5_cert_switches() -> void:
	check(bool(Switches.REGISTRY.get("--belt-verify-cert", false)),
		"Switches.REGISTRY registers --belt-verify-cert")
	check(not BeltItems.Job.verify_cert and not BeltGroups.cert_on,
		"--belt-verify-cert defaults false on Job and BeltGroups")
	var live_ids := {}
	for l: Array in BeltItems.LIVE_VERIFY:
		live_ids[str(l[0])] = true
	check(live_ids.has("verify_cert"), "LIVE_VERIFY has verify_cert")
	check("verify_cert" in BeltItems.NATIVE_ONLY, "NATIVE_ONLY has verify_cert")
	var prev_cert := BeltItems.Job.verify_cert
	var prev_gcert := BeltGroups.cert_on
	BeltItems.read_flags(PackedStringArray(["--belt-verify-cert=on"]))
	check(BeltItems.Job.verify_cert and BeltGroups.cert_on, "read_flags enables --belt-verify-cert=on")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-cert=off"]))
	check(not BeltItems.Job.verify_cert and not BeltGroups.cert_on, "read_flags disables --belt-verify-cert=off")
	BeltItems.read_flags(PackedStringArray(["--belt-verify-cert"]))
	check(BeltItems.Job.verify_cert and BeltGroups.cert_on, "read_flags enables bare --belt-verify-cert")
	var prev_ex := BeltGroups.exact_on
	var prev_sum := BeltGroups.sum_on
	var prev_claims := BeltGroups.claims_on
	BeltGroups.exact_on = false
	BeltGroups.sum_on = false
	BeltGroups.claims_on = true
	var st := BeltItems.State.new()
	check(st.sim.get("verify_exact") == true and st.sim.get("exact_gre") == true and st.sim.get("verify_summary") == true,
		"State._init with verify_cert enables verify_exact, exact_gre, and verify_summary: %s" % [st.sim.get("verify_exact")])
	# refuse_native_only turns off verify_cert cleanly when running under GDScript fallback.
	var prev_fgd := BeltItems.State.force_gd
	BeltItems.State.force_gd = true
	var refused: PackedStringArray = BeltItems.refuse_native_only()
	check("--belt-verify-cert" in refused and not BeltItems.Job.verify_cert and not BeltGroups.cert_on,
		"refuse_native_only disables --belt-verify-cert under force_gd: %s" % [refused])
	BeltItems.State.force_gd = prev_fgd
	BeltGroups.exact_on = prev_ex
	BeltGroups.sum_on = prev_sum
	BeltGroups.claims_on = prev_claims
	BeltItems.Job.verify_cert = prev_cert
	BeltGroups.cert_on = prev_gcert
	# Combined cross-track smoke: all 4 tracks enabled together on State + Bridge hello.
	var prev_all := [BeltItems.Job.split_pack_fix, BeltItems.Job.packed_stabilize,
		BeltItems.Job.verify_hand, BeltItems.Job.split_quiet, BeltItems.Job.verify_cert, BeltGroups.cert_on]
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-split-pack-fix=on",
		"--belt-sim-packed-stabilize=on",
		"--belt-verify-hand=on",
		"--belt-verify-split-quiet=on",
		"--belt-verify-cert=on",
	]))
	var st_all := BeltItems.State.new()
	check(st_all.sim.get("split_pack_fix") == true and st_all.sim.get("packed_stabilize") == true
		and st_all.sim.get("verify_hand") == true and st_all.sim.get("split_quiet") == true
		and st_all.sim.get("verify_exact") == true and st_all.sim.get("verify_summary") == true,
		"State._init propagates all 4 integrated tracks together")
	BeltItems.read_flags(PackedStringArray([
		"--belt-sim-split-pack-fix=" + ("on" if prev_all[0] else "off"),
		"--belt-sim-packed-stabilize=" + ("on" if prev_all[1] else "off"),
		"--belt-verify-hand=" + ("on" if prev_all[2] else "off"),
		"--belt-verify-split-quiet=" + ("on" if prev_all[3] else "off"),
		"--belt-verify-cert=" + ("on" if prev_all[4] else "off"),
	]))
	BeltGroups.cert_on = prev_all[5]
