extends SceneTree
## Exercise pack motion through the real metadata and native pose paths with synthetic meshes.
## Run via --headless --audio-driver Dummy --path client -s res://tests/pack_vehicle_test.gd.

const TestEnv := preload("res://tests/test_env.gd")
const ModelLibrary := preload("res://scripts/world/model_library.gd")
const Movers := preload("res://scripts/world/movers.gd")
const VehicleAnim := preload("res://scripts/world/vehicle_anim.gd")

var fails := 0


func _initialize() -> void:
	TestEnv.isolate("pack-vehicle-test")
	_run.call_deferred()


func _check(ok: bool, what: String) -> void:
	if not ok:
		fails += 1
		print("FAIL: ", what)


func _run() -> void:
	var movers := Movers.new()
	root.add_child(movers)
	if movers.vehicles._nat == null or not movers.vehicles._nat.has_method(&"vehicle_step_parts"):
		print("pack_vehicle_test: BLOCKED, rebuild AnimNative")
		movers.free()
		quit(2)
		return
	VehicleAnim.enhanced = true
	_wheels(movers)
	_tracks()
	_drives(movers.vehicles)
	_auxiliary(movers.vehicles)
	movers.free()
	print("pack_vehicle_test: %s" % ("PASS" if fails == 0 else "%d FAILED" % fails))
	quit(0 if fails == 0 else 1)


func _part(kind: String, spec: Dictionary) -> ModelLibrary.AnimPart:
	var part := ModelLibrary._new_part("anim_" + kind, Transform3D.IDENTITY)
	var profile := ModelLibrary.ModelPacks.Motion.parse({"test": {"parts": {kind: spec}}})
	ModelLibrary._apply_motion(part, profile.get("test", {}))
	part.mesh = BoxMesh.new()
	return part


func _add(parent: Node3D, kind: String, spec: Dictionary) -> MeshInstance3D:
	var part := _part(kind, spec)
	var mi := MeshInstance3D.new()
	mi.mesh = part.mesh
	mi.set_meta("part", part)
	if kind.begins_with("wheel"):
		mi.set_meta("wheel", part)
	elif kind == "steer_front":
		mi.set_meta("steer", part)
	parent.add_child(mi)
	return mi


func _wheels(movers: Movers) -> void:
	var m := Movers.Mover.new()
	m.node = Node3D.new()
	root.add_child(m.node)
	var stock := _add(m.node, "wheel_rear", {})
	var reverse := _add(m.node, "wheel_rear", {"speed": -0.5, "phase": 0.25})
	var parked := _add(m.node, "wheel_front", {"enabled": false, "phase": 0.3})
	var period := _add(m.node, "wheel_rear", {"period": 2})
	var steer := _add(m.node, "steer_front", {"angle": 0.3, "axis": [0, 0, 1]})
	m.wheels = movers._wheels_of(m.node)
	m.steers = movers._steers_of(m.node)
	_check(reverse.basis.is_equal_approx(Basis(Vector3.RIGHT, PI / 2.0)), "initial wheel angle")
	movers._roll_wheels(m, Vector3.FORWARD * 0.5, 0.12, 0.1)
	_check(stock.basis.is_equal_approx(Basis(Vector3.RIGHT, -1.0)), "stock wheel")
	_check(reverse.basis.is_equal_approx(Basis(Vector3.RIGHT, PI / 2.0 + 0.5)), "signed wheel drive")
	_check(parked.transform.is_equal_approx(Transform3D.IDENTITY), "still front wheel")
	_check(period.basis.is_equal_approx(Basis(Vector3.RIGHT, -TAU / 12.0)), "period at preview velocity")
	_check(m.steer > 0.0 and steer.basis.is_equal_approx(Basis(Vector3.BACK, m.steer * 0.5)), "steering linkage")
	movers._roll_wheels(m, Vector3.BACK * 0.5, 0.0, 0.1)
	_check(reverse.basis.is_equal_approx(Basis(Vector3.RIGHT, PI / 2.0)), "wheel reverses with travel")
	m.node.free()


func _tracks() -> void:
	var part := _part("tread_r", {"speed": -0.5, "phase": 0.25})
	var mesh := ArrayMesh.new()
	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = PackedVector3Array([
		Vector3(0.55, 0.62, -0.89), Vector3(0.77, 0.62, -0.89), Vector3(0.66, 0.62, -0.82)])
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	part.mesh = mesh
	var track := VehicleAnim.build_track_mm(part)
	_check(track != null, "tread mesh")
	if track == null:
		return
	var pitch := VehicleAnim.track_perimeter() / VehicleAnim.TANK_CLEATS
	for travel: float in [0.0, 0.55, -0.25]:
		VehicleAnim.update_track_mm(track, 0.66, travel)
		var s := VehicleAnim.track_sample(travel * -0.5 + pitch * 0.25)
		var origin: Vector3 = track.get_meta("cleat0_origin")
		_check(origin.is_equal_approx(Vector3(0.66, s.y, -s.x)), "signed tread drive and phase")
	track.free()


