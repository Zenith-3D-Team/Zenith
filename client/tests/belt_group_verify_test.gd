extends SceneTree
## (belt-predict P7) Verify before apply, both simulations (BeltSim, BeltSimNative): a group summary that agrees writes
## nothing and the group's per-lane reads that would change nothing drawn are skipped; a disagreeing one (past the
## pending ticks after an event) names the group and takes nothing off; a whole group read swaps the group on its one
## tick; the bridge's groups cut the lines (soft cuts not); belt_groups.gd asks once, again once after 30 ticks, drops
## it then, puts a read together from its parts and drops it for a dissolved group; switches off: as before.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_group_verify_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

const KEYS := [400, 300, 200]

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


## A fresh pair of twins: [GDScript, C++] (C++ when the library is built with P7).
func _sims() -> Array:
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if NativeLibrary.ensure() and ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		if nat.has_method("add_claim"):
			nat.edge_mode = BeltSim.EDGE_STOP
			out.append(nat)
		else:
			printerr("FAIL: BeltSimNative has no add_claim (DLL not rebuilt)")
			fails += 1
	return out


func _name(sim: Object) -> String:
	return "native" if sim.get_class() == "BeltSimNative" else "gd"


## Three lanes in a row, 400 the front (leads nowhere, items stand), packed and standing: 400 holds 11-14 (kind 1),
## 300 holds 15 (kind 2) right behind them; 200 empty.
func _setup(sim: Object) -> void:
	sim.step_to(100)
	sim.set_lane(400, BeltSim.STRAIGHT, 256, 8, Vector2i(-768, 0), Vector2i(-640, 0), Vector2i(-512, 0), 0, 0)
	sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 400)
	sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
	sim.load_lane(400, 100, PackedInt64Array([11, 1, 0, 1, 12, 1, 64, 1, 13, 1, 128, 1, 14, 1, 192, 1]))
	sim.load_lane(300, 100, PackedInt64Array([15, 2, 0, 1]))
	sim.step_to(101)


func _lanes(sim: Object) -> Array:
	return [sim.lane_items(400), sim.lane_items(300), sim.lane_items(200)]


