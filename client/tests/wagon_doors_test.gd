extends SceneTree
## Cargo wagons' doors (wagon_doors.gd, movers.gd): the built-in wagons have a left and a right leaf that fold up at
## the shoulder, they move with the train's state in `tr` and only then, a wagon met standing is met open, a pack's
## own slide, turn, time and `still` are kept, and a wagon without door parts is left alone.
##   godot --headless --audio-driver Dummy --path client --log-file <abs> -s res://tests/wagon_doors_test.gd

const TestEnv := preload("res://tests/test_env.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const ProtoDB := preload("res://scripts/world/protos.gd")
const WagonDoors := preload("res://scripts/world/wagon_doors.gd")
const Anim := preload("res://scripts/world/anim.gd")

const WITH_DOORS := ["cargo-wagon@builtin:placeholders", "infinity-cargo-wagon@builtin:placeholders"]
const WITHOUT := "fluid-wagon@builtin:placeholders"

var fails := 0
var layer: Movers


func _initialize() -> void:
	TestEnv.isolate("wagon-doors-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	var MP = ModelLibrary.ModelPacks
	MP.configure(OS.get_user_data_dir().path_join("no-packs"), [], [])
	MP.wait()
	ModelLibrary.choices_changed([])
	_check(WagonDoors.on, "the doors are on by default")
	layer = Movers.new()
	root.add_child(layer)
	layer.set_process(false)
	var unit := 10
	for name: String in WITH_DOORS + [WITHOUT]:
		for i in 1200:
			if ModelLibrary.mesh_for(name) != null:
				break
			await process_frame
		_check(ModelLibrary.mesh_for(name) != null, "%s: loaded" % name)
		if name != WITHOUT:
			_shape(name)
			_world(name, unit)
		else:
			var plain := _wagon(name, unit)
			_hear([unit], "wait_station")
			_check(plain.doors.is_empty() and layer._doors_moving.is_empty(), "no door parts, nothing to move")
		unit += 10
	_packs()
	layer.free()
	print("wagon_doors_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


## Both leaves: closed they meet over the middle of the roof, open they are up at the shoulder.
func _shape(name: String) -> void:
	var kinds := {}
	for part: ModelLibrary.AnimPart in ModelLibrary.parts_for(name):
		if not WagonDoors.KINDS.has(part.kind):
			continue
		kinds[part.kind] = true
		var side := -1.0 if part.kind == "door_wagon_w" else 1.0
		var shut := _box(part, 0.0)
		var open := _box(part, 1.0)
		var inner := minf(shut.position.x * side, shut.end.x * side)
		_check(absf(inner) < 0.05 and signf(shut.get_center().x) == side, "%s %s: on its side, up to the middle: %s" % [name, part.kind, shut])
		_check(minf(open.position.x * side, open.end.x * side) > 0.3 and maxf(open.position.x * side, open.end.x * side) < 0.6
			and open.position.y > shut.end.y - 0.25 and is_equal_approx(open.size.z, shut.size.z),
			"%s %s: open it is folded up at the shoulder: %s" % [name, part.kind, open])
		var group := Anim.Group.new()
		group.part = part
		_check(Anim.kind_of(group) == Anim.KIND_STILL, "%s %s: the model preview doesn't spin it" % [name, part.kind])
	_check(kinds.size() == 2, "%s: a left and a right door: %s" % [name, kinds.keys()])


func _box(part: ModelLibrary.AnimPart, at: float) -> AABB:
	var xf := WagonDoors.placed(part, at)
	var out := AABB()
	var first := true
	for s in part.mesh.get_surface_count():
		for v: Vector3 in part.mesh.surface_get_arrays(s)[Mesh.ARRAY_VERTEX]:
			out = AABB(xf * v, Vector3.ZERO) if first else out.expand(xf * v)
			first = false
	return out


func _wagon(name: String, unit: int) -> Movers.Mover:
	var proto := ProtoDB.EntityProto.new()
	proto.id = unit
	proto.name = name
	proto.type = name.get_slice("@", 0)
	var m := Movers.Mover.new()
	m.unit = unit
	m.proto_id = unit
	m.type = proto.type
	m.node = Node3D.new()
	layer._movers[unit] = m
	layer._dress(unit, m, proto)
	return m


func _hear(units: Array, state: String) -> void:
	layer.handle_trains({"t": "tr", "l": [[7, state, 0, 0, 0, "", units]]})


func _world(name: String, unit: int) -> void:
	var m := _wagon(name, unit)
	_check(m.doors.size() == 2 and m.doors_at == 0.0, "%s: dressed with its doors shut" % name)
	_hear([unit], "on_the_path")
	_check(layer._doors_moving.is_empty(), "%s: a driving train's stay shut" % name)
	_hear([unit], "wait_station")
	_check(layer._doors_moving.has(unit) and m.doors_at == 0.0, "%s: the train waits, they set off" % name)
	layer._move_doors(WagonDoors.SECONDS * 0.5)
	var leaf: MeshInstance3D = m.doors[0][0]
	_check(is_equal_approx(m.doors_at, 0.5) and leaf.transform.is_equal_approx(WagonDoors.placed(m.doors[0][1], 0.5))
		and not leaf.transform.is_equal_approx(Transform3D.IDENTITY), "%s: half open halfway" % name)
	layer._move_doors(WagonDoors.SECONDS)
	_check(m.doors_at == 1.0 and layer._doors_moving.is_empty(), "%s: open, and no longer looked at" % name)
	_hear([unit], "wait_station")
	_check(layer._doors_moving.is_empty(), "%s: the same word again moves nothing" % name)
	var again := _wagon(name, unit + 1)
	_check(again.doors_at == 0.0, "%s: one not heard of yet is shut" % name)
	_hear([unit, unit + 1], "wait_station")
	_check(again.doors_at == 1.0 and layer._doors_moving.is_empty(), "%s: first heard of standing, it is open at once" % name)
	layer._movers.erase(unit)
	var dressed_late := _wagon(name, unit)
	_check(dressed_late.doors_at == 1.0, "%s: made while its train stands, it is open at once" % name)
	_hear([unit, unit + 1], "on_the_path")
	_check(layer._doors_moving.size() == 2, "%s: the train leaves, both wagons' set off" % name)
	layer._move_doors(WagonDoors.SECONDS)
	_check(dressed_late.doors_at == 0.0 and (dressed_late.doors[0][0] as MeshInstance3D).transform.is_equal_approx(Transform3D.IDENTITY),
		"%s: shut again, as the model has them" % name)
	_hear([unit], "wait_station")
	layer._free(dressed_late)
	_check(layer._doors_moving.is_empty(), "%s: a wagon that is gone is dropped" % name)
	m.node.free()
	layer._movers.erase(unit)


func _part(spec: Dictionary) -> ModelLibrary.AnimPart:
	var part := ModelLibrary._new_part("anim_door_wagon_e", Transform3D(Basis.IDENTITY, Vector3(1, 2, 0)))
	var profile := ModelLibrary.ModelPacks.Motion.parse({"test": {"parts": {"door_wagon_e": spec}}})
	ModelLibrary._apply_motion(part, profile.get("test", {}))
	part.mesh = BoxMesh.new()
	return part


func _packs() -> void:
	var slid := _part({"mode": "hatch", "slide": [0, 0, 1.5], "time": 2.0})
	_check(WagonDoors.placed(slid, 0.5).is_equal_approx(Transform3D(Basis.IDENTITY, Vector3(0, 0, 0.75))), "a pack's slide")
	_check(is_equal_approx(WagonDoors.moved([[null, slid]], 0.0, 1.0, 1.0), 0.5), "a pack's time")
	var turned := WagonDoors.placed(_part({"mode": "hatch", "axis": [0, 0, 1], "angle": 1.2}), 1.0)
	_check(turned.basis.is_equal_approx(Basis(Vector3.BACK, 1.2)) and (turned * Vector3(1, 2, 0)).is_equal_approx(Vector3(1, 2, 0)),
		"a pack's turn, about the part's origin")
	var node := Node3D.new()
	for spec: Dictionary in [{}, {"mode": "still"}]:
		var mi := MeshInstance3D.new()
		mi.set_meta("part", _part(spec))
		node.add_child(mi)
	_check(WagonDoors.of(node).size() == 1, "a pack's still door stays shut")
	node.free()
