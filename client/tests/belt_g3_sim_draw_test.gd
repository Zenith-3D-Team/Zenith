extends SceneTree
## Headless tests for G3 Direct Simulation Draw Optimizations:
##   1. --belt-draw-sim-no-bre (BeltSimNative.is_lane_packed_one_kind + BeltDrawNative.sim_no_bre)
##   2. --belt-draw-cap-fast (BeltDrawNative.cap_fast: nth_element + skip sim_d2 when lat empty)
##   3. --belt-mv-dirty-range (BeltMvNative.dirty_range: bit-identical MV buffers on partial/multi/cross-kind pages)
##
## Run headless:
##   godot --headless --audio-driver Dummy --path client --log-file <abs>/godot.log -s res://tests/belt_g3_sim_draw_test.gd

const BeltSim := preload("res://scripts/world/belt_sim.gd")
const BeltItems := preload("res://scripts/world/belt_items.gd")
const BeltMv := preload("res://scripts/world/belt_mv.gd")
const NativeLibrary := preload("res://scripts/native_library.gd")

var fails := 0
var checks := 0


func check(ok: bool, what: String) -> void:
	checks += 1
	if not ok:
		fails += 1
		printerr("FAIL: ", what)


func _lane_meta(kind: int, length: int, step: int, x0: int, y0: int, x1: int, y1: int) -> PackedInt32Array:
	return PackedInt32Array([kind, length, step, x0, y0, (x0 + x1) / 2, (y0 + y1) / 2, x1, y1])


func _test_defaults_and_wiring() -> void:
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
	var mv: RefCounted = ClassDB.instantiate("BeltMvNative")
	check(draw.get("sim_no_bre") == false, "BeltDrawNative.sim_no_bre defaults false")
	check(draw.get("cap_fast") == false, "BeltDrawNative.cap_fast defaults false")
	check(mv.get("dirty_range") == false, "BeltMvNative.dirty_range defaults false")
	check(bool(mv.call("get_dirty_range")) == false, "BeltMvNative.get_dirty_range() defaults false")
	check(ClassDB.class_has_method("BeltSimNative", "is_lane_packed_one_kind"), "BeltSimNative has is_lane_packed_one_kind")
	check(ClassDB.class_has_method("BeltSimNative", "lanes_packed_one_kind"), "BeltSimNative has lanes_packed_one_kind")
	check(BeltItems.Job.sim_no_bre == false, "Job.sim_no_bre defaults false")
	check(BeltItems.Job.cap_fast == false, "Job.cap_fast defaults false")
	check(BeltItems.Job.mv_dirty_range == false, "Job.mv_dirty_range defaults false")
	check(BeltMv.dirty_range == false, "BeltMv.dirty_range defaults false")
	check(sim != null, "BeltSimNative instantiated")

	var prev := [BeltItems.Job.sim_no_bre, BeltItems.Job.cap_fast, BeltItems.Job.mv_dirty_range, BeltMv.dirty_range]
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre=on",
		"--belt-draw-cap-fast=on",
		"--belt-mv-dirty-range=on",
	]))
	check(BeltItems.Job.sim_no_bre and BeltItems.Job.cap_fast and BeltItems.Job.mv_dirty_range and BeltMv.dirty_range,
		"read_flags enables all 3 G3 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre=off",
		"--belt-draw-cap-fast=off",
		"--belt-mv-dirty-range=off",
	]))
	check(not BeltItems.Job.sim_no_bre and not BeltItems.Job.cap_fast and not BeltItems.Job.mv_dirty_range and not BeltMv.dirty_range,
		"read_flags disables all 3 G3 switches")
	BeltItems.read_flags(PackedStringArray([
		"--belt-draw-sim-no-bre",
		"--belt-draw-cap-fast",
		"--belt-mv-dirty-range",
	]))
	check(BeltItems.Job.sim_no_bre and BeltItems.Job.cap_fast and BeltItems.Job.mv_dirty_range and BeltMv.dirty_range,
		"read_flags bare flags enable all 3 G3 switches")
	BeltItems.Job.sim_no_bre = prev[0]
	BeltItems.Job.cap_fast = prev[1]
	BeltItems.Job.mv_dirty_range = prev[2]
	BeltMv.dirty_range = prev[3]