func _initialize() -> void:
	var keys := PackedInt64Array(KEYS)
	var n_sims := _sims().size()
	check(n_sims == 2, "both simulations (GDScript and C++) to test")
	for k in n_sims:
		# --- (--belt-verify-lane) A grouped lane's read agreeing as drawn (other ids) takes the ids only, nothing moves;
		# a claim that agrees writes nothing; the reference (switches off) rewrites the lane.
		var x: Object = _sims()[k]
		var y: Object = _sims()[k]
		var nm := _name(x)
		_setup(x)
		_setup(y)
		x.verify_summary = true
		x.verify_lane = true
		for key in KEYS:
			x.set_lane_group(key, 400, 0)
			y.set_lane_group(key, 400, 0)
		var r: PackedInt64Array = x.group_summary(keys, false)
		check(r.size() == 5 and r[0] == 5 and r[2] == 0 and r[4] == 8, "%s: the group's summary: %s" % [nm, r])
		var before := _lanes(x)
		x.verify_stats(true)
		var same_kinds := PackedInt64Array([21, 1, 0, 1, 22, 1, 64, 1, 23, 1, 128, 1, 24, 1, 192, 1])
		for s: Object in [x, y]:
			s.add_claim(110, 400, r[0], r[2], r[3], keys)
			s.load_lane(400, 110, same_kinds)
			s.step_to(110)
		var st: Dictionary = x.verify_stats(true)
		check(int(st["agree_full"]) == 1 and int(st["mismatch"]) == 0, "%s: the claim agreed: %s" % [nm, st])
		check(int(st["skip_read"]) == 1 and int(st["read_applied"]) == 0 and int(st["remap"]) == 4,
			"%s: the agreeing read taken as ids only: %s" % [nm, st])
		check(x.lane_items(400) == PackedInt64Array([4, 21, 1, 0, 22, 1, 64, 23, 1, 128, 24, 1, 192]),
			"%s: the game's ids, nothing moved: %s" % [nm, x.lane_items(400)])
		check(x.lane_items(300) == before[1] and x.lane_items(200) == before[2], "%s: the other lanes untouched" % nm)
		check(x.verified_at(400) == 110, "%s: the lane stamped verified at the read's tick" % nm)
		var ch: Dictionary = x.take_changes()
		var gone: PackedInt64Array = ch.get("gone", PackedInt64Array())
		check(11 in gone and 14 in gone and not (21 in gone), "%s: the old ids leave the belts: %s" % [nm, gone])
		check((y.lane_items(400) as PackedInt64Array)[1] == 21 and int((y.verify_stats(false) as Dictionary)["skip_read"]) == 0,
			"%s: off, the same read is applied: %s" % [nm, y.lane_items(400)])
		# A read changing what is drawn (another kind) is applied.
		x.load_lane(300, 112, PackedInt64Array([41, 3, 0, 1]))
		x.step_to(112)
		st = x.verify_stats(true)
		check(int(st["skip_read"]) == 0 and int(st["read_applied"]) == 1 and (x.lane_items(300) as PackedInt64Array)[1] == 41,
			"%s: a read changing a kind is applied: %s %s" % [nm, st, x.lane_items(300)])
		# A check agreeing takes its front and back ids.
		x.check_lane(400, 113, 4, 0, 192, 51, 54)
		x.step_to(113)
		st = x.verify_stats(true)
		var l4: PackedInt64Array = x.lane_items(400)
		check(int(st["skip_check"]) == 1 and l4[1] == 51 and l4[10] == 54 and l4[4] == 22,
			"%s: an agreeing check takes its front and back ids: %s %s" % [nm, st, l4])
		# A lane of an unsettled group: its reads apply as before.
		x.set_lanes_unsettled(PackedInt64Array([400]), true)
		x.load_lane(400, 114, PackedInt64Array([61, 1, 0, 1, 62, 1, 64, 1, 63, 1, 128, 1, 64, 1, 192, 1]))
		x.step_to(114)
		st = x.verify_stats(true)
		check(int(st["skip_read"]) == 0 and int(st["read_applied"]) == 1, "%s: unsettled, applied as before: %s" % [nm, st])
		x.set_lanes_unsettled(PackedInt64Array([400]), false)
		# Not in a group: as before.
		x.set_lane_group(400, 0, 0)
		x.load_lane(400, 115, PackedInt64Array([71, 1, 0, 1, 72, 1, 64, 1, 73, 1, 128, 1, 74, 1, 192, 1]))
		x.step_to(115)
		check(int((x.verify_stats(true) as Dictionary)["skip_read"]) == 0, "%s: a lane in no group: applied" % nm)

		# --- A mismatch takes nothing off and names the group once; a whole group read swaps it on its tick.
		x = _sims()[k]
		_setup(x)
		x.verify_summary = true
		r = x.group_summary(keys, false)
		before = _lanes(x)
		x.add_claim(110, 400, r[0] + 1, r[2], r[3], keys)
		x.step_to(110)
		st = x.verify_stats(true)
		check(int(st["mismatch"]) == 1 and int(st["by_count"]) == 1, "%s: the wrong count is a mismatch: %s" % [nm, st])
		check(x.take_verify_mismatches() == PackedInt64Array([400]) and x.take_verify_mismatches().is_empty(),
			"%s: the group named once" % nm)
		check(_lanes(x) == before, "%s: nothing taken off on a mismatch alone" % nm)
		x.load_group(115, 400, PackedInt64Array([400, 2, 31, 3, 0, 1, 32, 3, 64, 1, 300, 0, 200, 1, 33, 3, 10, 1]))
		x.step_to(114)
		check(_lanes(x) == before and int((x.verify_stats(false) as Dictionary)["group_applied"]) == 0,
			"%s: nothing before the read's tick" % nm)
		x.step_to(115)
		st = x.verify_stats(true)
		check(int(st["group_applied"]) == 1 and int(st["group_lanes"]) == 3 and int(st["group_changed"]) == 1,
			"%s: one group rewrite at its tick: %s" % [nm, st])
		check(x.lane_items(400) == PackedInt64Array([2, 31, 1, 0, 32, 1, 64]) and x.lane_items(300) == PackedInt64Array([0])
			and (x.lane_items(200) as PackedInt64Array)[0] == 1 and (x.lane_items(200) as PackedInt64Array)[1] == 33,
			"%s: the group as read: %s" % [nm, _lanes(x)])
		check(x.verified_at(200) == 115, "%s: the read stamps the group verified" % nm)
		# A group read applied late on a standing line: its items stay where read (aged only when the line flows).
		x.step_to(125)
		x.load_group(120, 400, PackedInt64Array([400, 2, 81, 3, 0, 1, 82, 3, 64, 1, 300, 0, 200, 0]))
		x.step_to(126)
		check(x.lane_items(400) == PackedInt64Array([2, 81, 1, 0, 82, 1, 64]), "%s: a late read on a standing line not aged: %s" % [nm, x.lane_items(400)])

		# --- Within the pending ticks after an event a disagreement is pending, not a mismatch; a late claim is late.
		x = _sims()[k]
		_setup(x)
		x.verify_summary = true
		r = x.group_summary(keys, false)
		x.put_at(108, 200, 99, 1, 1, 128, 0)
		x.add_claim(110, 400, r[0], r[2], r[3], keys)
		x.step_to(110)
		x.add_claim(105, 400, r[0], r[2], r[3], keys)
		x.step_to(111)
		st = x.verify_stats(true)
		check(int(st["pending"]) == 1 and int(st["mismatch"]) == 0 and int(st["late"]) == 1,
			"%s: after a put pending, an old claim late: %s" % [nm, st])
		check(x.take_verify_mismatches().is_empty(), "%s: nothing named while pending" % nm)

		# --- The bridge's groups cut the lines (on), soft cuts don't, off joins as before.
		x = _sims()[k]
		_setup(x)
		x.set_lane_group(400, 400, 0)
		x.set_lane_group(300, 300, 0)
		x.set_lane_group(200, 300, 0)
		check(x.line_lanes(400) == keys, "%s: off, one line: %s" % [nm, x.line_lanes(400)])
		before = _lanes(x)
		x.verify_groups = true
		check(x.line_lanes(400) == PackedInt64Array([400]) and x.line_lanes(300) == PackedInt64Array([300, 200]),
			"%s: on, cut where the groups are: %s %s" % [nm, x.line_lanes(400), x.line_lanes(300)])
		check(_lanes(x) == before, "%s: cutting the line keeps the items: %s / %s" % [nm, _lanes(x), before])
		x.set_lane_group(400, 400, 4)
		x.set_lane_group(300, 300, 2)
		x.set_lane_group(200, 300, 2)
		check(x.line_lanes(400) == keys, "%s: a soft cut joins: %s" % [nm, x.line_lanes(400)])
		x.verify_groups = false
		x.set_lane_group(300, 0, 0)
		check(x.line_lanes(400) == keys, "%s: off again, one line" % nm)

	# --- belt_groups.gd: one ask, again once after 30 ticks, then dropped; a read put together from its parts; a
	# dissolved group's read dropped.
	var sims := _sims()
	var sim: Object = sims[sims.size() - 1]
	_setup(sim)
	sim.verify_summary = true
	var g := BeltGroups.new()
	g.take({"lg": [400, 0, 3, 400, 300, 200]}, 100)
	g.push_groups(sim)
	var was_atomic := BeltGroups.atomic_on
	var was_sum := BeltGroups.sum_on
	BeltGroups.atomic_on = true
	BeltGroups.sum_on = true
	var r2: PackedInt64Array = sim.group_summary(keys, false)
	g.take_gs({"gs": [400, 110, r2[0] + 1, r2[1], r2[2], r2[3]]}, sim)
	sim.step_to(110)
	check(g.after_step(sim) == PackedInt64Array([400]), "groups: a mismatch asked for once")
	sim.add_claim(111, 400, r2[0] + 1, r2[2], r2[3], keys)
	sim.step_to(111)
	check(g.after_step(sim).is_empty(), "groups: no second ask while one waits")
	g.last_k = 100 + 31
	check(g.after_step(sim) == PackedInt64Array([400]) and int(g.vstats.get("reads_reasked", 0)) == 1, "groups: asked again once after 30 ticks")
	g.last_k = 131 + 31
	check(g.after_step(sim).is_empty() and int(g.vstats.get("reads_timed_out", 0)) == 1 and not g.reads.has(400),
		"groups: then dropped: %s" % g.vstats)
	g.reads[400] = [g.last_k, 1]
	g.take_gr({"gr": [400, 170, 2, 0, 400, 1, 51, 1, 0, 1]}, sim)
	sim.step_to(170)
	check(int((sim.verify_stats(false) as Dictionary)["group_applied"]) == 0 and g.read_parts.has(400),
		"groups: a read with a part missing waits")
	g.take_gr({"gr": [400, 170, 2, 1, 300, 0]}, sim)
	sim.step_to(171)
	check(int((sim.verify_stats(false) as Dictionary)["group_applied"]) == 1 and not g.reads.has(400)
		and (sim.lane_items(400) as PackedInt64Array)[1] == 51, "groups: the whole read applied: %s" % [sim.lane_items(400)])
	# Back-off: asked again only past its gap (60, then 120 ...); a mismatch sooner is held and the group unsettled; it
	# settles when it agrees past its gap.
	var t0 := int(sim.tick)
	var bad: PackedInt64Array = sim.group_summary(keys, false)
	g.backoff[400] = [200, 60]
	g.last_k = 201
	sim.add_claim(t0 + 1, 400, bad[0] + 9, bad[2], bad[3], keys)
	sim.step_to(t0 + 1)
	check(g.after_step(sim) == PackedInt64Array([400]) and g.backoff[400] == [201 + 120, 120], "back-off: asked, gap doubled: %s" % [g.backoff])
	g.reads.erase(400)
	g.last_k = 230
	sim.add_claim(t0 + 2, 400, bad[0] + 9, bad[2], bad[3], keys)
	sim.step_to(t0 + 2)
	check(g.after_step(sim).is_empty() and g.unsettled.has(400) and int(g.vstats.get("reads_held", 0)) == 1,
		"back-off: a mismatch within the gap held, the group unsettled: %s" % [g.vstats])
	check(400 in g.unsettled_out, "back-off: an unsettled group told to the bridge (gre u 1): %s" % [g.unsettled_out])
	var good: PackedInt64Array = sim.group_summary(keys, false)
	g.last_k = 330
	sim.add_claim(t0 + 3, 400, good[0], good[2], good[3], keys)
	sim.step_to(t0 + 3)
	g.after_step(sim)
	check(not g.unsettled.has(400) and g.backoff.has(400) and int(g.vstats.get("settled", 0)) == 1,
		"back-off: agreeing past the gap settles it: %s" % [g.vstats])
	g.reads[400] = [g.last_k, 1]
	g.take({"lg": [400, 0, 3, 400, 300, 200]}, 190)
	check(g.reads.has(400), "groups: the same group sent again keeps its read asked for")
	g.take({"dl": [300]}, 200)
	check(not g.reads.has(400) and int(g.vstats.get("reads_dropped", 0)) == 1, "groups: a dissolved group's read dropped")
	BeltGroups.atomic_on = was_atomic
	BeltGroups.sum_on = was_sum
	_test_verify_exact()
	_test_exact_never_drops()
	_test_exact_snapshots()
	print("belt_group_verify_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)


## served: the bridge has answered a `gre` (a `gr` came; belt_items.gd sets it): only then may a read wait for one.
func _fresh_native_exact(use_gre: bool, served := true) -> RefCounted:
	var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
	nat.edge_mode = BeltSim.EDGE_STOP
	nat.verify_exact = true
	nat.exact_gre = use_gre
	nat.exact_gr_served = use_gre and served
	return nat


## (--belt-verify-exact) Exact verify-before-apply on BeltSimNative:
## 1) 0/256 and 1/256 match -> 0 rewrites + ID remap + case 4 (sh) hold timestamp preserved;
## 2) 8/256 (1-tick) drift rejected -> gre request or atomic whole-line swap;
## 3) provisional ID adoption before exact compare;
## 4) standalone partial fallback (exact_gre = false) -> _apply_load + sibling bre + verify_exact_partial_fb.
func _test_verify_exact() -> void:
	var keys := PackedInt64Array(KEYS)
	# 1. Exact 0/256 and 1/256 match on sl, pc, gr -> 0 rewrites + ID remap.
	var x: RefCounted = _fresh_native_exact(true)
	_setup(x)
	for key in KEYS:
		x.set_lane_group(key, 400, 0)
	x.verify_stats(true)
	x.take_changes()
	# 0/256 exact match on sl
	x.load_lane(400, 110, PackedInt64Array([21, 1, 0, 1, 22, 1, 64, 1, 23, 1, 128, 1, 24, 1, 192, 1]))
	x.step_to(110)
	var st: Dictionary = x.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 1 and int(st["verify_exact_mismatch"]) == 0 and int(st["read_applied"]) == 0 and int(st["remap"]) == 4,
		"exact 0/256 sl match -> 0 rewrites + remap: %s" % [st])
	check(x.lane_items(400) == PackedInt64Array([4, 21, 1, 0, 22, 1, 64, 23, 1, 128, 24, 1, 192]),
		"exact 0/256 sl kept positions and remapped ids: %s" % [x.lane_items(400)])
	check(x.verified_at(400) == 110, "exact 0/256 stamped verified_at")
	check(x.take_exact_gre().is_empty(), "exact 0/256 queued no gre")
	# 1/256 rounding guard match on sl (positions stay at 0, 64, 128, 192)
	x.load_lane(400, 111, PackedInt64Array([31, 1, 1, 1, 32, 1, 65, 1, 33, 1, 129, 1, 34, 1, 193, 1]))
	x.step_to(111)
	st = x.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 1 and int(st["verify_exact_mismatch"]) == 0 and int(st["read_applied"]) == 0 and int(st["remap"]) == 4,
		"exact 1/256 sl match -> 0 rewrites + remap: %s" % [st])
	check(x.lane_items(400) == PackedInt64Array([4, 31, 1, 0, 32, 1, 64, 33, 1, 128, 34, 1, 192]),
		"exact 1/256 sl did not move items: %s" % [x.lane_items(400)])
	# 1/256 rounding guard match on pc (check_lane)
	x.take_changes()
	x.check_lane(400, 112, 4, 1, 193, 31, 34)
	x.step_to(112)
	st = x.verify_stats(true)
	var ch: Dictionary = x.take_changes()
	check(int(st["verify_exact_ok"]) == 1 and int(st["verify_exact_mismatch"]) == 0 and (ch["mismatch"] as PackedInt64Array).is_empty(),
		"exact 1/256 pc match: %s mismatch=%s" % [st, ch["mismatch"]])
	# 1/256 rounding guard match on gr (load_group)
	x.load_group(113, 400, PackedInt64Array([400, 4, 41, 1, 1, 1, 42, 1, 65, 1, 43, 1, 129, 1, 44, 1, 193, 1, 300, 1, 45, 2, 1, 1, 200, 0]))
	x.step_to(113)
	st = x.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 1 and int(st["verify_exact_mismatch"]) == 0 and int(st["group_applied"]) == 0,
		"exact 1/256 gr match -> 0 rewrites: %s" % [st])
	check(x.lane_items(400) == PackedInt64Array([4, 41, 1, 0, 42, 1, 64, 43, 1, 128, 44, 1, 192]),
		"exact 1/256 gr remapped ids in place: %s" % [x.lane_items(400)])

	# 1b. case 4 (sh) exact match preserves _in_holds[ri] = tick so splitter input stays held.
	var hsim: RefCounted = _fresh_native_exact(true)
	hsim.hold_inputs = true
	hsim.splitter_fix = true
	var sp_u := 200
	var in0 := sp_u * 8 + 1
	var in1 := sp_u * 8 + 2
	var out0 := sp_u * 8 + 3
	var out1 := sp_u * 8 + 4
	hsim.set_lane(in0, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 0), Vector2i(64, 0), Vector2i(128, 0), 0, 0)
	hsim.set_lane(in1, BeltSim.SPLIT_IN, 128, 8, Vector2i(0, 64), Vector2i(64, 64), Vector2i(128, 64), 0, 0)
	hsim.set_lane(out0, BeltSim.SPLIT_OUT, 128, 8, Vector2i(-128, 0), Vector2i(-64, 0), Vector2i(0, 0), 0, 0)
	hsim.set_lane(out1, BeltSim.SPLIT_OUT, 128, 8, Vector2i(-128, 64), Vector2i(-64, 64), Vector2i(0, 64), 0, 0)
	hsim.step_to(100)
	hsim.load_lane(in0, 100, PackedInt64Array([91, 1, 24, 1]))
	hsim.step_to(101)
	hsim.verify_stats(true)
	hsim.hold_input(in0, 102, PackedInt64Array([92, 1, 9, 1]))
	hsim.step_to(102)
	st = hsim.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 1 and int(st["remap"]) == 1 and (hsim.lane_items(in0) as PackedInt64Array)[1] == 92,
		"exact sh match -> remap + ok: %s %s" % [st, hsim.lane_items(in0)])
	hsim.step_to(104)
	check(hsim.lane_items(in0) == PackedInt64Array([1, 92, 1, 0]) and hsim.lane_items(out0) == PackedInt64Array([0]),
		"exact sh match preserved _in_holds (input stayed held, did not cross): in0=%s out0=%s" % [hsim.lane_items(in0), hsim.lane_items(out0)])

	# 2. 8/256 (1-tick) drift rejected -> gre request on partial line, then atomic swap on gr; and B1 atomic whole-line rebuild.
	x = _fresh_native_exact(true)
	_setup(x)
	for key in KEYS:
		x.set_lane_group(key, 400, 0)
	var before_l: Array = _lanes(x)
	x.verify_stats(true)
	x.take_changes()
	x.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	x.step_to(110)
	st = x.verify_stats(true)
	check(int(st["verify_exact_ok"]) == 0 and int(st["verify_exact_mismatch"]) == 1 and int(st["read_applied"]) == 0,
		"8/256 sl drift rejected (never skipped): %s" % [st])
	check(_lanes(x) == before_l, "8/256 partial-line mismatch left line untouched while waiting for gre")
	check(x.take_exact_gre() == PackedInt64Array([400]) and x.take_exact_gre().is_empty(),
		"8/256 partial-line mismatch queued gre once")
	# 8/256 pc drift rejected too -> gre
	x.check_lane(400, 111, 4, 8, 200, 11, 14)
	x.step_to(111)
	st = x.verify_stats(true)
	ch = x.take_changes()
	check(int(st["verify_exact_ok"]) == 0 and int(st["verify_exact_mismatch"]) == 1 and (ch["mismatch"] as PackedInt64Array).is_empty(),
		"8/256 pc drift rejected -> gre (no bre): %s" % [st])
	check(x.take_exact_gre() == PackedInt64Array([400]), "8/256 pc mismatch queued gre")
	# Delivering gr replaces atomically
	x.load_group(112, 400, PackedInt64Array([400, 4, 21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1, 300, 1, 25, 2, 8, 1, 200, 0]))
	x.step_to(112)
	st = x.verify_stats(true)
	check(int(st["verify_exact_mismatch"]) == 1 and int(st["group_applied"]) == 1,
		"gr mismatch swapped whole group atomically: %s" % [st])
	check(x.lane_items(400) == PackedInt64Array([4, 21, 1, 8, 22, 1, 72, 23, 1, 136, 24, 1, 200])
		and x.lane_items(300) == PackedInt64Array([1, 25, 1, 8]), "gr replaced line items: %s %s" % [x.lane_items(400), x.lane_items(300)])

	# 2b. B1 atomic whole-line rebuild when all lanes of L->lanes have reads at `now`
	x = _fresh_native_exact(true)
	_setup(x)
	for key in KEYS:
		x.set_lane_group(key, 400, 0)
	x.verify_stats(true)
	x.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	x.load_lane(300, 110, PackedInt64Array([25, 2, 8, 1]))
	x.load_lane(200, 110, PackedInt64Array())
	x.step_to(110)
	st = x.verify_stats(true)
	check(int(st["verify_exact_mismatch"]) == 1 and int(st["group_applied"]) == 1 and x.take_exact_gre().is_empty(),
		"B1 all-lane reads at now rebuilt whole line atomically once without gre: %s" % [st])
	check(x.lane_items(400) == PackedInt64Array([4, 21, 1, 8, 22, 1, 72, 23, 1, 136, 24, 1, 200])
		and x.lane_items(300) == PackedInt64Array([1, 25, 1, 8]), "B1 atomic rebuild updated all lanes")

	# 2c. BeltGroups.after_step drains take_exact_gre() into gre when exact_on = true (even with atomic_on = false)
	var was_exact := BeltGroups.exact_on
	var was_atomic2 := BeltGroups.atomic_on
	var was_sum2 := BeltGroups.sum_on
	BeltGroups.exact_on = true
	BeltGroups.atomic_on = false
	BeltGroups.sum_on = false
	x = _fresh_native_exact(true)
	_setup(x)
	var gx := BeltGroups.new()
	gx.take({"lg": [400, 0, 3, 400, 300, 200]}, 100)
	gx.push_groups(x)
	gx.last_k = 110
	x.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	x.step_to(110)
	check(gx.after_step(x) == PackedInt64Array([400]), "BeltGroups.after_step drains take_exact_gre into gre")
	BeltGroups.exact_on = was_exact
	BeltGroups.atomic_on = was_atomic2
	BeltGroups.sum_on = was_sum2

	# 3. Provisional ID adoption before exact compare
	x = _fresh_native_exact(true)
	x.set_lane(929, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	x.step_to(100)
	x.load_lane(929, 100, PackedInt64Array())
	x.step_to(101)
	x.take_changes()
	x.verify_stats(true)
	x.pred_put_at(105, 929, BeltSim.PRED_UID0 + 1, 120, 1, 120)
	x.step_to(105)
	x.take_changes()
	x.load_lane(929, 106, PackedInt64Array([5001, 120, 112, 1]))
	x.step_to(106)
	st = x.verify_stats(true)
	ch = x.take_changes()
	var gone: PackedInt64Array = ch["gone"]
	var why: PackedInt32Array = ch["gone_why"]
	var at := gone.find(BeltSim.PRED_UID0 + 1)
	check(int(st["verify_exact_ok"]) == 1 and int(st["verify_exact_mismatch"]) == 0 and int(st["read_applied"]) == 0,
		"provisional ID adopted before exact compare -> 0 rewrites: %s" % [st])
	check(x.lane_items(929) == PackedInt64Array([1, 5001, 1, 112]) and at >= 0 and why[at] == 1,
		"provisional ID swapped cleanly (why 1): items=%s gone=%s why=%s" % [x.lane_items(929), gone, why])

	# 4. Standalone partial fallback when grp_read is off (exact_gre = false)
	x = _fresh_native_exact(false)
	_setup(x)
	for key in KEYS:
		x.set_lane_group(key, 400, 0)
	x.verify_stats(true)
	x.take_changes()
	x.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	x.step_to(110)
	st = x.verify_stats(true)
	ch = x.take_changes()
	var mm: PackedInt64Array = ch["mismatch"]
	check(int(st["verify_exact_partial_fb"]) == 1 and int(st["read_applied"]) == 1 and x.take_exact_gre().is_empty(),
		"partial fallback (exact_gre=false) applied load + counted partial_fb: %s" % [st])
	check(300 in mm and 200 in mm and not (400 in mm),
		"partial fallback queued bre for sibling lanes [300, 200]: %s" % [mm])
	check(x.lane_items(400) == PackedInt64Array([4, 21, 1, 8, 22, 1, 72, 23, 1, 136, 24, 1, 200]),
		"partial fallback updated lane 400: %s" % [x.lane_items(400)])
	# pc mismatch with exact_gre=false queues bre for the lane (at tick 111 items moved 8 -> 0..192, so 8..200 is 8/256 drift)
	x.check_lane(400, 111, 4, 8, 200, 21, 24)
	x.step_to(111)
	st = x.verify_stats(true)
	ch = x.take_changes()
	check(int(st["verify_exact_mismatch"]) == 1 and (400 in (ch["mismatch"] as PackedInt64Array)) and x.take_exact_gre().is_empty(),
		"pc 8/256 mismatch with exact_gre=false queues bre: %s %s" % [st, ch["mismatch"]])
	_test_verify_exact_recovery()


func _setup_n_groups(sim: Object, n_groups: int) -> Array:
	sim.step_to(100)
	var gids: Array = []
	for gi in n_groups:
		var base_y := gi * 256
		var k0 := 1000 + gi * 10 + 1
		var k1 := 1000 + gi * 10 + 2
		sim.set_lane(k0, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, base_y), Vector2i(-384, base_y), Vector2i(-256, base_y), 0, 0)
		sim.set_lane(k1, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, base_y), Vector2i(-128, base_y), Vector2i(0, base_y), 0, k0)
		var u_base := (gi + 1) * 100
		sim.load_lane(k0, 100, PackedInt64Array([u_base + 1, 1, 0, 1, u_base + 2, 1, 64, 1, u_base + 3, 1, 128, 1, u_base + 4, 1, 192, 1]))
		sim.load_lane(k1, 100, PackedInt64Array([u_base + 5, 2, 0, 1]))
		gids.append([k0, k1])
	sim.step_to(101)
	return gids


