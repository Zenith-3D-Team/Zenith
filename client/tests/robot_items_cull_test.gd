extends SceneTree
## `--robot-items-cull`: a robot-carried item kind's MultiMesh box fits its own robots (a view away from
## them does not reach it), an emptied kind's MultiMeshInstance3D and shadow proxy are hidden and later
## freed; `cull = false` (`--robot-items-cull=off`) is the old one box over every robot +64 tiles and
## kinds kept.

const ProtoDB := preload("res://scripts/world/protos.gd")
const MoverRecords := preload("res://scripts/world/mover_records.gd")
const RobotItems := preload("res://scripts/world/robot_items.gd")
const Movers := preload("res://scripts/world/movers.gd")

var _failed := false


func _check(cond: bool, msg: String) -> void:
	if not cond:
		printerr("FAIL: " + msg)
		_failed = true


func _make(cull_on: bool) -> Array:
	var protos := ProtoDB.new()
	protos.add_entities([[1, "logistic-robot", "logistic-robot", -0.3, -0.3, 0.3, 0.3, 200, 200, 200, 1, 1]])
	protos.add_items([[10, "iron-plate"], [11, "copper-plate"]])
	var recs := MoverRecords.new()
	recs.frame(1.0, 60.0, 0.016)
	var ri := RobotItems.new()
	ri.protos = protos
	ri.records = recs
	ri.cull = cull_on
	ri.free_after = 3
	get_root().add_child(ri)
	var flags := MoverRecords.CARGO | MoverRecords.SIMULATED
	var movers := {}
	for i in 2:
		var slot := recs.alloc()
		recs.write_sim(slot, Vector2(10.0 + i * 4.0, 0.0), Vector2(12.0, 0.0), Vector2(12.0, 0.0), Vector2.ZERO,
			0.0, 20.0, 0.0, flags, 2.2, 1.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.1, 0.0, 0.0, 0.0, 4.0, 0.0, 0.05)
		var m := Movers.Mover.new()
		m.unit = 1001 + i
		m.proto_id = 1
		m.type = "logistic-robot"
		m.robot = true
		m.slot = slot
		movers[m.unit] = m
	return [ri, movers]


func _run(cull_on: bool) -> void:
	var tag := "cull=%s: " % str(cull_on)
	var made := _make(cull_on)
	var ri: RobotItems = made[0]
	var movers: Dictionary = made[1]
	ri.set_cargo_map({1001: {"item_id": 10, "count": 1}, 1002: {"item_id": 11, "count": 1}}, 1)
	ri.draw(0.016, movers)
	var cards = ri._cards
	# Headless the models are never read, so the kinds stay "loading" (hidden, not synced): call them ready.
	cards._loading.clear()
	for kid in cards._kinds:
		(cards._kinds[kid] as MultiMeshInstance3D).visible = true
	ri.mark_dirty()
	ri.draw(0.016, movers)
	var mmi10: MultiMeshInstance3D = cards._kinds.get(10)
	var mmi11: MultiMeshInstance3D = cards._kinds.get(11)
	_check(mmi10 != null and mmi11 != null, tag + "both kinds drawn")
	# A view 60..70 tiles east of the robots (which are within x 10..14).
	var far_view := AABB(Vector3(60.0, 0.0, -5.0), Vector3(10.0, 5.0, 10.0))
	var near_view := AABB(Vector3(8.0, 0.0, -5.0), Vector3(10.0, 5.0, 10.0))
	var box10 := mmi10.multimesh.custom_aabb
	_check(box10.intersects(near_view), tag + "box covers its robots %s" % str(box10))
	if cull_on:
		_check(not box10.intersects(far_view), tag + "a view away from the robots does not reach the kind's box (%s)" % str(box10))
	else:
		_check(box10.intersects(far_view), tag + "old box reaches 64 tiles round all robots (%s)" % str(box10))
	# A shadow proxy for kind 11, as a model with a shadow box would make.
	var smmi := MultiMeshInstance3D.new()
	smmi.multimesh = MultiMesh.new()
	cards.add_child(smmi)
	cards._shadow_kinds[11] = smmi
	smmi.visible = true
	# Kind 11's cargo goes; drops expire.
	ri.set_cargo_map({1001: {"item_id": 10, "count": 1}}, 2)
	ri.draw(0.016, movers)
	ri.draw(0.5, movers)
	ri.draw(0.016, movers)
	_check(not mmi11.visible, tag + "emptied kind's MultiMeshInstance3D hidden")
	_check(not smmi.visible, tag + "emptied kind's shadow MultiMeshInstance3D hidden")
	for k in 6:
		ri.draw(0.016, movers)
	if cull_on:
		_check(not cards._kinds.has(11) and not cards._shadow_kinds.has(11), tag + "an unused kind is freed after free_after frames")
		_check(mmi11.is_queued_for_deletion() and smmi.is_queued_for_deletion(), tag + "its nodes are queued for deletion")
		_check(cards._kinds.has(10), tag + "the kind in use stays")
		# It comes back when carried again.
		ri.set_cargo_map({1001: {"item_id": 10, "count": 1}, 1002: {"item_id": 11, "count": 1}}, 3)
		ri.draw(0.016, movers)
		var back: MultiMeshInstance3D = cards._kinds.get(11)
		_check(back != null and back != mmi11, tag + "a freed kind is drawn again when carried")
	else:
		_check(cards._kinds.has(11) and not mmi11.is_queued_for_deletion(), tag + "old: unused kind kept")
	ri.free()


func _init() -> void:
	_run(true)
	_run(false)
	if _failed:
		quit(1)
		return
	print("robot_items_cull_test PASS")
	quit(0)