func _test_packed_one_kind_and_sim_no_bre() -> void:
	# 4 lanes:
	#   1001: packed single-kind (4 items of kind 10 on 256-unit lane -> >= 4)
	#   1009: packed mixed-kind (4 items: 10, 10, 11, 10)
	#   1017: sparse single-kind (2 items of kind 10)
	#   1025: empty SPLIT_OUT lane (starving splitter output)
	var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim.edge_mode = BeltSim.EDGE_STOP
	sim.set_lane(1001, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim.set_lane(1009, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 256), Vector2i(128, 256), Vector2i(256, 256), 0, 0)
	sim.set_lane(1017, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 512), Vector2i(128, 512), Vector2i(256, 512), 0, 0)
	sim.set_lane(1025, BeltSim.SPLIT_OUT, 256, 8, Vector2i(0, 768), Vector2i(128, 768), Vector2i(256, 768), 0, 0)
	sim.step_to(10)
	sim.load_lane(1001, 10, PackedInt64Array([1, 10, 0, 1, 2, 10, 64, 1, 3, 10, 128, 1, 4, 10, 192, 1]))
	sim.load_lane(1009, 10, PackedInt64Array([5, 10, 0, 1, 6, 10, 64, 1, 7, 11, 128, 1, 8, 10, 192, 1]))
	sim.load_lane(1017, 10, PackedInt64Array([9, 10, 0, 1, 10, 10, 128, 1]))
	sim.load_lane(1025, 10, PackedInt64Array())
	sim.step_to(11)
	sim.take_changes()

	check(bool(sim.call("is_lane_packed_one_kind", 1001)) == true, "is_lane_packed_one_kind true for packed single-kind")
	check(bool(sim.call("is_lane_packed_one_kind", 1009)) == false, "is_lane_packed_one_kind false for mixed-kind")
	check(bool(sim.call("is_lane_packed_one_kind", 1017)) == false, "is_lane_packed_one_kind false for sparse lane")
	check(bool(sim.call("is_lane_packed_one_kind", 1025)) == false, "is_lane_packed_one_kind false for empty lane")
	check(bool(sim.call("is_lane_packed_one_kind", 9999)) == false, "is_lane_packed_one_kind false for unknown lane")
	var batch: PackedInt32Array = sim.call("lanes_packed_one_kind", PackedInt64Array([1001, 1009, 1017, 1025]))
	check(batch == PackedInt32Array([1, 0, 0, 0]), "lanes_packed_one_kind batch matches (%s)" % [batch])

	# Also verify flowing mode-1 lane stays packed single-kind across ticks.
	var sim_flow: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim_flow.edge_mode = BeltSim.EDGE_RUN_OFF
	sim_flow.set_lane(2001, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_flow.load_lane(2001, 10, PackedInt64Array([11, 10, 48, 1, 12, 10, 112, 1, 13, 10, 176, 1, 14, 10, 240, 1]))
	sim_flow.step_to(12)
	check(bool(sim_flow.call("is_lane_packed_one_kind", 2001)) == true, "flowing mode-1 packed lane returns true")

	# Mode-2 (standing front + creeping tail): creeping item crossing lane boundary updates both lanes accurately.
	var sim_m2: RefCounted = ClassDB.instantiate("BeltSimNative")
	sim_m2.edge_mode = BeltSim.EDGE_STOP
	sim_m2.set_lane(3001, BeltSim.STRAIGHT, 256, 8, Vector2i(0, 0), Vector2i(128, 0), Vector2i(256, 0), 0, 0)
	sim_m2.set_lane(3002, BeltSim.STRAIGHT, 256, 8, Vector2i(256, 0), Vector2i(384, 0), Vector2i(512, 0), 0, 3001)
	sim_m2.step_to(10)
	sim_m2.load_lane(3001, 10, PackedInt64Array([101, 10, 0, 1, 102, 10, 64, 1, 103, 10, 128, 1]))
	sim_m2.load_lane(3002, 10, PackedInt64Array([104, 10, 8, 1, 105, 10, 72, 1, 106, 10, 136, 1, 107, 10, 200, 1]))
	sim_m2.step_to(10)
	check(bool(sim_m2.call("is_lane_packed_one_kind", 3001)) == false and bool(sim_m2.call("is_lane_packed_one_kind", 3002)) == true,
		"mode-2 tick 10: front lane has 3 items (false), back lane has 4 items (true)")
	sim_m2.step_to(13)
	check(bool(sim_m2.call("is_lane_packed_one_kind", 3001)) == true and bool(sim_m2.call("is_lane_packed_one_kind", 3002)) == false,
		"mode-2 tick 13: creeping item crossed into front lane (front=true, back=false)")

	var known_map := {10: [Vector3.ZERO, true, 0.07, 0], 11: [Vector3.ZERO, true, 0.07, 0]}
	for snb_on: bool in [false, true]:
		var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
		draw.set_sim(sim)
		draw.set("sim_no_bre", snb_on)
		draw.set("ask_starving_splitters", true)
		draw.set_lane(1001, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 0, 256, 0))
		draw.set_lane(1009, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 256, 256, 256))
		draw.set_lane(1017, _lane_meta(BeltSim.STRAIGHT, 256, 8, 0, 512, 256, 512))
		draw.set_lane(1025, _lane_meta(BeltSim.SPLIT_OUT, 256, 8, 0, 768, 256, 768))
		var ch := {
			"uid": PackedInt64Array(),
			"item": PackedInt32Array(),
			"stack": PackedInt32Array(),
			"key": PackedInt64Array(),
			"pos": PackedInt32Array(),
			"tick": PackedInt64Array(),
			"speed": PackedInt32Array(),
			"reach": PackedInt32Array(),
			"run": PackedInt32Array(),
			"gone": PackedInt64Array(),
			"mismatch": PackedInt64Array([1001, 1009, 1017, 1025]),
			"mismatch_n": PackedInt32Array([0, 0, 1, 2]),
		}
		var res: Dictionary = draw.run_job(ch, {
			"fold": 11.0,
			"base": 0.0,
			"now_msec": 5000,
			"known": known_map,
			"view_all": true,
			"lat_no_bre": true,
			"ask_starving_splitters": true,
			"sim_no_bre": snb_on,
		})
		var resend: PackedInt64Array = res.get("resend", PackedInt64Array())
		var held := int(res.get("ask_held", 0))
		if not snb_on:
			check(resend.has(1001) and resend.has(1009) and resend.has(1017) and resend.has(1025),
				"sim_no_bre=off asks all 4 mismatching lanes (%s)" % [resend])
			check(held == 0, "sim_no_bre=off holds 0 (%d)" % held)
		else:
			check(not resend.has(1001), "sim_no_bre=on suppresses bre ask on packed single-kind lane (%s)" % [resend])
			check(resend.has(1009) and resend.has(1017) and resend.has(1025),
				"sim_no_bre=on still asks mixed, sparse, and starving-splitter lanes (%s)" % [resend])
			check(held == 1, "sim_no_bre=on reports ask_held == 1 (%d)" % held)


