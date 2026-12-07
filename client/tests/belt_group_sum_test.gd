extends SceneTree
## (belt-predict P6) The lane groups' summaries (`bs` gs, belt_groups.gd): the simulation's read-only lane_items (both
## twins alike), a summary made from it as the bridge makes one (belt_sim_group_sum.lua: count, front uid, front pos,
## hash over the lanes front first; light: front and back lanes), and the compare at the summary's tick (agree,
## mismatch, late, still waiting). Nothing here changes the simulation.
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_group_sum_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltGroups := preload("res://scripts/world/belt_groups.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _sims() -> Array:
	var gd := BeltSim.new()
	gd.edge_mode = BeltSim.EDGE_STOP
	var out: Array = [gd]
	if NativeLibrary.ensure() and ClassDB.class_exists("BeltSimNative"):
		var nat: RefCounted = ClassDB.instantiate("BeltSimNative")
		if nat.has_method("lane_items"):
			nat.edge_mode = BeltSim.EDGE_STOP
			out.append(nat)
		else:
			printerr("FAIL: BeltSimNative has no lane_items (DLL not rebuilt)")
			fails += 1
	return out


## The bridge's hash over [kind, stack] pairs, front first (belt-predict P7: what is drawn, no ids).
func _khash(pairs: Array) -> int:
	var h := 0
	for p: Array in pairs:
		h = (h * 31 + int(p[0]) * 8 + mini(4, int(p[1]))) % 2147483648
	return h


## The bridge's id hash over [uid, stack] pairs, front first (logs only).
func _hash(pairs: Array) -> int:
	var h := 0
	for p: Array in pairs:
		h = (h * 31 + int(p[0]) * 4 + mini(4, int(p[1]))) % 2147483648
	return h


func _initialize() -> void:
	var sims := _sims()
	check(sims.size() == 2, "both simulations (GDScript and C++) to test")
	for sim: RefCounted in sims:
		var name := "native" if sim.get_class() == "BeltSimNative" else "gd"
		sim.step_to(100)
		# Lane 300 ([-512..-256], the front: leads nowhere, items stand) fed by lane 200.
		sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 0)
		sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
		sim.load_lane(300, 100, PackedInt64Array([11, 1, 0, 1, 12, 1, 64, 3]))
		sim.load_lane(200, 100, PackedInt64Array([13, 1, 128, 1]))
		sim.step_to(101)
		var a: PackedInt64Array = sim.lane_items(300)
		var b: PackedInt64Array = sim.lane_items(200)
		check(a == PackedInt64Array([2, 11, 1, 0, 12, 3, 64]), "%s: lane_items of the front lane: count, then uid, stack, pos front first: %s" % [name, a])
		check(b.size() == 4 and b[0] == 1 and b[1] == 13 and b[2] == 1 and b[3] < 128, "%s: lane_items of the lane behind (its item moved on): %s" % [name, b])
		check(sim.lane_items(999).is_empty(), "%s: lane_items of a lane not known: []" % name)
		var g := BeltGroups.new()
		g.take({"lg": [300, 0, 2, 300, 200]}, 100)
		var want_h := _khash([[1, 1], [1, 3], [1, 1]])
		var id_h := _hash([[11, 1], [12, 3], [13, 1]])
		var full := BeltGroups.summary_of(sim, g.members[300], false)
		check(full == PackedInt64Array([3, id_h, 0, want_h, 8]), "%s: the full summary as the bridge makes it (count, id hash, front along the group, kinds' hash, step): %s want %s" % [name, full, want_h])
		var light := BeltGroups.summary_of(sim, g.members[300], true)
		check(light == full, "%s: the light summary of a two-lane group is its front and back lanes, all of it: %s" % [name, light])
		# The compare: one agreeing (full), one with a wrong hash, a light one agreeing, a late one, one still ahead.
		BeltGroups.sum_log_on = true
		var tick := int(sim.tick)
		g.take_gs({"gs": [300, tick, 3, id_h, 0, want_h, 300, tick, 3, id_h, 0, want_h + 1, 300, tick, -4, id_h, 0, want_h,
			300, tick - 5, 3, id_h, 0, want_h, 300, tick + 20, 3, id_h, 0, want_h]})
		check(g.pending_ticks(tick - 1, tick + 30) == PackedInt64Array([tick, tick + 20]),
			"%s: the summaries' ticks the job steps to: %s" % [name, g.pending_ticks(tick - 1, tick + 30)])
		g.compare_due(sim, tick, {})
		var t: Dictionary = g.sum_total
		check(int(t.get("full_agree", 0)) == 1 and int(t.get("full_mismatch", 0)) == 1 and int(t.get("light_agree", 0)) == 1
			and int(t.get("full_late", 0)) == 1 and int(t.get("full_by_hash", 0)) == 1,
			"%s: agree, mismatch (by its hash), light agree, late counted: %s" % [name, t])
		check(g.pending.size() == 1 and int(g.pending[0][0]) == tick + 20, "%s: the summary ahead still waits: %s" % [name, g.pending])
		check(int(sim.tick) == tick and sim.lane_items(300) == a, "%s: the compare changed nothing" % name)
		# A lane read on the summary's tick: an agreement counted apart ("read").
		g.take_gs({"gs": [300, tick + 20, 3, id_h, 0, want_h], "sl": [200, tick + 20, 0]})
		g.pending = [g.pending[1]]
		sim.step_to(tick + 20)
		var now := BeltGroups.summary_of(sim, g.members[300], false)
		g.take_gs({"gs": [300, tick + 20, now[0], now[1], now[2], now[3]]})
		g.pending = [g.pending[1]]
		g.compare_due(sim, tick + 20, {})
		check(int(g.sum_total.get("full_agree_read", 0)) == 1, "%s: an agreement with a lane read on its tick counted apart: %s" % [name, g.sum_total])
		BeltGroups.sum_log_on = false
	# Stepping in pieces (the compare stops at each summary's tick) moves the lines as one step does.
	var pair: Array = [_sims(), _sims()]
	for k in pair[0].size():
		for half: Array in pair:
			var sim: RefCounted = half[k]
			sim.step_to(100)
			sim.set_lane(400, BeltSim.STRAIGHT, 256, 8, Vector2i(-768, 0), Vector2i(-640, 0), Vector2i(-512, 0), 0, 0)
			sim.set_lane(300, BeltSim.STRAIGHT, 256, 8, Vector2i(-512, 0), Vector2i(-384, 0), Vector2i(-256, 0), 0, 400)
			sim.set_lane(200, BeltSim.STRAIGHT, 256, 8, Vector2i(-256, 0), Vector2i(-128, 0), Vector2i(0, 0), 0, 300)
			sim.load_lane(200, 100, PackedInt64Array([21, 1, 0, 1, 22, 1, 64, 1, 23, 1, 128, 2, 24, 1, 192, 1]))
			sim.load_lane(300, 100, PackedInt64Array([25, 1, 100, 1]))
		pair[0][k].step_to(160)
		for t in [101, 107, 113, 131, 160]:
			pair[1][k].step_to(t)
		check(pair[0][k].items_state() == pair[1][k].items_state(), "sim %d: stepped in pieces as in one: %s / %s" % [k, pair[0][k].items_state(), pair[1][k].items_state()])
	print("belt_group_sum_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)