func _test_verify_exact_recovery() -> void:
	var keys := PackedInt64Array(KEYS)
	var was_exact := BeltGroups.exact_on
	var was_atomic := BeltGroups.atomic_on
	var was_sum := BeltGroups.sum_on
	BeltGroups.exact_on = true
	BeltGroups.atomic_on = false
	BeltGroups.sum_on = false

	# 5a. Multi-step with sum_on=false: 2nd mismatch within 60t settles into _vuns (reads never dropped), expires past 60t.
	var sim: RefCounted = _fresh_native_exact(true)
	_setup(sim)
	var g := BeltGroups.new()
	g.take({"lg": [400, 0, 3, 400, 300, 200]}, 100)
	g.push_groups(sim)
	g.last_k = 110
	sim.verify_stats(true)
	# 1st partial mismatch at 110 -> asked once, backoff [170, 60].
	sim.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	sim.step_to(110)
	check(g.after_step(sim) == PackedInt64Array([400]) and g.backoff[400] == [170, 60],
		"exact+sum=false 1st mismatch asked gre: backoff=%s" % [g.backoff])
	# Deliver matching gr at 111 so reads.erase(400) completes.
	g.take_gr({"gr": [400, 111, 2, 0, 400, 4, 21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]}, sim)
	g.take_gr({"gr": [400, 111, 2, 1, 300, 1, 15, 2, 0, 1]}, sim)
	sim.step_to(111)
	check(not g.reads.has(400), "exact+sum=false gr delivered and cleared active read")
	# 2nd partial mismatch at 130 (< 170) -> held unsettled AND _vuns pushed to sim.
	g.last_k = 130
	sim.load_lane(400, 130, PackedInt64Array([31, 1, 16, 1, 32, 1, 80, 1, 33, 1, 144, 1, 34, 1, 208, 1]))
	sim.step_to(130)
	check(g.after_step(sim).is_empty() and g.unsettled.has(400) and int(g.vstats.get("unsettled", 0)) == 1,
		"exact+sum=false 2nd mismatch within 60t -> unsettled: %s" % [g.vstats])
	# Subsequent partial sl and pc on unsettled group 400 must apply cleanly (never silently dropped!).
	sim.verify_stats(true)
	sim.take_changes()
	sim.load_lane(400, 135, PackedInt64Array([41, 1, 24, 1, 42, 1, 88, 1, 43, 1, 152, 1, 44, 1, 216, 1]))
	sim.step_to(135)
	var st_u: Dictionary = sim.verify_stats(true)
	var ch_u: Dictionary = sim.take_changes()
	check(int(st_u["verify_exact_partial_fb"]) == 1 and int(st_u["read_applied"]) == 1
		and (sim.lane_items(400) as PackedInt64Array)[1] == 41 and sim.take_exact_gre().is_empty(),
		"exact+unsettled sl falls back to apply_load instead of dropping: %s items=%s" % [st_u, sim.lane_items(400)])
	check(300 in (ch_u["mismatch"] as PackedInt64Array), "exact+unsettled sl queued sibling bre: %s" % [ch_u["mismatch"]])
	sim.check_lane(400, 136, 4, 8, 200, 41, 44)
	sim.step_to(136)
	var st_pc: Dictionary = sim.verify_stats(true)
	var ch_pc: Dictionary = sim.take_changes()
	check(int(st_pc["verify_exact_mismatch"]) == 1 and (400 in (ch_pc["mismatch"] as PackedInt64Array))
		and sim.take_exact_gre().is_empty(),
		"exact+unsettled pc falls back to apply_check (bre) instead of dropping: %s %s" % [st_pc, ch_pc["mismatch"]])
	# Past 60t (>= 170) with sum_on=false: unsettled expires, _vuns clears, next mismatch asks gre with doubled gap 120.
	g.last_k = 171
	check(g.after_step(sim).is_empty() and not g.unsettled.has(400) and int(g.vstats.get("settled", 0)) == 1,
		"exact+sum=false past 60t expires unsettled hold without sum_on: %s" % [g.vstats])
	g.last_k = 172
	sim.load_lane(400, 172, PackedInt64Array([51, 1, 32, 1, 52, 1, 96, 1, 53, 1, 160, 1, 54, 1, 224, 1]))
	sim.step_to(172)
	check(g.after_step(sim) == PackedInt64Array([400]) and g.backoff[400] == [172 + 120, 120],
		"exact+sum=false after expiry re-enables gre and doubles backoff: %s" % [g.backoff])

	# 5b. > READ_RATE batch recovery with sum_on=false: 6 groups mismatch -> 4 asked, 2 rate-held; partial reads not dropped;
	#     after READ_RATE_TICKS window rolls over, rate-held groups recover and ask gre.
	var rsim: RefCounted = _fresh_native_exact(true)
	var grps := _setup_n_groups(rsim, 6)
	var rg := BeltGroups.new()
	var lg_arr: Array = []
	for gk: Array in grps:
		lg_arr.append_array([gk[0], 0, 2, gk[0], gk[1]])
	rg.take({"lg": lg_arr}, 100)
	rg.push_groups(rsim)
	rg.last_k = 110
	for gi in 6:
		var k0 := int(grps[gi][0])
		var ub := (gi + 1) * 100
		rsim.load_lane(k0, 110, PackedInt64Array([ub + 11, 1, 8, 1, ub + 12, 1, 72, 1, ub + 13, 1, 136, 1, ub + 14, 1, 200, 1]))
	rsim.step_to(110)
	var asked1: PackedInt64Array = rg.after_step(rsim)
	check(asked1.size() == BeltGroups.READ_RATE and rg.unsettled.size() == 2 and int(rg.vstats.get("reads_rate_held", 0)) == 2,
		"exact > READ_RATE: 4 asked, 2 rate-held in unsettled (%s, unsettled=%s, vstats=%s)" % [asked1, rg.unsettled, rg.vstats])
	# Rate-held groups (indices 4, 5) have _vuns set while in rate window, so partial reads apply cleanly.
	var held_gid := int(rg.unsettled.keys()[0])
	rsim.verify_stats(true)
	rsim.load_lane(held_gid, 120, PackedInt64Array([9901, 1, 16, 1]))
	rsim.step_to(120)
	var st_rh: Dictionary = rsim.verify_stats(true)
	check(int(st_rh["verify_exact_partial_fb"]) == 1 and int(st_rh["read_applied"]) == 1
		and (rsim.lane_items(held_gid) as PackedInt64Array)[1] == 9901 and rsim.take_exact_gre().is_empty(),
		"exact rate-held group applies partial read instead of dropping: %s" % [st_rh])
	# Advance past READ_RATE_TICKS (110 + 60 = 170): rate-held groups settle and can ask gre again.
	rg.last_k = 175
	rg.after_step(rsim)
	check(rg.unsettled.is_empty(), "exact > READ_RATE: after 60t window rate-held groups clear unsettled (%s)" % [rg.unsettled])
	rsim.load_lane(held_gid, 176, PackedInt64Array([9902, 1, 24, 1]))
	rsim.step_to(176)
	rg.last_k = 176
	var asked2: PackedInt64Array = rg.after_step(rsim)
	check(held_gid in asked2, "exact > READ_RATE: recovered group asks gre on next mismatch (%s)" % [asked2])

	# 5c. reads_timed_out fallback when grp_read is off: repeated gre timeouts disable exact_gre so reads never drop;
	#     receiving gr clears gre_unavailable and restores exact_gre.
	var tsim: RefCounted = _fresh_native_exact(true)
	_setup(tsim)
	var tg := BeltGroups.new()
	tg.take({"lg": [400, 0, 3, 400, 300, 200]}, 100)
	tg.push_groups(tsim)
	tg.last_k = 110
	tsim.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	tsim.step_to(110)
	check(tg.after_step(tsim) == PackedInt64Array([400]), "timeout fallback: 1st ask at 110")
	tg.last_k = 141
	check(tg.after_step(tsim) == PackedInt64Array([400]), "timeout fallback: 1st re-ask at 141")
	tg.last_k = 172
	check(tg.after_step(tsim).is_empty() and int(tg.vstats.get("reads_timed_out", 0)) == 1, "timeout fallback: 1st timeout at 172")
	# 2nd cycle times out -> gre_unavailable = true and tsim.exact_gre = false.
	tg.last_k = 173
	tsim.load_lane(400, 173, PackedInt64Array([31, 1, 8, 1, 32, 1, 72, 1, 33, 1, 136, 1, 34, 1, 200, 1]))
	tsim.step_to(173)
	check(tg.after_step(tsim) == PackedInt64Array([400]), "timeout fallback: 2nd ask at 173")
	tg.last_k = 204
	check(tg.after_step(tsim) == PackedInt64Array([400]), "timeout fallback: 2nd re-ask at 204")
	tsim.step_to(235)
	tg.last_k = 235
	check(tg.after_step(tsim).is_empty() and tg.gre_unavailable and tsim.get("exact_gre") == false,
		"timeout fallback: repeated timeouts set gre_unavailable and exact_gre=false (unavail=%s exact_gre=%s)" % [tg.gre_unavailable, tsim.get("exact_gre")])
	# Subsequent partial sl and pc apply cleanly without dropping reads.
	tsim.verify_stats(true)
	tsim.take_changes()
	tsim.load_lane(400, 236, PackedInt64Array([61, 1, 16, 1, 62, 1, 80, 1, 63, 1, 144, 1, 64, 1, 208, 1]))
	tsim.step_to(236)
	var st_to: Dictionary = tsim.verify_stats(true)
	check(int(st_to["verify_exact_partial_fb"]) == 1 and int(st_to["read_applied"]) == 1
		and (tsim.lane_items(400) as PackedInt64Array)[1] == 61 and tsim.take_exact_gre().is_empty(),
		"timeout fallback: partial sl applied cleanly with 0 reads dropped: %s" % [st_to])
	# Delivering gr later clears gre_unavailable and restores exact_gre.
	tg.take_gr({"gr": [400, 237, 2, 0, 400, 4, 61, 1, 16, 1, 62, 1, 80, 1, 63, 1, 144, 1, 64, 1, 208, 1]}, tsim)
	tg.take_gr({"gr": [400, 237, 2, 1, 300, 1, 15, 2, 0, 1]}, tsim)
	check(not tg.gre_unavailable and tsim.get("exact_gre") == true,
		"timeout fallback: gr receipt clears gre_unavailable and restores exact_gre=true")

	# 5d. _vexact_check respects _is_load_held(L, tick) before queuing gre or counting mismatch.
	var lsim: RefCounted = _fresh_native_exact(true)
	_setup(lsim)
	for key in KEYS:
		lsim.set_lane_group(key, 400, 0)
	lsim.load_hold = true
	lsim.set_load_state(true, false)
	lsim.verify_stats(true)
	lsim.check_lane(400, 110, 99, 0, 0, 0, 0)
	lsim.step_to(110)
	var st_lh: Dictionary = lsim.verify_stats(true)
	check(int(st_lh["verify_exact_mismatch"]) == 0 and lsim.take_exact_gre().is_empty(),
		"_vexact_check skips mismatch while _is_load_held is true: %s" % [st_lh])

	# 5e. atomic_on=true + exact_on=true + gre_unavailable=true: after_step disables exact_gre and asks no gre (even for atomic mis).
	var asim: RefCounted = _fresh_native_exact(true)
	_setup(asim)
	asim.verify_summary = true
	var ag := BeltGroups.new()
	ag.take({"lg": [400, 0, 3, 400, 300, 200]}, 100)
	ag.push_groups(asim)
	BeltGroups.atomic_on = true
	BeltGroups.exact_on = true
	BeltGroups.sum_on = true
	ag.gre_unavailable = true
	ag.last_k = 110
	var bad_sum: PackedInt64Array = asim.group_summary(keys, false)
	asim.add_claim(110, 400, bad_sum[0] + 1, bad_sum[2], bad_sum[3], keys)
	asim.load_lane(400, 110, PackedInt64Array([21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]))
	asim.step_to(110)
	var ask_unavail: PackedInt64Array = ag.after_step(asim)
	check(ask_unavail.is_empty() and asim.get("exact_gre") == false,
		"atomic+exact+gre_unavailable: after_step asks no gre and sets exact_gre=false (ask=%s exact_gre=%s)" % [ask_unavail, asim.get("exact_gre")])
	# Subsequent partial sl applies via partial fallback instead of dropping.
	asim.verify_stats(true)
	asim.load_lane(400, 111, PackedInt64Array([31, 1, 8, 1, 32, 1, 72, 1, 33, 1, 136, 1, 34, 1, 200, 1]))
	asim.step_to(111)
	var st_au: Dictionary = asim.verify_stats(true)
	check(int(st_au["verify_exact_partial_fb"]) == 1 and int(st_au["read_applied"]) == 1
		and (asim.lane_items(400) as PackedInt64Array)[1] == 31 and asim.take_exact_gre().is_empty(),
		"atomic+exact+gre_unavailable: partial sl applies instead of dropping: %s" % [st_au])
	# Delivering gr clears gre_unavailable and restores exact_gre=true.
	ag.take_gr({"gr": [400, 112, 2, 0, 400, 4, 31, 1, 8, 1, 32, 1, 72, 1, 33, 1, 136, 1, 34, 1, 200, 1]}, asim)
	ag.take_gr({"gr": [400, 112, 2, 1, 300, 1, 15, 2, 0, 1]}, asim)
	check(not ag.gre_unavailable and asim.get("exact_gre") == true,
		"atomic+exact+gre_unavailable: gr receipt clears gre_unavailable and restores exact_gre=true")

	BeltGroups.exact_on = was_exact
	BeltGroups.atomic_on = was_atomic
	BeltGroups.sum_on = was_sum