func _test_cap_fast() -> void:
	const N_ITEMS := 80
	const CAP := 25
	var known_map := {10: [Vector3.ZERO, true, 0.07, 0]}
	var uids := PackedInt64Array()
	var items_arr := PackedInt32Array()
	var stacks := PackedInt32Array()
	var keys := PackedInt64Array()
	var poss := PackedInt32Array()
	var ticks := PackedInt64Array()
	var speeds := PackedInt32Array()
	var reaches := PackedInt32Array()
	var runs := PackedInt32Array()
	var sim_load := PackedInt64Array()

	# Place 80 items across 20 lanes at varied distances from square=(0,0,50), including ties near CAP.
	for idx in N_ITEMS:
		var uid := 100 + idx
		var key := (idx / 4 + 1) * 8 + 1
		var pos := (idx % 4) * 64
		uids.append(uid)
		items_arr.append(10)
		stacks.append(1)
		keys.append(key)
		poss.append(pos)
		ticks.append(10)
		speeds.append(0)
		reaches.append(pos)
		runs.append(0)
		sim_load.append_array([uid, 10, pos, 1])

	var draws := []
	var results := []
	for cf_on: bool in [false, true]:
		var sim: RefCounted = ClassDB.instantiate("BeltSimNative")
		sim.edge_mode = BeltSim.EDGE_STOP
		var draw: RefCounted = ClassDB.instantiate("BeltDrawNative")
		draw.set_sim(sim)
		draw.set("cap_fast", cf_on)
		for lane_i in 20:
			var key := (lane_i + 1) * 8 + 1
			# Deliberate non-monotonic + tied distances around index CAP.
			var gx := ((lane_i * 7) % 20 - 10) * 256
			var gz := ((lane_i * 3) % 10) * 256
			sim.set_lane(key, BeltSim.STRAIGHT, 256, 8, Vector2i(gx, gz), Vector2i(gx + 128, gz), Vector2i(gx + 256, gz), 0, 0)
			draw.set_lane(key, _lane_meta(BeltSim.STRAIGHT, 256, 8, gx, gz, gx + 256, gz))
		var ch := {
			"uid": uids,
			"item": items_arr,
			"stack": stacks,
			"key": keys,
			"pos": poss,
			"tick": ticks,
			"speed": speeds,
			"reach": reaches,
			"run": runs,
			"gone": PackedInt64Array(),
			"mismatch": PackedInt64Array(),
		}
		var res: Dictionary = draw.run_job(ch, {
			"fold": 10.0,
			"base": 0.0,
			"now_msec": 1000,
			"known": known_map,
			"model_cap": CAP,
			"sim_cap": CAP,
			"square": Vector3(0.0, 0.0, 50.0),
			"view_all": true,
			"cap_fast": cf_on,
		})
		draws.append(draw)
		results.append(res)

	var r_off: Dictionary = results[0]
	var r_on: Dictionary = results[1]
	check(r_off.has("sim_d2"), "cap_fast=off emits sim_d2 on initial cap")
	check(not r_on.has("sim_d2"), "cap_fast=on skips sim_d2 copy when lat is empty")
	check(int(r_off.get("sim_3d", -1)) == int(r_on.get("sim_3d", -2)) and int(r_off.get("sim_3d", 0)) >= CAP,
		"cap_fast=on selects exact same sim_3d count (%s vs %s)" % [r_off.get("sim_3d"), r_on.get("sim_3d")])
	check(int(r_off.get("sim_eligible", -1)) == int(r_on.get("sim_eligible", -2)),
		"cap_fast=on matches sim_eligible (%s vs %s)" % [r_off.get("sim_eligible"), r_on.get("sim_eligible")])
	var d_off: RefCounted = draws[0]
	var d_on: RefCounted = draws[1]
	var keys_match := true
	for idx in N_ITEMS:
		var uid := 100 + idx
		if int(d_off.key_of(uid)) != int(d_on.key_of(uid)):
			keys_match = false
			break
	check(keys_match, "cap_fast=on chooses exact same 3D vs icon keys as full sort for all %d items" % N_ITEMS)

	# Edge cases: sim_cap = 0 and sim_cap > N_ITEMS.
	for test_cap: int in [0, N_ITEMS + 50]:
		var res0: Dictionary = d_off.run_job({"uid": PackedInt64Array(), "item": PackedInt32Array(), "stack": PackedInt32Array(), "key": PackedInt64Array(), "pos": PackedInt32Array(), "tick": PackedInt64Array(), "speed": PackedInt32Array(), "reach": PackedInt32Array(), "run": PackedInt32Array(), "gone": PackedInt64Array(), "mismatch": PackedInt64Array()}, {"fold": 10.0, "base": 0.0, "now_msec": 1100, "model_cap": test_cap, "sim_cap": test_cap, "square": Vector3(0.0, 0.0, 50.0), "cap_fast": false})
		var res1: Dictionary = d_on.run_job({"uid": PackedInt64Array(), "item": PackedInt32Array(), "stack": PackedInt32Array(), "key": PackedInt64Array(), "pos": PackedInt32Array(), "tick": PackedInt64Array(), "speed": PackedInt32Array(), "reach": PackedInt32Array(), "run": PackedInt32Array(), "gone": PackedInt64Array(), "mismatch": PackedInt64Array()}, {"fold": 10.0, "base": 0.0, "now_msec": 1100, "model_cap": test_cap, "sim_cap": test_cap, "square": Vector3(0.0, 0.0, 50.0), "cap_fast": true})
		check(int(res0.get("sim_3d", -1)) == int(res1.get("sim_3d", -2)) and not res1.has("sim_d2"),
			"cap_fast handles edge sim_cap=%d cleanly (%s vs %s)" % [test_cap, res0.get("sim_3d"), res1.get("sim_3d")])