func _drives(vehicles: VehicleAnim) -> void:
	var node := Node3D.new()
	root.add_child(node)
	node.add_child(MeshInstance3D.new())
	var fan := _add(node, "engine_fan", {"speed": 0.5, "phase": 0.25})
	var still := _add(node, "propeller", {"mode": "still", "phase": 0.2})
	var rotor := _add(node, "rotor", {"mode": "spin", "speed": -1, "period": 4, "pivot": [1, 0, 0]})
	var piston := _add(node, "piston", {"mode": "cycle", "wave": "swing", "slide": [0, 0.25, 0], "period": 4})
	vehicles.attach(1, node, "car")
	_check(fan.basis.is_equal_approx(Basis(Vector3.BACK, PI / 2.0)), "fan initial phase")
	for i in 60:
		vehicles._animate(1.0 / 60.0)
		var mount := vehicles.chassis_xform(1)
		var t := (i + 1.0) / 60.0
		var angle := (0.25 - 1.2 * 0.5 * t) * TAU
		var p: ModelLibrary.AnimPart = rotor.get_meta("part")
		_check(fan.transform.is_equal_approx(mount * Transform3D(Basis(Vector3.BACK, angle), Vector3.ZERO)),
			"fractional fan speed crossing a full driver revolution")
		_check(still.transform.is_equal_approx(mount), "still attachment follows suspension")
		_check(rotor.transform.is_equal_approx(mount * p.turned(t * TAU / 4.0)), "rotor pivot")
		_check(piston.position.is_equal_approx(mount * Vector3(0, 0.25 * sin(t * TAU / 4.0), 0)), "piston slide")
	rotor.free()
	vehicles._animate(0.05)  # A pack change can free a child before its rig.
	vehicles.detach(1)
	node.free()

	var carrier := Node3D.new()
	root.add_child(carrier)
	var impeller := _add(carrier, "impeller_port", {})
	vehicles.attach(2, carrier, "ore-hauler")
	_check(vehicles.count() == 0, "no extra rigs for a stock mover")
	impeller.free()
	impeller = _add(carrier, "drive_shaft", {"mode": "spin", "period": 1.0})
	vehicles.attach(2, carrier, "ore-hauler")
	vehicles._animate(0.25)
	_check(impeller.basis.is_equal_approx(Basis(Vector3.UP, -PI / 2.0)), "pack-only mover rig")
	vehicles.detach(2)
	carrier.free()


func _auxiliary(vehicles: VehicleAnim) -> void:
	var data: Dictionary = ModelLibrary.ModelPacks.Motion.parse({"fixture": {
		"pod": {"open_height": 5, "open_time": 2, "antenna_fraction": 0.5, "antenna_rise": 0.8,
			"panel_angle": 1, "thrust_speed": 0.8},
		"chassis": {"pitch": 0, "roll": 0, "heave": 0},
		"walker": {"bob_rate": 0.25, "bob_walk": 0.12, "knee_at": 0.35, "step_size": 1.2},
		"robot": {"bob": 0.1, "bob_rate": 1}}}).fixture
	var pod := Node3D.new()
	root.add_child(pod)
	var antenna := _add(pod, "antenna", {})
	var panel := _add(pod, "panel", {"pivot": [1,0,0]})
	var flame := _add(pod, "flame", {})
	vehicles.attach(3, pod, "cargo-pod")
	var rig: VehicleAnim.Rig = vehicles._rigs[3]
	VehicleAnim._apply_profile(rig, data)
	rig.velocity.y = 0.7
	pod.position.y = 6.0
	vehicles._pod(rig, 0.5)
	_check(is_equal_approx(antenna.position.y, -0.4) and not flame.visible, "pod rise and thrust threshold")
	_check(panel.basis.is_equal_approx(Basis.IDENTITY), "pod holds panel until antenna is clear")
	vehicles._pod(rig, 1.0)
	_check(panel.basis.is_equal_approx(Basis(Vector3.BACK, 0.5)), "panel half open on new clock")
	pod.position.y = 2.0
	vehicles._pod(rig, 1.5)
	_check(is_equal_approx(antenna.position.y, -0.8) and panel.basis.is_equal_approx(Basis.IDENTITY), "pod stows")
	vehicles.detach(3)
	pod.free()
	rig = VehicleAnim.Rig.new()
	rig.kind = "car"
	VehicleAnim._apply_profile(rig, data)
	vehicles._step_chassis(rig, 5, 8, 0.05, 110, 13, 0.02, 0.02, 0.1, 0.1, 0.1, 0.4)
	_check(rig.chassis_xf.is_equal_approx(Transform3D.IDENTITY), "no suspension displacement")
	rig.kind = "spider"
	VehicleAnim._apply_profile(rig, data)
	_check(rig.bob_rate == 0.25 and rig.bob_walk == 0.12 and rig.knee_at == 0.35 and rig.step_size == 1.2,
		"walker profile")
	rig.kind = "logistic"
	rig.body = MeshInstance3D.new()
	VehicleAnim._apply_profile(rig, data)
	vehicles._robot(rig, 0.25)
	_check(is_equal_approx(rig.body.position.y, 0.1), "node robot bob at quarter cycle")
	rig.body.free()