const DRIFT := [21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1]
const DRIFT_ITEMS := [4, 21, 1, 8, 22, 1, 72, 23, 1, 136, 24, 1, 200]


func _grouped_exact(use_gre: bool, served: bool) -> RefCounted:
	var x: RefCounted = _fresh_native_exact(use_gre, served)
	_setup(x)
	for key in KEYS:
		x.set_lane_group(key, 400, 0)
	x.verify_stats(true)
	x.take_changes()
	return x


## --belt-verify-exact never drops a read for good: a partial line's read that disagrees waits for the group's
## whole read only once the bridge serves them, never for an unsettled group, at most EXACT_WAIT (30) ticks, and
## a lane read every tick takes a read at once after 30 ticks of waiting.
func _test_exact_never_drops() -> void:
	# (a) Bridge without grp_read (no `gr` ever came): the read applies at once, the gre still asked.
	var x: RefCounted = _grouped_exact(true, false)
	x.load_lane(400, 110, PackedInt64Array(DRIFT))
	x.step_to(110)
	var st: Dictionary = x.verify_stats(true)
	check(int(st["read_applied"]) == 1 and int(st["verify_exact_waited"]) == 0 and x.lane_items(400) == PackedInt64Array(DRIFT_ITEMS),
		"exact, bridge without grp_read: the read applied at once: %s %s" % [st, x.lane_items(400)])
	check(x.take_exact_gre() == PackedInt64Array([400]), "exact, bridge without grp_read: the gre still asked")
	# (b) The group unsettled (backed off or ask cap reached): applied as before.
	x = _grouped_exact(true, true)
	x.set_lanes_unsettled(PackedInt64Array(KEYS), true)
	x.load_lane(400, 110, PackedInt64Array(DRIFT))
	x.step_to(110)
	st = x.verify_stats(true)
	check(int(st["read_applied"]) == 1 and int(st["verify_exact_waited"]) == 0 and x.lane_items(400) == PackedInt64Array(DRIFT_ITEMS)
		and x.take_exact_gre().is_empty(), "exact, unsettled group (back-off or ask cap): the read applied, no gre: %s" % [st])
	# (c) Served, but no `gr` comes: the read waits, then is applied EXACT_WAIT (30) ticks later as of its own tick.
	x = _grouped_exact(true, true)
	var before_l: Array = _lanes(x)
	x.load_lane(400, 110, PackedInt64Array(DRIFT))
	x.step_to(110)
	st = x.verify_stats(true)
	check(int(st["verify_exact_waited"]) == 1 and int(st["read_applied"]) == 0 and _lanes(x) == before_l and x.exact_waiting() == 1,
		"exact, served: the partial line's read waits for the gr: %s" % [st])
	x.step_to(139)
	check(_lanes(x) == before_l and x.exact_waiting() == 1, "exact: still waiting before 30 ticks")
	x.step_to(140)
	st = x.verify_stats(true)
	check(int(st["verify_exact_released"]) == 1 and int(st["read_applied"]) == 1 and x.exact_waiting() == 0
		and x.lane_items(400) == PackedInt64Array(DRIFT_ITEMS),
		"exact: no gr in 30 ticks -> the read released and applied: %s %s" % [st, x.lane_items(400)])
	# (d) A lane read every tick, none answered: after 30 ticks of waiting a read applies at once.
	x = _grouped_exact(true, true)
	var applied_at := -1
	var applied_items := PackedInt64Array()
	for t in range(110, 150):
		var items := PackedInt64Array(DRIFT)
		x.load_lane(400, t, items)
		x.step_to(t)
		st = x.verify_stats(true)
		if applied_at < 0 and int(st["read_applied"]) > 0:
			applied_at = t
			applied_items = x.lane_items(400)
	check(applied_at >= 110 and applied_at <= 141 and applied_items == PackedInt64Array(DRIFT_ITEMS),
		"exact: a lane read every tick takes a read within 31 ticks (at %d): %s" % [applied_at, applied_items])
	# (e) The gr arrives in time: the whole line swapped once, the waiting read dropped when its time comes.
	x = _grouped_exact(true, true)
	x.load_lane(400, 110, PackedInt64Array(DRIFT))
	x.step_to(110)
	x.load_group(115, 400, PackedInt64Array([400, 4, 21, 1, 8, 1, 22, 1, 72, 1, 23, 1, 136, 1, 24, 1, 200, 1, 300, 1, 25, 2, 8, 1, 200, 0]))
	x.step_to(115)
	var after_gr: Array = _lanes(x)
	x.step_to(150)
	st = x.verify_stats(true)
	check(int(st["group_applied"]) == 1 and int(st["verify_exact_release_dropped"]) == 1 and int(st["read_applied"]) == 0
		and x.exact_waiting() == 0 and after_gr[0] == PackedInt64Array(DRIFT_ITEMS) and after_gr[1] == PackedInt64Array([1, 25, 1, 8]),
		"exact: the gr swapped the line once and the waiting read was dropped: %s %s" % [st, after_gr])
	# (f) A check that waited and found nothing: its lane asked for (a mismatch) after 30 ticks.
	x = _grouped_exact(true, true)
	x.check_lane(400, 110, 4, 8, 200, 11, 14)
	x.step_to(110)
	var ch: Dictionary = x.take_changes()
	check((ch["mismatch"] as PackedInt64Array).is_empty() and x.exact_waiting() == 1, "exact: a disagreeing check waits for the gr")
	x.step_to(140)
	ch = x.take_changes()
	check(400 in (ch["mismatch"] as PackedInt64Array) and x.exact_waiting() == 0,
		"exact: no gr in 30 ticks -> the waiting check asks its lane (bre): %s" % [ch["mismatch"]])