func _g3_mv_pages(total: int, per_page: int, lattice: bool, salt: int, stop := false, truncated_last := false) -> Array:
	var pages: Array = []
	var npages := ceili(float(total) / float(per_page))
	for pi in npages:
		var count_in_page := per_page
		if truncated_last and pi == npages - 1:
			count_in_page = maxi(1, per_page / 3)
		var floats := PackedFloat32Array()
		floats.resize(count_in_page * 16)
		for j in count_in_page:
			var r := pi * per_page + j
			if r >= total:
				break
			var bo := j * 16
			# Cross-page pile copies pointing -1501 back into earlier pages.
			if r % 9 == 3 and r >= 1600:
				floats[bo + 8] = 0.6
				floats[bo + 9] = 0.8
				floats[bo + 12] = -1501.0
				floats[bo + 13] = 2.0
				floats[bo + 14] = 0.1
				continue
			floats[bo] = float(r % 75)
			floats[bo + 1] = 0.2
			floats[bo + 2] = float((r / 75) % 60)
			if lattice:
				floats[bo + 4] = 0.0 if stop or r % 7 == 0 else 1.0
				floats[bo + 9] = float(r % 11)
				floats[bo + 14] = 2.0
				floats[bo + 15] = 0.0 if stop or r % 7 == 0 else 2.0
			elif r % 2 == 0 and not stop:
				floats[bo + 4] = 1.0 + float((r + salt) % 5) * 0.5
				floats[bo + 7] = 30.0 + float((r + salt) % 13)
				floats[bo + 8] = 1.0
			else:
				floats[bo + 3] = float(salt)
				floats[bo + 8] = 0.7
				floats[bo + 9] = 0.7
		var h := maxi(1, ceili(float(count_in_page * 4) / 256.0))
		var w := (count_in_page * 4) / h if truncated_last and pi == npages - 1 else 256
		if w * h != count_in_page * 4:
			w = count_in_page * 4
			h = 1
		pages.append([pi, Image.create_from_data(w, h, false, Image.FORMAT_RGBAF, floats.to_byte_array())])
	return pages


