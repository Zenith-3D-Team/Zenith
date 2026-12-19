extends SceneTree

const ProtoDB := preload("res://scripts/world/protos.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const RobotItems := preload("res://scripts/world/robot_items.gd")
const ItemCards := preload("res://scripts/world/item_cards.gd")
const ItemModels := preload("res://scripts/world/item_models.gd")
const RobotSwarm := preload("res://scripts/world/robot_swarm.gd")
const Movers := preload("res://scripts/world/movers.gd")
const Settings := preload("res://scripts/menu/settings.gd")


var _failed := false


func _fail(msg: String) -> void:
	printerr("FAIL: " + msg)
	_failed = true


func _check(cond: bool, msg: String) -> void:
	if not cond:
		_fail(msg)


func _decode_yz(packed: float) -> Vector2:
	var p := floorf(packed + 0.5)
	var qi_y := floorf(p / 2048.0)
	var qi_z := p - qi_y * 2048.0
	return Vector2(qi_y / 256.0 - 2.0, qi_z / 256.0 - 2.0)


func _decode_kp(packed: float) -> Dictionary:
	var p := floorf(packed + 0.5)
	var is_con := floorf(p / 2097152.0)
	var rem := p - is_con * 2097152.0
	var qi_piv := floorf(rem / 2048.0)
	var qi_scale := rem - qi_piv * 2048.0
	return {
		"is_con": is_con > 0.5,
		"pivot_y": qi_piv / 256.0 - 1.0,
		"scale": qi_scale / 512.0,
	}


func _init() -> void:
	call_deferred("_run")


func _run() -> void:
	# 1. Verify item & robot shaders compile cleanly after mover_records/item_body edits.
	for path in [
		"res://shaders/item.gdshader",
		"res://shaders/item_own.gdshader",
		"res://shaders/item_card.gdshader",
		"res://shaders/factorio_material_robot.gdshader",
	]:
		var sh: Shader = load(path)
		_check(sh != null, "shader loaded: %s" % path)
		var mat := ShaderMaterial.new()
		mat.shader = sh
		_check(mat.shader == sh, "material binds shader: %s" % path)

	# 2. Verify pack_anchor IEEE-754 float32 exact packing & roundtrip.
	var p_log := RobotItems.pack_anchor(0.125, 0.05, 0.35, 0.75, false)
	var yz_l := _decode_yz(float(p_log["pack_yz"]))
	var kp_l := _decode_kp(float(p_log["pack_kp"]))
	_check(absf(yz_l.x - 0.125) < 0.005 and absf(yz_l.y - 0.05) < 0.005, "pack_yz logistic roundtrip")
	_check(not bool(kp_l["is_con"]) and absf(float(kp_l["pivot_y"]) - 0.35) < 0.005 and absf(float(kp_l["scale"]) - 0.75) < 0.005,
		"pack_kp logistic roundtrip")

	var p_con := RobotItems.pack_anchor(0.08, -0.15, 0.42, 0.68, true)
	var yz_c := _decode_yz(float(p_con["pack_yz"]))
	var kp_c := _decode_kp(float(p_con["pack_kp"]))
	_check(absf(yz_c.x - 0.08) < 0.005 and absf(yz_c.y - (-0.15)) < 0.005, "pack_yz construction roundtrip")
	_check(bool(kp_c["is_con"]) and absf(float(kp_c["pivot_y"]) - 0.42) < 0.005 and absf(float(kp_c["scale"]) - 0.68) < 0.005,
		"pack_kp construction roundtrip")

	# 3. Compute anchors for logistic-robot and construction-robot cleanly even before packs load.
	var a_log := RobotItems.compute_anchor_for("logistic-robot")
	var a_con := RobotItems.compute_anchor_for("construction-robot")
	_check(not bool(a_log["is_con"]) and float(a_log["scale"]) > 0.3, "compute_anchor_for logistic-robot valid")
	_check(bool(a_con["is_con"]) and float(a_con["scale"]) > 0.3, "compute_anchor_for construction-robot valid")

	# 4. Settings default.
	_check(bool(Settings.DEFAULTS["graphics"].get("robot_items_3d", false)),
		"Settings default graphics/robot_items_3d is true")

	# 4b. Verify RobotSwarm claw grip constants, hinge radius measurement, and cargo_grip_enabled toggle.
	_check(RobotSwarm.CARGO_GRIP_ANGLE > 0.0, "RobotSwarm CARGO_GRIP_ANGLE positive")
	var syn_mesh := ArrayMesh.new()
	var syn_verts := PackedVector3Array([
		Vector3(0.30, 0.37, 0.0),
		Vector3(-0.30, 0.37, 0.0),
		Vector3(0.0, 0.37, 0.30),
		Vector3(0.0, 0.37, -0.30),
		Vector3(0.45, 0.05, 0.0),
	])
	var syn_arr := []
	syn_arr.resize(Mesh.ARRAY_MAX)
	syn_arr[Mesh.ARRAY_VERTEX] = syn_verts
	syn_mesh.add_surface_from_arrays(Mesh.PRIMITIVE_POINTS, syn_arr)
	var measured_r := RobotSwarm._hinge_radius(syn_mesh, Vector3(0.0, 0.38, 0.0))
	_check(absf(measured_r - 0.30) < 0.01, "RobotSwarm _hinge_radius averages top ring verts (got %.3f)" % measured_r)
	var swarm := RobotSwarm.new()
	get_root().add_child(swarm)
	_check(swarm.cargo_grip_enabled, "RobotSwarm cargo_grip_enabled defaults true")
	swarm.cargo_grip_enabled = false
	_check(not swarm.cargo_grip_enabled, "RobotSwarm cargo_grip_enabled toggles false cleanly")
	swarm.cargo_grip_enabled = true
	swarm.free()

	# 4c. Verify smooth logistic claw grip easing (robot_carry == robot_anim on leg-2 cargo drop/pickup).
	var g_recs := MoverRecords.new()
	var g_slot := g_recs.alloc()
	var g_flags := MoverRecords.ANIMATED | MoverRecords.CARGO | MoverRecords.SIMULATED
	g_recs.frame(100.0, 60.0, 0.016)
	g_recs.write_sim(g_slot, Vector2(0.0, 0.0), Vector2(4.0, 0.0), Vector2(8.0, 0.0), Vector2.ZERO,
		90.0, 110.0, 140.0, g_flags, 2.2, 100.0, 0.0, 0.0, 0.0, 1.0, 1.0, 0.1, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
	var gc_start := g_recs.robot_carry(g_slot)
	var ga_start := MoverRecords.robot_anim(g_recs.state(g_slot))
	_check(absf(gc_start.y - 1.0) < 0.01 and absf(ga_start.w - gc_start.y) < 0.001,
		"logistic leg1 cargo grip starts at 1.0 (got %.3f)" % gc_start.y)
	# Cross leg2 arrival at tick 110 (SIM_NEXT_CARGO == 0 -> drops cargo cleanly over ~0.22s):
	g_recs.frame(116.0, 60.0, 0.016)
	var gc_mid := g_recs.robot_carry(g_slot)
	var ga_mid := MoverRecords.robot_anim(g_recs.state(g_slot))
	_check(gc_mid.y > 0.2 and gc_mid.y < 0.8 and absf(gc_mid.y - ga_mid.w) < 0.001,
		"logistic leg2 dropoff eases claw grip cleanly mid-open (carry=%.3f anim=%.3f)" % [gc_mid.y, ga_mid.w])
	g_recs.frame(130.0, 60.0, 0.016)
	var gc_open := g_recs.robot_carry(g_slot)
	_check(gc_open.y < 0.01, "logistic leg2 dropoff finishes with claws open at 0.0 (got %.3f)" % gc_open.y)

	# 5. End-to-end RobotItems batching, ItemCards LOD switching, buffer layout, idle-skip settle, drop anim, and toggle.
	var protos := ProtoDB.new()
	protos.add_entities([
		[1, "logistic-robot", "logistic-robot", -0.3, -0.3, 0.3, 0.3, 200, 200, 200, 1, 1],
		[2, "construction-robot", "construction-robot", -0.3, -0.3, 0.3, 0.3, 200, 200, 200, 1, 1],
	])
	protos.add_items([
		[10, "iron-plate"],
		[11, "copper-plate"],
	])
	var recs := MoverRecords.new()
	recs.frame(1.0, 60.0, 0.016)
	var ri := RobotItems.new()
	ri.protos = protos
	ri.records = recs
	ri.mv_skip_idle = true
	get_root().add_child(ri)

	var slot_a := recs.alloc()
	var slot_b := recs.alloc()
	var slot_c := recs.alloc()
	var rflags := MoverRecords.CARGO | MoverRecords.SIMULATED
	recs.write_sim(slot_a, Vector2(10.0, 0.0), Vector2(12.0, 0.0), Vector2(12.0, 0.0), Vector2.ZERO,
		0.0, 20.0, 0.0, rflags, 2.2, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.1, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
	recs.write_sim(slot_b, Vector2(12.0, 2.0), Vector2(14.0, 2.0), Vector2(14.0, 2.0), Vector2.ZERO,
		0.0, 20.0, 0.0, rflags | MoverRecords.BUILDER, 2.2, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.2, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
	recs.write_sim(slot_c, Vector2(14.0, 4.0), Vector2(16.0, 4.0), Vector2(16.0, 4.0), Vector2.ZERO,
		0.0, 20.0, 0.0, rflags, 2.2, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.3, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)

	var m1 := Movers.Mover.new()
	m1.unit = 1001
	m1.proto_id = 1
	m1.type = "logistic-robot"
	m1.robot = true
	m1.slot = slot_a

	var m2 := Movers.Mover.new()
	m2.unit = 1002
	m2.proto_id = 2
	m2.type = "construction-robot"
	m2.robot = true
	m2.slot = slot_b

	var m3 := Movers.Mover.new()
	m3.unit = 1003
	m3.proto_id = 1
	m3.type = "logistic-robot"
	m3.robot = true
	m3.slot = slot_c

	var movers_dict := {1001: m1, 1002: m2, 1003: m3}
	ri.set_cargo_map({
		1001: {"item_id": 10, "count": 2},
		1002: {"item": 10, "count": 1},
		1003: {"item_id": 999999, "count": 1},  # unknown item id safely skipped
	}, 1)
	ri.draw(0.016, movers_dict)

	_check(ri.count() == 2, "RobotItems batches 2 valid carried items and skips unknown item_id (got %d)" % ri.count())
	var cards: ItemCards = ri._cards
	_check(cards != null, "RobotItems created ItemCards child")
	for _f in 120:
		if cards._loading.is_empty():
			break
		await process_frame
	_check(cards._loading.is_empty(), "RobotItems ItemCards finishes async item model dress")
	_check(cards._record_counts.get(10, 0) == 2, "ItemCards holds 2 instances for iron-plate (item 10)")
	var mmi10: MultiMeshInstance3D = cards._kinds.get(10)
	_check(mmi10 != null and mmi10.visible and mmi10.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_OFF,
		"RobotItems MultiMesh is visible and disables shadow casting")

	# Inspect packed buffer slots (slot, 1.0, pack_yz > 0, pack_kp > 0).
	var batch10: RobotItems.Batch = ri._batches[10]
	var buf10: PackedFloat32Array = batch10.buf
	_check(buf10.size() >= RobotItems.STRIDE * 2, "batch buffer sized for instances")
	_check(buf10[12] == float(slot_a) and buf10[13] == 1.0 and buf10[14] > 0.0 and buf10[15] > 0.0,
		"instance 0 buffer carries slot, xform flag=1.0, pack_yz, pack_kp")
	_check(buf10[RobotItems.STRIDE + 12] == float(slot_b) and buf10[RobotItems.STRIDE + 13] == 1.0 \
		and buf10[RobotItems.STRIDE + 14] > 0.0 and buf10[RobotItems.STRIDE + 15] > 0.0,
		"instance 1 buffer carries slot, xform flag=1.0, pack_yz, pack_kp")

	# Active flight ticks bump settle counter; past arrival (tick 100), settle drains to 0 and skips cleanly.
	recs.frame(2.0, 60.0, 0.016)
	ri.draw(0.016, movers_dict)
	_check(ri._mv_settle == 2, "active flight frame arms mv_settle=2")
	recs.frame(100.0, 60.0, 0.016)
	ri.draw(0.016, movers_dict)
	ri.draw(0.016, movers_dict)
	_check(ri._mv_settle == 0, "post-arrival idle frames drain mv_settle to 0")
	ri.draw(0.016, movers_dict)
	_check(ri.count() == 2 and ri._mv_settle == 0, "settled idle frame skips cleanly")

	# ItemCards LOD tier switches when lod_quality toggles to low / high (global & distance modes).
	var prev_lod := ItemModels.item_geom_lod
	var prev_use := ItemCards.use_models
	var prev_q := ItemCards.lod_quality
	var prev_mode := ItemCards.lod_mode
	ItemCards.use_models = true
	ItemModels.item_geom_lod = true
	ItemCards.lod_mode = "global"
	ItemCards.lod_quality = "low"
	ri.apply_debug_item_settings(false)
	_check(cards.lod_tier == 2, "LOD quality low sets card tier 2 (got %d)" % cards.lod_tier)
	ItemCards.lod_quality = "high"
	ri.apply_debug_item_settings(false)
	_check(cards.lod_tier == 0, "LOD quality high sets model tier 0 (got %d)" % cards.lod_tier)
	ItemCards.lod_mode = prev_mode
	ItemCards.lod_quality = prev_q
	ItemModels.item_geom_lod = prev_lod
	ItemCards.use_models = prev_use

	# Setting enabled = false hides all batches and zeroes active count.
	ri.enabled = false
	_check(ri.count() == 0, "Disabling RobotItems zeroes count")
	_check(mmi10 != null and not mmi10.visible, "Disabling RobotItems hides MultiMeshInstance3D")
	ri.draw(0.016, movers_dict)
	_check(ri.count() == 0, "Disabled RobotItems does zero batch work on draw()")

	# Re-enabling restores carried items cleanly.
	ri.enabled = true
	ri.draw(0.016, movers_dict)
	_check(ri.count() == 2 and mmi10.visible, "Re-enabling RobotItems restores batches (count=%d vis=%s)" % [ri.count(), str(mmi10.visible)])

	# Cargo emptied triggers drop-and-shrink animation (slot=-2), shrinks over delta, expires cleanly, and respects MAX_DROPS.
	ri.set_cargo_map({}, 2)
	ri.draw(0.016, movers_dict)
	_check(ri.count() == 0 and ri.drop_count() == 2,
		"Emptying cargo spawns drop animations for held robots (drops=%d)" % ri.drop_count())
	var drop_buf: PackedFloat32Array = (ri._batches[10] as RobotItems.Batch).buf
	_check(drop_buf[12] == -2.0 and mmi10.visible,
		"Drop instance uses slot=-2 and stays visible while shrinking")
	var sc_t0 := Vector2(drop_buf[0], drop_buf[2]).length()
	ri.draw(0.14, movers_dict)
	var drop_buf_mid: PackedFloat32Array = (ri._batches[10] as RobotItems.Batch).buf
	var sc_mid := Vector2(drop_buf_mid[0], drop_buf_mid[2]).length()
	var xf_mid := mmi10.multimesh.get_instance_transform(0)
	_check(sc_mid < sc_t0 and Vector2(xf_mid.basis.x.x, xf_mid.basis.x.z).length() < sc_t0 and ri.drop_count() == 2,
		"Drop animation shrinks item scale over time (%.3f -> %.3f)" % [sc_t0, sc_mid])
	ri.draw(0.20, movers_dict)
	_check(ri.drop_count() == 0 and not mmi10.visible,
		"Expired drops hide batch cleanly (drops=%d vis=%s)" % [ri.drop_count(), str(mmi10.visible)])

	for k in RobotItems.MAX_DROPS + 20:
		ri.spawn_drop(10, Vector3(0.0, 2.2, 0.0), 1.0)
	_check(ri.drop_count() == RobotItems.MAX_DROPS,
		"spawn_drop caps active drops at MAX_DROPS=%d (got %d)" % [RobotItems.MAX_DROPS, ri.drop_count()])

	ri.free()
	if _failed:
		quit(1)
		return
	print("robot_items_test PASS")
	quit(0)