## --belt-verify-exact with --belt-walk-handover: a lane whose first read agrees exactly, and the lanes a
## group read fills, count as loaded (has_snapshot), so the hand-over square stops waiting for them.
func _test_exact_snapshots() -> void:
	var x: RefCounted = _fresh_native_exact(true)
	x.walk_handover = true
	x.set_lane(400, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	x.set_lane_group(400, 400, 0)
	x.step_to(100)
	x.load_lane(400, 100, PackedInt64Array())
	x.step_to(100)
	check(x.has_snapshot(400), "snapshots: an exact-agreeing first read marks the lane loaded")
	var y: RefCounted = _fresh_native_exact(true)
	y.walk_handover = true
	y.step_to(100)
	y.set_lane(400, BeltSim.STRAIGHT, 256, 8, Vector2i(-768, 0), Vector2i(-640, 0), Vector2i(-512, 0), 0, 0)
	y.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 400)
	y.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
	for key in KEYS:
		y.set_lane_group(key, 400, 0)
	y.step_to(101)
	y.load_group(102, 400, PackedInt64Array([400, 1, 21, 1, 0, 1, 300, 1, 25, 2, 8, 1, 200, 0]))
	y.step_to(102)
	check(y.has_snapshot(400) and y.has_snapshot(300) and y.has_snapshot(200),
		"snapshots: a group read marks every lane it fills loaded")
	y.walk_handover = false
	check(not y.has_snapshot(400) and y.take_loaded_lanes().is_empty(), "snapshots: walk_handover off keeps nothing")
	var z: RefCounted = _fresh_native_exact(false)
	_setup(z)
	check(not z.has_snapshot(400) and z.take_loaded_lanes().is_empty(), "snapshots: never kept with walk_handover off")