func _diff_updates(a: Array, b: Array) -> String:
	if a.size() != b.size():
		return "len %d vs %d" % [a.size(), b.size()]
	for i in a.size():
		var ea: Array = a[i]
		var eb: Array = b[i]
		for f in [0, 1, 3, 4, 5, 6]:
			if ea[f] != eb[f]:
				return "row %d field %d: %s vs %s" % [i, f, ea[f], eb[f]]
		if (ea[2] as PackedFloat32Array).to_byte_array() != (eb[2] as PackedFloat32Array).to_byte_array():
			return "row %d buf bytes differ" % i
	return ""


func _test_mv_dirty_range() -> void:
	var per_page := 256 * 16 / 4  # 1024 records/page
	# Non-aligned multi-page + cross-kind + lattice + partial-page layout:
	#   rec kind 100: base = 0,    n = 2600 (pages 0, 1, 2)
	#   rec kind 101: base = 2600, n = 2200 (pages 2, 3, 4; shares page 2 with kind 100!)
	#   rec kind 102: base = 4800, n = 1500 (pages 4, 5, 6; shares page 4 with kind 101!)
	#   lat kind 500: base = 0,    n = 2400 (pages 0, 1, 2)
	#   lat kind 501: base = 2400, n = 1600 (pages 2, 3)
	var total_rec := 6300
	var total_lat := 4000
	var rec_specs := [[100, 0, 2600, 2800], [101, 2600, 2200, 2400], [102, 4800, 1500, 1600]]
	var lat_specs := [[500, 0, 2400, 2600], [501, 2400, 1600, 1800]]

	for use_threads: bool in [false, true]:
		for pan_vrect: bool in [false, true]:
			var dr_on: Object = ClassDB.instantiate(&"BeltMvNative")
			var dr_off: Object = ClassDB.instantiate(&"BeltMvNative")
			var full_ref: Object = ClassDB.instantiate(&"BeltMvNative")
			dr_on.call("set_page_dirty", true)
			dr_on.call("set_dirty_range", true)
			dr_off.call("set_page_dirty", true)
			dr_off.call("set_dirty_range", false)
			full_ref.call("set_page_dirty", false)
			full_ref.call("set_dirty_range", false)
			# (g2-fix) Pages' copy records are made only with dirty_range on: one turned on after its pages
			# arrived makes them then, and draws as one on from the start.
			var dr_late: Object = ClassDB.instantiate(&"BeltMvNative")
			dr_late.call("set_page_dirty", true)
			dr_late.call("set_dirty_range", false)

			for nat: Object in [dr_on, dr_off, full_ref, dr_late]:
				nat.call("set_threads", use_threads)
				nat.call("update_rec_pages", {"pages": _g3_mv_pages(total_rec, per_page, false, 0), "all": true})
				nat.call("update_lat_pages", {"pages": _g3_mv_pages(total_lat, per_page, true, 0), "all": true})
				for sp: Array in rec_specs:
					nat.call("set_rec_kind", sp[0], sp[1], sp[2], sp[3])
				for sp: Array in lat_specs:
					nat.call("set_lat_kind", sp[0], sp[1], sp[2], sp[3])
			dr_late.call("set_dirty_range", true)
			var same_late := 0

			var vrects := [
				Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6),
				Vector4(5.0, 5.0, 45.0, 40.0),
				Vector4(20.0, 10.0, 70.0, 55.0),
			]
			var all_v := Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6)
			var same_off := 0
			var same_full := 0
			var first_bad := ""
			for step_i in 120:
				var clock := 1.0 + float(step_i) * 0.3
				if step_i % 4 == 2:
					var salt := step_i
					var rp := _g3_mv_pages(total_rec, per_page, false, salt, step_i >= 90)
					var lp := _g3_mv_pages(total_lat, per_page, true, salt, step_i >= 90)
					var p_idx := (step_i / 4) % rp.size()
					var p_idx2 := (p_idx + 2) % rp.size()
					var lp_idx := (step_i / 4) % lp.size()
					for nat: Object in [dr_on, dr_off, full_ref, dr_late]:
						nat.call("update_rec_pages", {"pages": [rp[p_idx], rp[p_idx2]], "all": false})
						if step_i % 8 == 2:
							nat.call("update_lat_pages", {"pages": [lp[lp_idx]], "all": false})
				var vr: Vector4 = vrects[step_i % vrects.size()] if pan_vrect else all_v
				var r_on: Array = dr_on.call("step", clock, vr)
				var r_off: Array = dr_off.call("step", clock, vr)
				var r_full: Array = full_ref.call("step", clock, vr)
				var r_late: Array = dr_late.call("step", clock, vr)
				if _diff_updates(r_late, r_off) == "":
					same_late += 1
				var w1 := _diff_updates(r_on, r_off)
				if w1 == "":
					same_off += 1
				elif first_bad == "":
					first_bad = "threads=%s pan=%s vs page_dirty step %d: %s" % [use_threads, pan_vrect, step_i, w1]
				if not pan_vrect:
					var w2 := _diff_updates(r_on, r_full)
					if w2 == "":
						same_full += 1
					elif first_bad == "":
						first_bad = "threads=%s vs full step %d: %s" % [use_threads, step_i, w2]

			check(same_late == 120, "dirty_range turned on after the pages (threads=%s, pan=%s): 120 steps match (%d/120)"
				% [use_threads, pan_vrect, same_late])
			if pan_vrect:
				check(same_off == 120,
					"dirty_range (threads=%s, pan=true): 120 steps match page_dirty=on (%d/120) %s"
					% [use_threads, same_off, first_bad])
			else:
				check(same_off == 120 and same_full == 120,
					"dirty_range (threads=%s, pan=false): 120 steps match page_dirty=on (%d/120) and full (%d/120) %s"
					% [use_threads, same_off, same_full, first_bad])

			var final_ok := true
			for sp: Array in rec_specs:
				var b_on := (dr_on.call("get_buf", false, sp[0]) as PackedFloat32Array).to_byte_array()
				var b_off := (dr_off.call("get_buf", false, sp[0]) as PackedFloat32Array).to_byte_array()
				final_ok = final_ok and b_on == b_off
				if not pan_vrect:
					var b_full := (full_ref.call("get_buf", false, sp[0]) as PackedFloat32Array).to_byte_array()
					final_ok = final_ok and b_on == b_full
			for sp: Array in lat_specs:
				var b_on := (dr_on.call("get_buf", true, sp[0]) as PackedFloat32Array).to_byte_array()
				var b_off := (dr_off.call("get_buf", true, sp[0]) as PackedFloat32Array).to_byte_array()
				final_ok = final_ok and b_on == b_off
				if not pan_vrect:
					var b_full := (full_ref.call("get_buf", true, sp[0]) as PackedFloat32Array).to_byte_array()
					final_ok = final_ok and b_on == b_full
			check(final_ok, "dirty_range (threads=%s, pan=%s): final rec + lat buffers bit-identical" % [use_threads, pan_vrect])
			var st: Array = dr_on.call("get_page_stats")
			check(int(st[0]) > 0, "dirty_range (threads=%s, pan=%s): page_part path exercised (%d passes)" % [use_threads, pan_vrect, int(st[0])])

	# Truncated/missing tail page edge case: kind spans beyond last truncated page.
	var t_on: Object = ClassDB.instantiate(&"BeltMvNative")
	var t_off: Object = ClassDB.instantiate(&"BeltMvNative")
	t_on.call("set_page_dirty", true)
	t_on.call("set_dirty_range", true)
	t_off.call("set_page_dirty", true)
	t_off.call("set_dirty_range", false)
	var trunc_pages := _g3_mv_pages(2500, per_page, false, 0, false, true)
	for nat: Object in [t_on, t_off]:
		nat.call("set_threads", false)
		nat.call("update_rec_pages", {"pages": trunc_pages, "all": true})
		nat.call("set_rec_kind", 200, 0, 2600, 2600)
		nat.call("step", 1.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
		nat.call("update_rec_pages", {"pages": [_g3_mv_pages(2500, per_page, false, 5, false, true)[0]], "all": false})
	var rt_on: Array = t_on.call("step", 2.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
	var rt_off: Array = t_off.call("step", 2.0, Vector4(-1.0e6, -1.0e6, 1.0e6, 1.0e6))
	check(_diff_updates(rt_on, rt_off) == ""
		and (t_on.call("get_buf", false, 200) as PackedFloat32Array).to_byte_array() == (t_off.call("get_buf", false, 200) as PackedFloat32Array).to_byte_array(),
		"dirty_range handles truncated/missing tail pages bit-identically")


func _initialize() -> void:
	if not NativeLibrary.ensure() or not ClassDB.class_exists("BeltSimNative") or not ClassDB.class_exists("BeltDrawNative") or not ClassDB.class_exists("BeltMvNative"):
		printerr("FAIL: native belt_sim classes not loaded")
		quit(1)
		return
	_test_defaults_and_wiring()
	_test_packed_one_kind_and_sim_no_bre()
	_test_cap_fast()
	_test_mv_dirty_range()
	print("belt_g3_sim_draw_test: %d checks, %d failures" % [checks, fails])
	quit(1 if fails > 0 else 0)
